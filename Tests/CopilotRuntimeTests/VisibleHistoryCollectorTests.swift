import XCTest
import CoreGraphics
@testable import CopilotRuntime

@MainActor
final class VisibleHistoryCollectorTests: XCTestCase {
    func testDirectIncomingPagesWithoutVisibleTimesContinuePastFirstScroll() async throws {
        let fixture = try makeArchive()
        let latest = try incomingPage(["第五条消息", "第六条消息", "第七条消息"], index: 0)
        let middle = try incomingPage(["第三条消息", "第四条消息", "第五条消息", "第六条消息"], index: 1)
        let oldest = try incomingPage(["第一条消息", "第二条消息", "第三条消息", "第四条消息"], index: 2)
        let source = HistoryFixture(pages: [latest, middle, oldest, oldest])

        let result = await VisibleHistoryCollector().run(sessionID: syncSession,
            source: source, archive: fixture.repository, startedAt: Self.lateToday)

        XCTAssertEqual(result.scannedPages, 4)
        XCTAssertEqual(result.insertedCount, 7)
        XCTAssertEqual(result.coverage, .partial)
        let saved = try fixture.repository.messages(sessionID: syncSession)
        XCTAssertEqual(saved.map(\.contentRaw), ["第一条消息", "第二条消息", "第三条消息", "第四条消息", "第五条消息", "第六条消息", "第七条消息"])
        XCTAssertTrue(saved.allSatisfy { $0.senderConfidence == .inferred && $0.senderSource == .session
            && !$0.timeOCRConfirmed && $0.timeSource == .captureTime })
    }

