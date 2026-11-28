import XCTest
@testable import CopilotRuntime

final class VisiblePageOrderTests: XCTestCase {
    func testInsertsNewMessagesAroundMiddleAnchorWithoutMovingEarlierArchive() {
        let old = (0..<3).map { _ in UUID() }
        let additions = (0..<2).map { _ in UUID() }
        XCTAssertEqual(VisiblePageOrder.merge(existing: old,
            observed: [additions[0], old[1], additions[1]], previousVisible: [], direction: .unknown),
            [old[0], additions[0], old[1], additions[1], old[2]])
    }

    func testOlderViewportWithoutOverlapPrecedesPriorViewport() {
        let old = (0..<3).map { _ in UUID() }
        let older = [UUID(), UUID()]
        XCTAssertEqual(VisiblePageOrder.merge(existing: old, observed: older,
            previousVisible: [old[1], old[2]], direction: .older),
            [old[0]] + older + [old[1], old[2]])
    }

    func testUnanchoredViewportWithUnknownDirectionIsDeferred() {
        XCTAssertNil(VisiblePageOrder.merge(existing: [UUID()], observed: [UUID()],
            previousVisible: [], direction: .unknown))
    }

    func testConflictingExistingAnchorsDoNotReorderNewMessagesArbitrarily() {
        let existing = [UUID(), UUID(), UUID()]
        let newcomer = UUID()
        XCTAssertNil(VisiblePageOrder.merge(existing: existing,
            observed: [existing[2], newcomer, existing[0]], previousVisible: [], direction: .older))
    }
}
