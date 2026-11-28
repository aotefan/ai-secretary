import XCTest
@testable import CopilotRuntime

final class ChatSyncCoordinatorTests: XCTestCase {
    private let start = ISO8601DateFormatter().date(from: "2026-09-23T12:00:00Z")!

    func testUnverifiedLatestNeverCapturesOrCommits() throws {
        let archive = try fixture()
        let source = FakeSyncSource(pages: [page(["A"], signature: 1)])
        source.latestVerified = false
        let report = ChatSyncCoordinator().run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.coverage, .partial)
        XCTAssertEqual(report.scannedPages, 0)
        XCTAssertEqual(report.insertedCount, 0)
        XCTAssertEqual(source.captureCount, 0)
        XCTAssertEqual(report.source, .injectedPages)
        XCTAssertEqual(report.status, .partial)
    }

    func testConfirmedBoundaryCommitsFinalCandidatesNotRetractedProvisionalMessages() throws {
        let archive = try fixture()
        var saved = syncPage(["A", "B", "C"]).messages
        saved[0].lastSeenAt = .distantPast
        saved[0].senderCorrection = "人工确认"
        _ = try archive.repository.insertPage(saved, sessionID: syncSession, syncID: UUID())
        let latest = page(["E", "F", "G"], signature: 1, label: "今天 10:00")
        let middle = page(["C", "D", "E", "F"], signature: 2, label: "今天 09:00")
        let oldest = page(["A", "B", "C", "D"], signature: 3, label: "今天 08:00")
        let source = FakeSyncSource(pages: [latest, middle, oldest])
        let report = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.coverage, .complete)
        XCTAssertEqual(report.status, .complete)
        XCTAssertEqual(report.insertedCount, 4)
        XCTAssertEqual(report.scannedPages, 3)
        XCTAssertEqual(source.scrollFractions, [0.7, 0.7])
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession).map(\.contentRaw), ["A", "B", "C", "D", "E", "F", "G"])
        XCTAssertEqual(try archive.repository.message(id: saved[0].id)?.lastSeenAt, oldest.capturedAt)
        XCTAssertEqual(try archive.repository.message(id: saved[0].id)?.senderCorrection, "人工确认")
    }

    func testSafetyChangesDiscardQuestionableCaptureBeforeScroll() throws {
        for unsafe in [SyncSafetyStop.sessionChanged, .windowUnavailable, .permissionRevoked, .userIntervened, .cancelled] {
            let archive = try fixture()
            let source = FakeSyncSource(pages: [page(["A"], signature: 1, label: "今天 10:00")])
            source.stopAfterCapture = unsafe
            let report = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
                .run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
            XCTAssertEqual(report.coverage, .partial)
            XCTAssertEqual(report.status, unsafe == .cancelled ? .cancelled : .partial)
            XCTAssertEqual(report.scannedPages, 0)
            XCTAssertEqual(report.insertedCount, 0)
            XCTAssertEqual(source.scrollFractions, [])
            XCTAssertEqual(try archive.repository.messages(sessionID: syncSession), [])
        }
    }

    func testInterruptionAfterFirstValidatedPageKeepsOnlyThatPage() throws {
        let archive = try fixture()
        let source = FakeSyncSource(pages: [page(["新"], signature: 1, label: "今天 10:00"),
                                            page(["旧"], signature: 2, label: "今天 09:00")])
        source.stopAfterCapture = .sessionChanged
        source.stopAfterCaptureCount = 2
        let report = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.coverage, .partial)
        XCTAssertEqual(report.scannedPages, 1)
        XCTAssertEqual(report.insertedCount, 1)
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession).map(\.contentRaw), ["新"])
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession).first?.dedupeState, .unresolved)
    }

    func testExplicitCancelDuringCaptureDiscardsQuestionablePage() throws {
        let archive = try fixture()
        let coordinator = ChatSyncCoordinator()
        let source = FakeSyncSource(pages: [page(["A"], signature: 1)])
        source.onCapture = { coordinator.cancel() }
        let report = coordinator.run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.coverage, .partial)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.scannedPages, 0)
        XCTAssertEqual(report.insertedCount, 0)
        XCTAssertEqual(source.scrollFractions, [])
    }

    func testNoImageProgressAndPageOrTimeLimitStayPartial() throws {
        let archive = try fixture()
        let duplicate = FakeSyncSource(pages: [page(["A"], signature: 1, label: "今天 10:00"), page(["B"], signature: 1, label: "今天 09:00")])
        let stalled = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: duplicate, archive: archive.repository)
        XCTAssertEqual(stalled.coverage, .partial)
        XCTAssertEqual(stalled.scannedPages, 1)

        let pageArchive = try fixture()
        let many = FakeSyncSource(pages: (0..<201).map { index in
            page(["M\(200 - index)", "M\(201 - index)", "M\(202 - index)"],
                 signature: UInt8(index % 255 + 1), label: "今天 10:00")
        })
        let bounded = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: many, archive: pageArchive.repository)
        XCTAssertEqual(bounded.coverage, .partial)
        XCTAssertEqual(bounded.scannedPages, 200)
        XCTAssertEqual(many.captureCount, 200)

        let timedArchive = try fixture()
        let timed = FakeSyncSource(pages: [page(["A"], signature: 1, label: "今天 10:00"), page(["B"], signature: 2, label: "今天 09:00")])
        timed.advanceAfterCapture = 121
        let timeout = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: timed, archive: timedArchive.repository)
        XCTAssertEqual(timeout.coverage, .partial)
        XCTAssertEqual(timeout.scannedPages, 0)
        XCTAssertEqual(timed.scrollFractions, [])
    }

    func testInvalidArchivedObservationRollsBackFinalCandidates() throws {
        let archive = try fixture()
        let original = syncPage(["旧"]).messages[0]
        _ = try archive.repository.insertPage([original], sessionID: syncSession, syncID: UUID())
        let candidate = syncPage(["新"]).messages[0]
        XCTAssertThrowsError(try archive.repository.insertSyncCandidates([candidate], archivedSeenAt: [UUID(): start],
                                                                   sessionID: syncSession, syncID: UUID()))
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession), [original])
    }

    func testDistinctRunsHaveDistinctIDsAndArchiveErrorIsFailed() throws {
        let archive = try fixture()
        let coordinator = ChatSyncCoordinator()
        let first = coordinator.run(sessionID: syncSession, startedAt: start,
                                    source: FakeSyncSource(pages: []), archive: archive.repository)
        let second = coordinator.run(sessionID: syncSession, startedAt: start,
                                     source: FakeSyncSource(pages: []), archive: archive.repository)
        XCTAssertNotEqual(first.syncID, second.syncID)
        XCTAssertEqual(first.sessionID, second.sessionID)
        archive.store.close()
        let failed = coordinator.run(sessionID: syncSession, startedAt: start,
                                     source: FakeSyncSource(pages: []), archive: archive.repository)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.coverage, .partial)
        XCTAssertNotEqual(failed.syncID, second.syncID)
    }

    func testLateCancellationAfterClockCheckCannotReportCompleteButKeepsValidatedPage() throws {
        let archive = try fixture()
        let coordinator = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
        var top = page(["A"], signature: 1)
        top.reachedConversationTop = true
        let source = FakeSyncSource(pages: [top])
        source.onTimeCheck = { if source.timeCheckCount == 2 { coordinator.cancel() } }
        let report = coordinator.run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.coverage, .partial)
        XCTAssertEqual(report.insertedCount, 1)
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession).map(\.contentRaw), ["A"])
    }

    func testReentrantCancelInsideFinalSafetyCheckSelectsCancelledTerminalState() throws {
        let archive = try fixture()
        let coordinator = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
        var top = page(["A"], signature: 1)
        top.reachedConversationTop = true
        let source = FakeSyncSource(pages: [top])
        source.onSafetyCheck = { if source.safetyCheckCount == 6 { coordinator.cancel() } }
        let report = coordinator.run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(source.safetyCheckCount, 6)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.coverage, .partial)
        XCTAssertEqual(report.insertedCount, 1)
        XCTAssertEqual(try archive.repository.messages(sessionID: syncSession).map(\.contentRaw), ["A"])
    }

    func testPossibleDuplicateFinalCandidateIsPersistedUnresolved() throws {
        let archive = try fixture()
        let newer = page(["收到", "新消息"], signature: 1, label: "今天 10:00")
        let older = page(["旧消息", "收到"], signature: 2, label: "今天 09:00")
        let confirmed = [newer, older].map { observed in
            var messages = observed.messages
            for index in messages.indices { messages[index].dedupeState = .confirmed }
            return ObservedPage(id: observed.id, capturedAt: observed.capturedAt, messages: messages,
                                confirmedTimeLabels: observed.confirmedTimeLabels, imageSignature: observed.imageSignature)
        }
        let source = FakeSyncSource(pages: confirmed)
        let report = ChatSyncCoordinator(boundary: SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!))
            .run(sessionID: syncSession, startedAt: start, source: source, archive: archive.repository)
        XCTAssertEqual(report.status, .partial)
        let saved = try archive.repository.messages(sessionID: syncSession)
        XCTAssertEqual(saved.first(where: { $0.id == older.messages[1].id })?.dedupeState, .unresolved)
    }

    private func page(_ texts: [String], signature: UInt8, label: String = "") -> ObservedPage {
        let original = syncPage(texts, labels: label.isEmpty ? [] : [label])
        return ObservedPage(id: original.id, capturedAt: original.capturedAt, messages: original.messages,
                            confirmedTimeLabels: original.confirmedTimeLabels, imageSignature: Data([signature]))
    }

    private func fixture() throws -> (repository: ArchiveRepository, store: ArchiveStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x2a, count: 32))
        return (try ArchiveRepository(store: store), store)
    }
}

