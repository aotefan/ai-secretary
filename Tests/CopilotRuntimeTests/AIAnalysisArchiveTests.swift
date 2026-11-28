import XCTest
@testable import CopilotRuntime

final class AIAnalysisArchiveTests: XCTestCase {
    private let key = Data(repeating: 42, count: 32)

    func testAnalysisReopensEncryptedWithProvenanceAndLeavesOriginalUntouched() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        let repository = try ArchiveRepository(store: store)
        let messages = syncPage(["原始消息"]).messages
        _ = try repository.insertPage(messages, sessionID: syncSession, syncID: UUID())
        let result = analysis(messages)
        try repository.saveAnalysis(result)
        XCTAssertEqual(try repository.messages(sessionID: syncSession), messages)
        store.close()
        XCTAssertNil(try Data(contentsOf: url).range(of: Data(result.result.utf8)))
        let reopened = try ArchiveStore(url: url, key: key)
        let reader = try ArchiveRepository(store: reopened)
        XCTAssertEqual(try reader.analyses(sessionID: syncSession), [result])
        XCTAssertEqual(try reader.analyses(sessionID: UUID()), [])
        try reader.deleteSession(syncSession)
        XCTAssertEqual(try reader.analyses(sessionID: syncSession), [])
    }

    func testInvalidReferenceAndDuplicateSaveRollbackWithoutReplacingHistory() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let messages = syncPage(["A"]).messages
        let other = syncPage(["B"], session: UUID()).messages
        _ = try repository.insertPage(messages, sessionID: syncSession, syncID: UUID())
        _ = try repository.insertPage(other, sessionID: other[0].sessionID, syncID: UUID())
        let good = analysis(messages)
        try repository.saveAnalysis(good)
        var invalid = analysis(messages)
        invalid.sourceMessageIDs.append(other[0].id)
        XCTAssertThrowsError(try repository.saveAnalysis(invalid))
        var duplicate = good
        duplicate.result = "不应覆盖"
        XCTAssertThrowsError(try repository.saveAnalysis(duplicate))
        XCTAssertEqual(try repository.analyses(sessionID: syncSession), [good])
    }

    func testChangedHistoryCorrectionAndExtendedTargetExpireAnalysisPersistently() throws {
        for correction in [false, true] {
            let url = try archiveURL()
            let store = try ArchiveStore(url: url, key: key)
            let repository = try ArchiveRepository(store: store)
            let history = syncPage(["历史"], sender: "甲").messages
            let target = syncPage(["当前"], sender: "乙").messages
            let messages = history + target
            _ = try repository.insertPage(messages, sessionID: syncSession, syncID: UUID())
            let result = analysis(target, source: messages)
            try repository.saveAnalysis(result)
            if correction {
                // Simulate a saved correction from the archive editor, without changing OCR.
                try store.execute("UPDATE message SET sender_correction = '丙', time_correction = '2026-09-23 11:00' WHERE id = '\(history[0].id.uuidString)'")
            } else {
                _ = try repository.insertPage(syncPage(["追加"], sender: "乙").messages, sessionID: syncSession, syncID: UUID())
            }
            XCTAssertEqual(try repository.analyses(sessionID: syncSession).first?.isStale, true)
            store.close()
            let reopened = try ArchiveStore(url: url, key: key)
            let saved = try XCTUnwrap(ArchiveRepository(store: reopened).analyses(sessionID: syncSession).first)
            XCTAssertTrue(saved.isStale)
            XCTAssertEqual(saved.result, result.result)
            XCTAssertEqual(saved.sourceMessageIDs, result.sourceMessageIDs)
        }
    }

    func testVersionOneUpgradeHasReadableEncryptedBackupAndRetainsMessages() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        let repository = try ArchiveRepository(store: store)
        let messages = syncPage(["迁移前原文"]).messages
        _ = try repository.insertPage(messages, sessionID: syncSession, syncID: UUID())
        try store.execute("DROP TABLE media_sample; DROP TABLE analysis; PRAGMA user_version = 1")
        store.close()
        let existingBackups = try Set(FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil))
        let reopened = try ArchiveStore(url: url, key: key)
        let upgraded = try ArchiveRepository(store: reopened)
        XCTAssertEqual(try upgraded.messages(sessionID: syncSession), messages)
        let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("v1-") && !existingBackups.contains($0) }
        XCTAssertEqual(backups.count, 1)
        let backupURL = try XCTUnwrap(backups.last)
        XCTAssertNil(try Data(contentsOf: backupURL).range(of: Data("迁移前原文".utf8)))
        let backup = try ArchiveStore(url: backupURL, key: key)
        try backup.execute("CREATE TEMP TABLE validation (value TEXT CHECK(value = '迁移前原文')); INSERT INTO validation SELECT content_raw FROM message")
        try backup.execute("CREATE TEMP TABLE row_count (value INTEGER CHECK(value = 1)); INSERT INTO row_count SELECT COUNT(*) FROM message")
    }

    func testHistoryChangedWhileModelWasRunningCannotBeSavedAsCurrent() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let history = syncPage(["历史"], sender: "甲").messages
        let target = syncPage(["当前"], sender: "乙").messages
        let messages = history + target
        _ = try repository.insertPage(messages, sessionID: syncSession, syncID: UUID())
        let pending = analysis(target, source: messages)
        try store.execute("UPDATE message SET sender_correction = '丙' WHERE id = '\(history[0].id.uuidString)'")
        try repository.saveAnalysis(pending)
        XCTAssertEqual(try repository.analyses(sessionID: syncSession).first?.isStale, true)
    }

    func testFailedVersionTwoMigrationPreservesOriginalBytes() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        _ = try ArchiveRepository(store: store)
        try store.execute("PRAGMA user_version = 1") // existing analysis table forces CREATE failure
        store.close()
        let original = try Data(contentsOf: url)
        let reopened = try ArchiveStore(url: url, key: key)
        XCTAssertThrowsError(try ArchiveRepository(store: reopened))
        reopened.close()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testIncompleteDevelopmentSchemaWithEvidenceStillRejectsBeforeMigration() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        try store.execute("CREATE TABLE message (sender_confidence TEXT, sender_source TEXT, time_source TEXT); PRAGMA user_version = 1")
        store.close()
        let original = try Data(contentsOf: url)
        let reopened = try ArchiveStore(url: url, key: key)
        XCTAssertThrowsError(try ArchiveRepository(store: reopened))
        reopened.close()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    private func analysis(_ target: [ArchivedMessage], source: [ArchivedMessage]? = nil) -> AIResult {
        let round = SpeakingRoundBuilder.build(target)[0]
        return AIResult(id: UUID(), sessionID: round.sessionID, targetRoundID: round.id,
                        fingerprint: round.fingerprint, sourceMessageIDs: (source ?? target).map(\.id),
                        sourceFingerprints: Dictionary(uniqueKeysWithValues: SpeakingRoundBuilder.build(source ?? target).map { ($0.id, $0.fingerprint) }),
                        modelID: "fixture-model", result: "历史分析结果", createdAt: Date(timeIntervalSince1970: 1000), isStale: false)
    }

    private func archiveURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("archive.sqlite")
    }
}
