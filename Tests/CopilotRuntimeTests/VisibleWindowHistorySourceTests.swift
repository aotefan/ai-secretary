import XCTest
@testable import CopilotRuntime

@MainActor
final class VisibleWindowHistorySourceTests: XCTestCase {
    func testLatestSeekingContinuesPastThirtyChangingScreens() async {
        var scrolls = 0
        let source = VisibleWindowHistorySource(
            safety: { nil },
            capture: { _ in nil },
            signature: { Data([UInt8(min(scrolls, 32))]) },
            scroll: { _ in scrolls += 1; return true },
            latestSettleNanoseconds: 0)

        let reachedLatest = await source.verifyLatest()
        XCTAssertTrue(reachedLatest)
        XCTAssertEqual(scrolls, 33)
    }

    func testLatestSeekingStopsAfterBoundedScrolling() async {
        var scrolls = 0
        let source = VisibleWindowHistorySource(
            safety: { nil },
            capture: { _ in nil },
            signature: { Data([UInt8(scrolls % 251), UInt8(scrolls / 251)]) },
            scroll: { _ in scrolls += 1; return true },
            latestSettleNanoseconds: 0)

        let reachedLatest = await source.verifyLatest()
        XCTAssertFalse(reachedLatest)
        XCTAssertEqual(scrolls, 180)
    }
}
