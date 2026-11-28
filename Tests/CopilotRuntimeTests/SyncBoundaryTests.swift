import XCTest
@testable import CopilotRuntime

final class SyncBoundaryTests: XCTestCase {
    func testParserInheritedTimeMaintainsPageContinuityToDateBoundary() throws {
        let pages = try [parsedSyncPage(["B", "C", "D"]), parsedSyncPage(["A", "B", "C"])]
        XCTAssertEqual(boundary.evaluate(pages: pages, archived: [], startedAt: start).coverage, .complete)
    }

    func testInferredNamedSenderCannotEstablishArchiveBoundary() throws {
        let page = try syncPageWithEvidence(syncPage(["A", "B"], labels: ["今天 10:00"]),
                                            fields: ["senderConfidence": "inferred", "senderSource": "session"])
        XCTAssertEqual(boundary.evaluate(pages: [page], archived: page.messages, startedAt: start), .continue)
    }

    private var boundary: SyncBoundary { SyncBoundary(timeZone: TimeZone(secondsFromGMT: 0)!) }
    private var start: Date { ISO8601DateFormatter().date(from: "2026-09-23T12:00:00Z")! }

    func testNewMessagesBeyondOnePageContinueUntilOldContinuousAnchor() {
        let archived = syncPage(["A", "B", "C"]).messages
        let latest = syncPage(["E", "F", "G"], labels: ["今天 10:00"])
        let middle = syncPage(["C", "D", "E", "F"], labels: ["今天 09:00"])
        let oldest = syncPage(["A", "B", "C", "D"], labels: ["今天 08:00"])
        XCTAssertEqual(boundary.evaluate(pages: [latest], archived: archived, startedAt: start), .continue)
        XCTAssertEqual(boundary.evaluate(pages: [latest, middle], archived: archived, startedAt: start), .continue)
        XCTAssertEqual(boundary.evaluate(pages: [latest, middle, oldest], archived: archived, startedAt: start).coverage, .complete)
    }

    func testSingleArchiveAnchorCannotComplete() {
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["B", "C"], labels: ["今天 10:00"])],
                                          archived: syncPage(["A", "B"]).messages, startedAt: start), .continue)
    }

    func testUnknownClockAndAmbiguousLabelsArePartial() {
        for labels in [[], ["10:00"], ["星期二 10:00"], ["昨天"], ["昨天 99:99"], ["2026-02-30 10:00"]] as [[String]] {
            XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: labels)], archived: [], startedAt: start).coverage, .partial)
        }
    }

    func testLiveHistoryCanCrossUndatedPagesUntilOlderDatedSeparator() {
        let latest = syncPage(["C", "D", "E"])
        let older = syncPage(["A", "B", "C", "D"], labels: ["昨天 11:59"])
        XCTAssertEqual(boundary.evaluateVisibleHistory(pages: [latest], archived: [],
                                                       startedAt: start), .continue)
        XCTAssertEqual(boundary.evaluateVisibleHistory(pages: [latest, older], archived: [],
                                                       startedAt: start).coverage, .complete)
    }

    func testLiveInferredSenderOverlapStillRequiresProvenDateBoundary() throws {
        let fields: [String: Any] = ["senderConfidence": "inferred", "senderSource": "session",
                                     "timeSource": "captureTime", "timeOCRConfirmed": false]
        let latest = try syncPageWithEvidence(syncPage(["C", "D", "E"]), fields: fields)
        let older = try syncPageWithEvidence(syncPage(["A", "B", "C", "D"]), fields: fields)
        XCTAssertEqual(boundary.evaluateVisibleHistory(pages: [latest, older], archived: older.messages,
            startedAt: start), .continue)
        let dated = ObservedPage(id: older.id, capturedAt: older.capturedAt, messages: older.messages,
            confirmedTimeLabels: ["昨天 11:59"], imageSignature: older.imageSignature)
        XCTAssertEqual(boundary.evaluateVisibleHistory(pages: [latest, dated], archived: [],
            startedAt: start).coverage, .complete)
    }

    func testRelativeDatesUseStartDayNotCaptureDate() {
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: ["昨天 11:59"])], archived: [], startedAt: start).coverage, .complete)
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: ["昨天 23:06"])], archived: [], startedAt: start), .continue)
    }

    func testAbsoluteDateBoundaryAndFutureDate() {
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: ["2026年9月22日 12:00"])], archived: [], startedAt: start).coverage, .complete)
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: ["2027-01-01 10:00"])], archived: [], startedAt: start).coverage, .partial)
    }

    func testDisconnectedPagesDoNotClaimCompleteEvenWithOldDate() {
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["D", "E"], labels: ["今天 10:00"]),
                                               syncPage(["A", "B"], labels: ["昨天 10:00"])],
                                          archived: [], startedAt: start).coverage, .partial)
    }

    func testRepeatedDSTMinuteIsAmbiguous() {
        let boundary = SyncBoundary(timeZone: TimeZone(identifier: "America/New_York")!)
        let start = ISO8601DateFormatter().date(from: "2026-11-02T12:00:00Z")!
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A"], labels: ["昨天 01:30"])],
                                          archived: [], startedAt: start).coverage, .partial)
    }

    func testTimeLabelsOutOfOrderCannotProveCoverage() {
        XCTAssertEqual(boundary.evaluate(pages: [syncPage(["A", "B"], labels: ["今天 10:00", "昨天 10:00"])],
                                          archived: [], startedAt: start).coverage, .partial)
    }

    func testExplicitConversationTopCanCompleteWithoutClockButEmptyUnknownPageCannot() {
        var page = syncPage([])
        XCTAssertEqual(boundary.evaluate(pages: [page], archived: [], startedAt: start).coverage, .partial)
        page.reachedConversationTop = true
        XCTAssertEqual(boundary.evaluate(pages: [page], archived: [], startedAt: start).coverage, .complete)
    }
}