private final class FakeSyncSource: ChatSyncPageSource {
    var latestVerified = true
    var stopAfterCapture: SyncSafetyStop?
    var stopAfterCaptureCount = 1
    var onCapture: (() -> Void)?
    var onTimeCheck: (() -> Void)?
    var onSafetyCheck: (() -> Void)?
    var timeCheckCount = 0
    var safetyCheckCount = 0
    var advanceAfterCapture: TimeInterval = 0
    var captureCount = 0
    var scrollFractions: [Double] = []
    var now = ISO8601DateFormatter().date(from: "2026-09-23T12:00:00Z")!
    private let pages: [ObservedPage]

    init(pages: [ObservedPage]) { self.pages = pages }
    func safetyStop() -> SyncSafetyStop? {
        safetyCheckCount += 1
        onSafetyCheck?()
        return captureCount >= stopAfterCaptureCount ? stopAfterCapture : nil
    }
    func verifyLatest() -> Bool { latestVerified }
    func capturePage() -> ObservedPage? {
        guard captureCount < pages.count else { return nil }
        defer { captureCount += 1; now.addTimeInterval(advanceAfterCapture); onCapture?() }
        return pages[captureCount]
    }
    func scrollOlder(fraction: Double) -> Bool { scrollFractions.append(fraction); return true }
    func currentTime() -> Date { timeCheckCount += 1; onTimeCheck?(); return now }
}
