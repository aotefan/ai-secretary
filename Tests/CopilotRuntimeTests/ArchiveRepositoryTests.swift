import XCTest
@testable import CopilotRuntime

final class ArchiveRepositoryTests: XCTestCase {
    private let key = Data(repeating: 0x2a, count: 32)

    func testMessageKindIncludesCompositeMessageTypesAndDecodesLegacyArchiveValues() throws {
        XCTAssertEqual(MessageKind.allCases.map(\.rawValue), [
            "text_message", "image", "video", "file", "link_card", "map",
            "mini_program", "sticker", "voice", "system_message",
            "merged_chat_record", "quoted_message", "unknown"
        ])
        XCTAssertEqual(MessageKind(rawValue: "text"), .textMessage)
        XCTAssertEqual(MessageKind(rawValue: "link"), .linkCard)
        XCTAssertEqual(MessageKind(rawValue: "map")?.displayLabel, "地图")
        XCTAssertFalse(MessageKind.map.allowsTextBody)
        XCTAssertEqual(MessageKind(rawValue: "unknownMedia"), .unknown)
        XCTAssertEqual(try JSONDecoder().decode(MessageKind.self, from: Data("\"text\"".utf8)), .textMessage)
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(MessageKind.linkCard), as: UTF8.self), "\"link_card\"")
        XCTAssertEqual(MessageKind(rawValue: "merged_chat_record")?.displayLabel, "合并聊天记录")
        XCTAssertEqual(MessageKind(rawValue: "quoted_message")?.displayLabel, "引用消息")
        XCTAssertFalse(try XCTUnwrap(MessageKind(rawValue: "merged_chat_record")).allowsTextBody)
        XCTAssertFalse(try XCTUnwrap(MessageKind(rawValue: "quoted_message")).allowsTextBody)
    }

    func testNonTextBodyIsRejectedBeforeArchiveWrite() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let message = fixture(session: UUID(), content: "海报内部 OCR", kind: .image)
        XCTAssertThrowsError(try repository.insertPage([message], sessionID: message.sessionID, syncID: UUID())) {
            XCTAssertEqual($0 as? ArchiveRepositoryError, .mediaContentForbidden)
        }
        XCTAssertEqual(try repository.messages(sessionID: message.sessionID), [])
    }

    func testReorderingMessagesPreservesCorrectedRowsAcrossEncryptedReopen() throws {
        let url = try archiveURL(), sessionID = UUID()
        let first = fixture(session: sessionID, content: "第一条")
        let anchor = fixture(session: sessionID, content: "最后一条")
        let middle = fixture(session: sessionID, content: "中间新增")
        let repository = try ArchiveRepository(store: ArchiveStore(url: url, key: key))
        _ = try repository.insertPage([first, anchor], sessionID: sessionID, syncID: UUID())
        try repository.updateRecognizedMessage(id: anchor.id, sessionID: sessionID,
                                               field: .sender, value: "言爸")
        _ = try repository.insertPage([middle], sessionID: sessionID, syncID: UUID())
        try repository.reorderMessages(sessionID: sessionID, orderedIDs: [first.id, middle.id, anchor.id])
        XCTAssertEqual(try repository.messages(sessionID: sessionID).map(\.id),
                       [first.id, middle.id, anchor.id])
        XCTAssertEqual(try repository.message(id: anchor.id)?.senderCorrection, "言爸")
        XCTAssertThrowsError(try repository.reorderMessages(sessionID: sessionID,
                                                              orderedIDs: [first.id, middle.id]))
        XCTAssertEqual(try repository.messages(sessionID: sessionID).map(\.id),
                       [first.id, middle.id, anchor.id])
    }

    func testCompositeMessageBodyIsRejectedBeforeArchiveWrite() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        for kind in ["merged_chat_record", "quoted_message"] {
            let message = fixture(session: UUID(), content: "嵌套消息正文",
                                  kind: try XCTUnwrap(MessageKind(rawValue: kind)))
            XCTAssertThrowsError(try repository.insertPage([message], sessionID: message.sessionID, syncID: UUID())) {
                XCTAssertEqual($0 as? ArchiveRepositoryError, .mediaContentForbidden)
            }
        }
    }

    func testEncryptedVersionTwoArchiveMigratesLegacyKindsAndClearsMediaBodies() throws {
        let url = try archiveURL(), session = UUID()
        let messageIDs = (0..<3).map { _ in UUID() }
        let store = try ArchiveStore(url: url, key: key)
        try createVersionTwoFixture(store: store, session: session, messageIDs: messageIDs)
        try store.execute("CREATE TEMP TABLE version_two_assertion (version INTEGER CHECK (version = 2)); INSERT INTO version_two_assertion SELECT user_version FROM pragma_user_version")
        store.close()
        XCTAssertNil(try Data(contentsOf: url).range(of: Data("legacy OCR".utf8)))
        let reopened = try ArchiveStore(url: url, key: key)
        let saved = try ArchiveRepository(store: reopened).messages(sessionID: session)
        XCTAssertEqual(saved.map(\.id), messageIDs)
        XCTAssertEqual(saved.map(\.kind), [.textMessage, .linkCard, .unknown])
        XCTAssertEqual(saved.map(\.contentRaw), ["legacy OCR", "", ""])
        try reopened.execute("CREATE TEMP TABLE migrated_version (version INTEGER CHECK(version = 5)); INSERT INTO migrated_version SELECT user_version FROM pragma_user_version")
        try reopened.execute("CREATE TEMP TABLE retained_analysis (count INTEGER CHECK(count = 1)); INSERT INTO retained_analysis SELECT COUNT(*) FROM analysis WHERE result = 'legacy analysis'")
        reopened.close()
        let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".v2-") && $0.lastPathComponent.hasSuffix(".backup") }
        XCTAssertEqual(backups.count, 1)
        let backupURL = try XCTUnwrap(backups.first)
        XCTAssertNil(try Data(contentsOf: backupURL).range(of: Data("legacy OCR".utf8)))
        let backup = try ArchiveStore(url: backupURL, key: key)
        try backup.verify()
        try backup.execute("CREATE TEMP TABLE backup_version (version INTEGER CHECK(version = 2)); INSERT INTO backup_version SELECT user_version FROM pragma_user_version")
        try backup.execute("CREATE TEMP TABLE legacy_check (count INTEGER CHECK(count = 3)); INSERT INTO legacy_check SELECT COUNT(*) FROM message WHERE kind IN ('text', 'link', 'unknownMedia') AND content_raw = 'legacy OCR'")
        try backup.execute("CREATE TEMP TABLE backup_observations (count INTEGER CHECK(count = 3)); INSERT INTO backup_observations SELECT COUNT(*) FROM observation")
        try backup.execute("CREATE TEMP TABLE backup_analysis (count INTEGER CHECK(count = 1)); INSERT INTO backup_analysis SELECT COUNT(*) FROM analysis WHERE result = 'legacy analysis'")
        backup.close()
    }

    func testSenderAndTimeSourceEvidenceSurvivesEncryptedReopen() throws {
        let page = try syncPageWithEvidence(syncPage(["A", "B"]), fields: [
            "senderConfidence": "inferred", "senderSource": "session", "timeSource": "inherited", "timeOCRConfirmed": false
        ])
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        _ = try ArchiveRepository(store: store).insertPage(page.messages, sessionID: syncSession, syncID: UUID())
        store.close()
        let reopened = try ArchiveStore(url: url, key: key)
        let saved = try XCTUnwrap(ArchiveRepository(store: reopened).message(id: page.messages[0].id))
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        XCTAssertEqual(output["senderConfidence"] as? String, "inferred")
        XCTAssertEqual(output["senderSource"] as? String, "session")
        XCTAssertEqual(output["timeSource"] as? String, "inherited")
        XCTAssertFalse(saved.timeOCRConfirmed)
    }

    func testLaterVisibleNicknameReplacesOnlyInferredSessionName() throws {
        let sessionID = UUID()
        let old = fixture(session: sessionID, content: "AI漫剧制作六部曲")
        var values = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        values["senderRaw"] = "【中】帧境 AI 创收（"
        values["senderSource"] = "session"
        values["senderConfidence"] = "inferred"
        values["senderCorrection"] = NSNull()
        let input = try JSONDecoder().decode(ArchivedMessage.self,
            from: JSONSerialization.data(withJSONObject: values))
        let repository = try ArchiveRepository(store: ArchiveStore(url: archiveURL(), key: key))
        _ = try repository.insertPage([input], sessionID: sessionID, syncID: UUID())

        XCTAssertTrue(try repository.replaceInferredSenderWithOCR(id: input.id, sessionID: sessionID,
                                                                    value: "暖暖@归觅科技"))
        let saved = try XCTUnwrap(repository.message(id: input.id))
        XCTAssertEqual(saved.senderRaw, "暖暖@归觅科技")
        XCTAssertEqual(saved.senderSource, .ocr)
        XCTAssertEqual(saved.senderConfidence, .confirmed)
        XCTAssertNil(saved.senderCorrection)
        XCTAssertFalse(try repository.replaceInferredSenderWithOCR(id: input.id, sessionID: sessionID,
                                                                     value: "错误昵称"))
    }

    func testOldVersionOneWithoutEvidenceIsRejectedWithoutChangingDatabase() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        try store.execute("CREATE TABLE message (id TEXT); PRAGMA user_version = 1")
        store.close()
        let bytes = try Data(contentsOf: url)
        let reopened = try ArchiveStore(url: url, key: key)
        XCTAssertThrowsError(try ArchiveRepository(store: reopened))
        reopened.close()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testConfirmedClockTimeAndManualCorrectionSurviveReopenWithoutInventingDate() throws {
        let url = try archiveURL(), session = UUID()
        // Decode the required independent fields to exercise their Codable and SQL persistence.
        var input = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture(session: session))) as? [String: Any])
        input["timeRaw"] = "00:43"
        input["timeOCRConfirmed"] = true
        input["timeCorrection"] = "00:48"
        input["timeResolvedAt"] = NSNull()
        let message = try JSONDecoder().decode(ArchivedMessage.self, from: JSONSerialization.data(withJSONObject: input))
        let store = try ArchiveStore(url: url, key: key)
        _ = try ArchiveRepository(store: store).insertPage([message], sessionID: session, syncID: UUID())
        store.close()
        let reopened = try ArchiveStore(url: url, key: key)
        let saved = try XCTUnwrap(ArchiveRepository(store: reopened).message(id: message.id))
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        XCTAssertEqual(saved.timeRaw, "00:43")
        XCTAssertEqual(output["timeOCRConfirmed"] as? Bool, true)
        XCTAssertEqual(output["timeCorrection"] as? String, "00:48")
        XCTAssertNil(output["timeResolvedAt"])
        XCTAssertTrue(saved.timeOCRConfirmed)
        XCTAssertEqual(saved.timeCorrection, "00:48")
        XCTAssertNil(saved.timeResolvedAt)
    }

    func testRepeatedTextAndAllFieldsSurviveEncryptedReopen() throws {
        let url = try archiveURL()
        let session = UUID()
        let first = fixture(session: session, content: "收到\0'; DROP TABLE message; --")
        let second = fixture(session: session, content: first.contentRaw)
        let store = try ArchiveStore(url: url, key: key)
        let repository = try ArchiveRepository(store: store)
        XCTAssertEqual(try repository.insertPage([first, second], sessionID: session, syncID: UUID()), [first.id, second.id])
        store.close()
        XCTAssertNil(try Data(contentsOf: url).range(of: Data("DROP TABLE".utf8)))
        let reopened = try ArchiveStore(url: url, key: key)
        let reader = try ArchiveRepository(store: reopened)
        XCTAssertEqual(try reader.messages(sessionID: session), [first, second])
        XCTAssertEqual(try reader.message(id: first.id), first)
        XCTAssertNil(try reader.message(id: UUID()))
    }

    func testPageFailureRollsBackEarlierMessagesAndCanRetrySync() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let session = UUID(), sync = UUID()
        let existing = fixture(session: session)
        _ = try repository.insertPage([existing], sessionID: session, syncID: UUID())
        let added = fixture(session: session)
        // The second row violates the message primary key after the first row was written.
        XCTAssertThrowsError(try repository.insertPage([added, existing], sessionID: session, syncID: sync))
        XCTAssertEqual(try repository.messages(sessionID: session), [existing])
        try store.execute("CREATE TEMP TABLE rollback_check (count INTEGER CHECK(count = 1)); INSERT INTO rollback_check SELECT count(*) FROM observation; INSERT INTO rollback_check SELECT count(*) FROM sync_run")
        XCTAssertEqual(try repository.insertPage([added], sessionID: session, syncID: sync), [added.id])
    }

    func testCorrectionsPreserveRawOCRAndDeletionIsSessionScoped() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let first = UUID(), second = UUID(), deletedSync = UUID()
        let corrected = fixture(session: first)
        _ = try repository.insertPage([corrected, fixture(session: first)], sessionID: first, syncID: deletedSync)
        let retained = fixture(session: second)
        _ = try repository.insertPage([retained], sessionID: second, syncID: UUID())
        XCTAssertEqual(try repository.messages(sessionID: first).map(\.contentRaw), ["收到", "收到"])
        XCTAssertEqual(try repository.message(id: corrected.id)?.senderRaw, "未确定人物")
        XCTAssertEqual(try repository.message(id: corrected.id)?.senderCorrection, "张总")
        try repository.deleteSession(first)
        XCTAssertEqual(try repository.messages(sessionID: first), [])
        XCTAssertNil(try repository.message(id: corrected.id))
        XCTAssertEqual(try repository.messages(sessionID: second), [retained])
        try store.execute("CREATE TEMP TABLE deletion_check (count INTEGER CHECK(count = 1)); INSERT INTO deletion_check SELECT count(*) FROM observation; INSERT INTO deletion_check SELECT count(*) FROM sync_run; INSERT INTO deletion_check SELECT count(*) FROM session")
        // Reusing the deleted sync ID in another session verifies cascade cleanup.
        XCTAssertEqual(try repository.insertPage([], sessionID: second, syncID: deletedSync), [])
        try repository.deleteSession(first)
    }

    func testSessionMismatchAndSyncReuseCannotMixSessions() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let first = UUID(), second = UUID(), sync = UUID()
        XCTAssertThrowsError(try repository.insertPage([fixture(session: second)], sessionID: first, syncID: sync))
        _ = try repository.insertPage([fixture(session: first)], sessionID: first, syncID: sync)
        XCTAssertThrowsError(try repository.insertPage([fixture(session: second)], sessionID: second, syncID: sync))
        XCTAssertEqual(try repository.messages(sessionID: second), [])
    }

    func testFailedMigrationPreservesOriginalAndReadableEncryptedBackup() throws {
        let url = try archiveURL()
        let store = try ArchiveStore(url: url, key: key)
        try store.execute("CREATE TABLE message (legacy TEXT); INSERT INTO message VALUES ('legacy evidence')")
        store.close()
        let original = try Data(contentsOf: url)
        let reopened = try ArchiveStore(url: url, key: key)
        XCTAssertThrowsError(try ArchiveRepository(store: reopened))
        reopened.close()
        XCTAssertEqual(try Data(contentsOf: url), original)
        let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("backup") }
        XCTAssertEqual(backups.count, 1)
        let backup = try ArchiveStore(url: XCTUnwrap(backups.first), key: key)
        try backup.verify()
        // Aggregates always yield one row, so an empty backup cannot pass silently.
        let validateLegacy = "CREATE TEMP TABLE validation (count INTEGER CHECK(count = 1), value TEXT NOT NULL CHECK(value = 'legacy evidence')); INSERT INTO validation SELECT count(*), MIN(legacy) FROM message"
        try backup.execute(validateLegacy)
        try backup.execute("DROP TABLE validation; DELETE FROM message")
        XCTAssertThrowsError(try backup.execute(validateLegacy))
    }

    private func fixture(session: UUID, content: String = "收到", kind: MessageKind = .textMessage) -> ArchivedMessage {
        ArchivedMessage(id: UUID(), sessionID: session, direction: .incoming,
                        senderRaw: "未确定人物", senderCorrection: "张总", timeRaw: "昨天 12:30",
                        timeOCRConfirmed: false, timeCorrection: nil, timeResolvedAt: Date(timeIntervalSince1970: 1234),
                        capturedAt: Date(timeIntervalSince1970: 2345),
                        contentRaw: content, kind: kind, sourcePage: 2, sourceBlockIndexes: [1, 4],
                        dedupeState: .unresolved, firstSeenAt: Date(timeIntervalSince1970: 2345),
                        lastSeenAt: Date(timeIntervalSince1970: 3456),
                        senderConfidence: .inferred, senderSource: .layout, timeSource: .inherited)
    }

    private func createVersionTwoFixture(store: ArchiveStore, session: UUID, messageIDs: [UUID]) throws {
        // Frozen v1 tables and v2 analysis table from the last pre-v3 repository schema.
        try store.execute("""
            CREATE TABLE session (id TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE sync_run (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                UNIQUE(id, session_id)
            );
            CREATE TABLE message (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                order_index INTEGER NOT NULL, direction TEXT NOT NULL,
                sender_raw TEXT NOT NULL, sender_correction TEXT, time_raw TEXT NOT NULL,
                time_ocr_confirmed INTEGER NOT NULL CHECK(time_ocr_confirmed IN (0, 1)),
                time_correction TEXT, time_resolved_at REAL, captured_at REAL NOT NULL, content_raw TEXT NOT NULL,
                kind TEXT NOT NULL, source_page INTEGER NOT NULL, block_indexes TEXT NOT NULL,
                dedupe_state TEXT NOT NULL, first_seen_at REAL NOT NULL, last_seen_at REAL NOT NULL,
                sender_confidence TEXT NOT NULL, sender_source TEXT NOT NULL, time_source TEXT NOT NULL,
                UNIQUE(id, session_id)
            );
            CREATE UNIQUE INDEX message_session_order ON message(session_id, order_index);
            CREATE TABLE observation (
                id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL,
                session_id TEXT NOT NULL, sync_id TEXT NOT NULL,
                source_page INTEGER NOT NULL, block_indexes TEXT NOT NULL, captured_at REAL NOT NULL,
                FOREIGN KEY(message_id, session_id) REFERENCES message(id, session_id) ON DELETE CASCADE,
                FOREIGN KEY(sync_id, session_id) REFERENCES sync_run(id, session_id) ON DELETE CASCADE
            );
            CREATE TABLE analysis (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                target_round_id TEXT NOT NULL, fingerprint TEXT NOT NULL,
                source_message_ids TEXT NOT NULL, source_fingerprints TEXT NOT NULL,
                model_id TEXT NOT NULL, result TEXT NOT NULL, created_at REAL NOT NULL,
                is_stale INTEGER NOT NULL CHECK(is_stale IN (0, 1))
            );
            CREATE INDEX analysis_session ON analysis(session_id, created_at);
            PRAGMA user_version = 2;
            """)
        let sync = UUID()
        try store.execute("INSERT INTO session VALUES ('\(session.uuidString)'); INSERT INTO sync_run VALUES ('\(sync.uuidString)', '\(session.uuidString)')")
        for (index, pair) in zip(messageIDs, ["text", "link", "unknownMedia"]).enumerated() {
            let (id, kind) = pair
            try store.execute("""
                INSERT INTO message VALUES (
                    '\(id.uuidString)', '\(session.uuidString)', \(index), 'incoming',
                    '未确定人物', '张总', '昨天 12:30', 0, NULL, 1234, 2345, 'legacy OCR',
                    '\(kind)', 2, '[1,4]', 'unresolved', 2345, 3456, 'inferred', 'layout', 'inherited'
                );
                INSERT INTO observation VALUES (
                    '\(UUID().uuidString)', '\(id.uuidString)', '\(session.uuidString)', '\(sync.uuidString)', 2, '[1,4]', 2345
                );
                """)
        }
        try store.execute("""
            INSERT INTO analysis VALUES (
                '\(UUID().uuidString)', '\(session.uuidString)', '\(messageIDs[0].uuidString)',
                'legacy fingerprint', '["\(messageIDs[0].uuidString)"]', '{}',
                'legacy model', 'legacy analysis', 3456, 0
            )
            """)
    }

    private func archiveURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("archive.sqlite")
    }
}
