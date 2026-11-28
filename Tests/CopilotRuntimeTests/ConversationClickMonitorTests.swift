import XCTest
@testable import CopilotRuntime

final class ConversationClickMonitorTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 80, width: 600, height: 500)

    func testConversationListIncludesOnlyLeftThirtyPercentOfWindow() {
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 150, y: 200), windowFrame: frame))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 279, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 281, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 99, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 150, y: 581), windowFrame: frame))
    }

    func testInvalidWindowCannotMatchAConversationClick() {
        XCTAssertFalse(ConversationClickRegion.contains(.zero, windowFrame: .zero))
    }

    func testConversationListSupportsNegativeXCoordinates() {
        let leftDisplayWindow = CGRect(x: -1200, y: 80, width: 600, height: 500)

        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: -1200, y: 200), windowFrame: leftDisplayWindow))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: -1021, y: 200), windowFrame: leftDisplayWindow))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: -1020, y: 200), windowFrame: leftDisplayWindow))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: -1201, y: 200), windowFrame: leftDisplayWindow))
    }

    func testConversationListSupportsNegativeYCoordinates() {
        let upperDisplayWindow = CGRect(x: 100, y: -700, width: 600, height: 500)

        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 150, y: -700), windowFrame: upperDisplayWindow))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 150, y: -201), windowFrame: upperDisplayWindow))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 150, y: -200), windowFrame: upperDisplayWindow))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 150, y: -701), windowFrame: upperDisplayWindow))
    }

    func testHitRegionMovesWithWindowAcrossDisplayOrigins() {
        let origins = [CGPoint(x: 100, y: 80), CGPoint(x: -1800, y: 80),
                       CGPoint(x: 2020, y: 80), CGPoint(x: 100, y: -1000)]
        for origin in origins {
            let window = CGRect(origin: origin, size: CGSize(width: 600, height: 500))
            XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: origin.x + 100, y: origin.y + 100),
                                                          windowFrame: window))
            XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: origin.x + 400, y: origin.y + 100),
                                                           windowFrame: window))
        }
    }

    func testWindowSpanningDisplaysUsesItsWholeFrameForThirtyPercent() {
        let crossingOrigin = CGRect(x: -120, y: -100, width: 1000, height: 800)
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: -50, y: -50), windowFrame: crossingOrigin))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 50, y: 200), windowFrame: crossingOrigin))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 179, y: 699), windowFrame: crossingOrigin))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 180, y: 200), windowFrame: crossingOrigin))

        let crossingRightDisplay = CGRect(x: 1800, y: 900, width: 800, height: 500)
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 2000, y: 1000), windowFrame: crossingRightDisplay))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 2040, y: 1000), windowFrame: crossingRightDisplay))
    }

    func testExactThirtyPercentBoundaryIsExcluded() {
        let boundary: CGFloat = 280

        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: boundary.nextDown, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: boundary, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: boundary.nextUp, y: 200), windowFrame: frame))
    }

    func testScrollOnlyTriggersInsideChatMessageArea() {
        XCTAssertTrue(ConversationScrollRegion.contains(CGPoint(x: 400, y: 300), windowFrame: frame))
        XCTAssertTrue(ConversationScrollRegion.contains(CGPoint(x: 695, y: 550), windowFrame: frame))
        XCTAssertFalse(ConversationScrollRegion.contains(CGPoint(x: 150, y: 300), windowFrame: frame))
        XCTAssertFalse(ConversationScrollRegion.contains(CGPoint(x: 400, y: 100), windowFrame: frame))
        XCTAssertFalse(ConversationScrollRegion.contains(CGPoint(x: 400, y: 570), windowFrame: frame))
    }

    func testDragReleaseTriggersOnlyAfterRealMovement() {
        var tracker = ConversationDragTracker()
        tracker.began(CGPoint(x: 995, y: 300))
        tracker.moved(CGPoint(x: 994, y: 303))
        XCTAssertNil(tracker.ended(CGPoint(x: 994, y: 303)))
        tracker.began(CGPoint(x: 995, y: 300))
        tracker.moved(CGPoint(x: 995, y: 470))
        XCTAssertEqual(tracker.ended(CGPoint(x: 995, y: 470)), CGPoint(x: 995, y: 470))
        XCTAssertNil(tracker.ended(CGPoint(x: 995, y: 470)))
    }
}