    private func incomingPage(_ texts: [String], index: Int) throws -> ObservedPage {
        let session = SessionDescriptor(type: .direct, displayName: "张三", localSessionID: syncSession,
            externalID: nil, identitySource: .screenHeader, confidence: 1)
        let capturedAt = Self.lateToday.addingTimeInterval(Double(index * 60))
        let blocks = texts.enumerated().map { offset, text in
            RecognizedBlock(text: text, confidence: 1,
                bounds: CGRect(x: 0.1, y: 0.8 - Double(offset) * 0.15, width: 0.25, height: 0.03))
        }
        let parsed = ChatMessageParser.parse(blocks: blocks, session: session, capturedAt: capturedAt)
        XCTAssertEqual(parsed.map(\.content), texts)
        let target = WindowCaptureTarget(pid: 42, identity: UUID(), appName: "WeChat",
            bundleID: "com.tencent.xinWeChat", title: "张三", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let image = try XCTUnwrap(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let context = WorkContext(target: target, capturedAt: capturedAt, session: session,
            messages: parsed, blocks: blocks, classifications: [], recognitionCoverage: .complete)
        let page = try XCTUnwrap(VisibleHistoryPageBuilder.make(context, messageImage: image, index: index))
        return ObservedPage(id: page.id, capturedAt: page.capturedAt, messages: page.messages,
            confirmedTimeLabels: page.confirmedTimeLabels, imageSignature: Data([UInt8(index)]))
    }

    func testUnverifiedLatestNeverCapturesOrStores() async throws {
        let fixture = try makeArchive()
        let source = HistoryFixture(pages: [syncPage(["消息"])])
        source.latest = false
        let result = await VisibleHistoryCollector().run(sessionID: syncSession,
                                                          source: source, archive: fixture.repository)
        XCTAssertEqual(result.source, .visibleWindow)
        XCTAssertEqual(result.scannedPages, 0)
        XCTAssertEqual(source.captureCount, 0)
        XCTAssertTrue(try fixture.repository.messages(sessionID: syncSession).isEmpty)
    }

    func testLatestSeekingDoesNotConsumeHistoryScanBudget() async throws {
        let fixture = try makeArchive()
        var page = syncPage(["较新消息", "另一条消息"], labels: ["今天 10:00"])
        page.reachedConversationTop = true
        let source = HistoryFixture(pages: [page])
        source.latestDelayNanoseconds = 200_000_000
        let result = await VisibleHistoryCollector(maximumDuration: 0.1)
            .run(sessionID: syncSession, source: source, archive: fixture.repository)
        XCTAssertEqual(result.scannedPages, 1)
    }

    func testSameVisiblePageSignatureDoesNotStoreMessagesTwice() throws {
        let fixture = try makeArchive()
        let page = syncPage(["甲", "乙"])
        let run = VisibleHistoryPageBuilder.runID(sessionID: syncSession,
                                                  imageSignature: Data([8, 7, 6]))
        XCTAssertEqual(try fixture.repository.insertSyncCandidates(page.messages, archivedSeenAt: [:],
            sessionID: syncSession, syncID: run, idempotentIfRunExists: true).count, 2)
        XCTAssertEqual(try fixture.repository.insertSyncCandidates(page.messages, archivedSeenAt: [:],
            sessionID: syncSession, syncID: run, idempotentIfRunExists: true).count, 0)
        XCTAssertEqual(try fixture.repository.messages(sessionID: syncSession).count, 2)
    }

    func testMultipleVisiblePagesStitchOverlapAndStoreOnce() async throws {
        let fixture = try makeArchive()
        var latest = syncPage(["丙", "丁", "戊"], labels: ["今天 10:00"])
        latest = ObservedPage(id: latest.id, capturedAt: latest.capturedAt,
                              messages: latest.messages, confirmedTimeLabels: latest.confirmedTimeLabels,
                              imageSignature: Data([1]))
        var older = syncPage(["甲", "乙", "丙", "丁"], labels: ["今天 09:00"])
        older = ObservedPage(id: older.id, capturedAt: older.capturedAt,
                             messages: older.messages, confirmedTimeLabels: older.confirmedTimeLabels,
                             imageSignature: Data([2]))
        older.reachedConversationTop = true
        let source = HistoryFixture(pages: [latest, older])
        let result = await VisibleHistoryCollector().run(sessionID: syncSession,
            source: source, archive: fixture.repository, startedAt: Self.lateToday)
        XCTAssertEqual(result.status, .complete)
        XCTAssertEqual(result.insertedCount, 5)
        XCTAssertEqual(result.scannedPages, 2)
        XCTAssertEqual(source.scrolls, [0.4])
        XCTAssertEqual(try fixture.repository.messages(sessionID: syncSession).map(\.contentRaw),
                       ["甲", "乙", "丙", "丁", "戊"])
    }

    func testPullSkipsAlreadySavedLatestScreenButKeepsOlderUnreadMessages() async throws {
        let fixture = try makeArchive()
        let newestBase = syncPage(["丙", "丁", "戊"], labels: ["今天 10:00"])
        let newest = ObservedPage(id: newestBase.id, capturedAt: newestBase.capturedAt,
            messages: newestBase.messages, confirmedTimeLabels: newestBase.confirmedTimeLabels,
            imageSignature: Data([5]))
        let oldBase = syncPage(["甲", "乙", "丙", "丁"], labels: ["昨天 09:00"])
        let older = ObservedPage(id: oldBase.id, capturedAt: oldBase.capturedAt,
            messages: oldBase.messages, confirmedTimeLabels: oldBase.confirmedTimeLabels,
            imageSignature: Data([6]))
        let pageID = VisibleHistoryPageBuilder.runID(sessionID: syncSession,
                                                     imageSignature: newest.imageSignature)
        _ = try fixture.repository.insertSyncCandidates(newest.messages, archivedSeenAt: [:],
            sessionID: syncSession, syncID: pageID, idempotentIfRunExists: true)
        let source = HistoryFixture(pages: [newest, older])
        let result = await VisibleHistoryCollector().run(sessionID: syncSession,
            source: source, archive: fixture.repository, startedAt: Self.lateToday)
        XCTAssertEqual(result.insertedCount, 2)
        XCTAssertEqual(try fixture.repository.messages(sessionID: syncSession).map(\.contentRaw),
                       ["甲", "乙", "丙", "丁", "戊"])
    }

    func testDisconnectedOlderPageIsNotSavedAsContinuousHistory() async throws {
        let fixture = try makeArchive()
        let newestBase = syncPage(["新甲", "新乙"], labels: ["今天 10:00"])
        let newest = ObservedPage(id: newestBase.id, capturedAt: newestBase.capturedAt,
            messages: newestBase.messages, confirmedTimeLabels: newestBase.confirmedTimeLabels,
            imageSignature: Data([11]))
        let olderBase = syncPage(["旧甲", "旧乙"], labels: ["昨天 09:00"])
        let older = ObservedPage(id: olderBase.id, capturedAt: olderBase.capturedAt,
            messages: olderBase.messages, confirmedTimeLabels: olderBase.confirmedTimeLabels,
            imageSignature: Data([12]))
        let source = HistoryFixture(pages: [newest, older])

        let result = await VisibleHistoryCollector().run(sessionID: syncSession,
            source: source, archive: fixture.repository, startedAt: Self.lateToday)

        XCTAssertEqual(result.status, .partial)
        XCTAssertEqual(result.scannedPages, 2)
        XCTAssertEqual(result.insertedCount, 2)
        XCTAssertEqual(try fixture.repository.messages(sessionID: syncSession).map(\.contentRaw),
                       ["新甲", "新乙"])
    }

    private func makeArchive() throws -> (repository: ArchiveRepository, store: ArchiveStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("archive.sqlite"),
                                     key: Data(repeating: 0x51, count: 32))
        return (try ArchiveRepository(store: store), store)
    }

    private static var lateToday: Date {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(23 * 3600)
    }
}

@MainActor
private final class HistoryFixture: VisibleHistoryPageSource {
    var latest = true
    var latestDelayNanoseconds: UInt64 = 0
    var captureCount = 0
    var scrolls: [Double] = []
    let pages: [ObservedPage]
    init(pages: [ObservedPage]) { self.pages = pages }
    func safetyStop() -> SyncSafetyStop? { nil }
    func verifyLatest() async -> Bool {
        if latestDelayNanoseconds > 0 { try? await Task.sleep(nanoseconds: latestDelayNanoseconds) }
        return latest
    }
    func capturePage(index: Int) async -> ObservedPage? {
        captureCount += 1
        return index < pages.count ? pages[index] : nil
    }
    func scrollOlder(fraction: Double) async -> Bool { scrolls.append(fraction); return true }
}
