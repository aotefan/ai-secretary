import XCTest
@testable import CopilotCore

final class PanelPlacementTests: XCTestCase {
    let screen = CGRect(x: 0, y: 40, width: 1440, height: 840)

    func testAttachesRightWithoutGap() {
        let result = PanelPlacement.place(target: CGRect(x: 100, y: 200, width: 700, height: 600), screens: [screen])!
        XCTAssertEqual(result.frame, CGRect(x: 800, y: 580, width: 320, height: 220))
        XCTAssertFalse(result.compact)
    }

    func testSwitchesLeftNearRightEdge() {
        let result = PanelPlacement.place(target: CGRect(x: 600, y: 200, width: 800, height: 600), screens: [screen])!
        XCTAssertEqual(result.frame.maxX, 600)
    }

    func testFullWidthWindowUsesVisibleCompactPanel() {
        let result = PanelPlacement.place(target: screen, screens: [screen])!
        XCTAssertTrue(result.compact)
        XCTAssertEqual(result.frame.size, CGSize(width: 320, height: 112))
        XCTAssertTrue(screen.contains(result.frame))
    }

    func testCompactExpandedPanelKeepsRequestedHeightWithinTargetAndScreen() {
        let target = CGRect(x: 0, y: 40, width: 1440, height: 500)
        let expanded = PanelPlacement.place(target: target, screens: [screen],
                                             panelSize: CGSize(width: 320, height: 420))!
        XCTAssertTrue(expanded.compact)
        XCTAssertEqual(expanded.frame.height, 420)
        XCTAssertTrue(screen.contains(expanded.frame))
        let capped = PanelPlacement.place(target: target, screens: [screen],
                                          panelSize: CGSize(width: 320, height: 900))!
        XCTAssertEqual(capped.frame.height, 500)
        let shortScreen = CGRect(x: 0, y: 40, width: 1440, height: 300)
        let screenCapped = PanelPlacement.place(target: target, screens: [shortScreen],
                                                panelSize: CGSize(width: 320, height: 900))!
        XCTAssertEqual(screenCapped.frame.height, 300)
    }

    func testUserWidthIsClampedToThreeHundredThroughFiveTwenty() {
        XCTAssertEqual(PanelSizePolicy.clampedWidth(240), 300)
        XCTAssertEqual(PanelSizePolicy.clampedWidth(410), 410)
        XCTAssertEqual(PanelSizePolicy.clampedWidth(700), 520)
    }

    func testExpandedHeightStaysWithinTargetAndVisibleScreen() {
        XCTAssertEqual(PanelSizePolicy.expandedHeight(contentHeight: 900, targetHeight: 480, screenHeight: 700), 480)
        XCTAssertEqual(PanelSizePolicy.expandedHeight(contentHeight: 900, targetHeight: 800, screenHeight: 620), 620)
        XCTAssertEqual(PanelSizePolicy.expandedHeight(contentHeight: 100, targetHeight: 500, screenHeight: 600), 320)
    }

    func testExpandedPanelNeverGrowsBelowShortTarget() {
        let target = CGRect(x: 100, y: 300, width: 600, height: 350)
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let placement = PanelPlacement.place(target: target, screens: [screen],
            panelSize: CGSize(width: 320, height: 700))
        XCTAssertEqual(placement?.frame.height, 350)
        XCTAssertEqual(placement?.frame.minY, target.minY)
    }

    func testArbitraryPanelSizeStillAttachesWithZeroGap() {
        let placement = PanelPlacement.place(target: CGRect(x: 100, y: 100, width: 600, height: 520),
                                             screens: [CGRect(x: 0, y: 0, width: 1400, height: 900)],
                                             panelSize: CGSize(width: 440, height: 480))!
        XCTAssertEqual(placement.frame.minX, 700)
        XCTAssertEqual(placement.frame.width, 440)
        XCTAssertEqual(placement.frame.height, 480)
    }

    func testPanelHeightIsLimitedByTargetAndScreen() {
        let placement = PanelPlacement.place(target: CGRect(x: 100, y: 100, width: 600, height: 400),
                                             screens: [CGRect(x: 0, y: 0, width: 1400, height: 350)],
                                             panelSize: CGSize(width: 440, height: 480))!
        XCTAssertEqual(placement.frame.height, 350)
    }

    func testCompactPanelRetainsRequestedWidthExceptOnNarrowScreen() {
        let target = CGRect(x: 0, y: 0, width: 700, height: 500)
        let normal = PanelPlacement.place(target: target, screens: [target],
                                          panelSize: CGSize(width: 410, height: 220))!
        XCTAssertTrue(normal.compact)
        XCTAssertEqual(normal.frame.width, 410)

        let narrow = CGRect(x: 0, y: 0, width: 250, height: 500)
        let constrained = PanelPlacement.place(target: narrow, screens: [narrow],
                                               panelSize: CGSize(width: 320, height: 220))!
        XCTAssertEqual(constrained.frame.width, 250)
    }

    func testScreenSelectionReturnsClosestDisplayForOffscreenTarget() {
        let left = CGRect(x: -1920, y: 40, width: 1920, height: 1040)
        XCTAssertEqual(PanelPlacement.screen(for: CGRect(x: -2500, y: 200, width: 600, height: 500),
                                              screens: [screen, left]), left)
    }

    func testSelectsNegativeCoordinateScreen() {
        let left = CGRect(x: -1920, y: 40, width: 1920, height: 1040)
        let result = PanelPlacement.place(target: CGRect(x: -1700, y: 200, width: 800, height: 600), screens: [screen, left])!
        XCTAssertTrue(left.contains(result.frame))
        XCTAssertEqual(result.frame.minX, -900)
    }

    func testChoosesUpperDisplayAndConvertsAXCoordinates() {
        let upper = CGRect(x: 0, y: 900, width: 1440, height: 900)
        let target = PanelPlacement.fromAX(CGRect(x: 100, y: -800, width: 600, height: 500), primaryHeight: 900)
        XCTAssertEqual(target.minY, 1200)
        XCTAssertTrue(upper.contains(PanelPlacement.place(target: target, screens: [screen, upper])!.frame))
    }

    func testRemovedScreenClampsToRemainingDisplay() {
        let result = PanelPlacement.place(target: CGRect(x: -1700, y: 1200, width: 800, height: 600), screens: [screen])!
        XCTAssertTrue(screen.contains(result.frame))
    }

    func testTinyDisplayAndMissingScreens() {
        let tiny = CGRect(x: 10, y: 10, width: 180, height: 90)
        let result = PanelPlacement.place(target: tiny, screens: [tiny])!
        XCTAssertTrue(tiny.contains(result.frame))
        XCTAssertNil(PanelPlacement.place(target: screen, screens: []))
    }

    func testRejectsInvalidTargetGeometry() {
        XCTAssertNil(PanelPlacement.place(target: .zero, screens: [screen]))
    }

    func testScopeAndExcludedApplications() {
        XCTAssertTrue(FollowPolicy.accepts(bundleID: "com.tencent.xinWeChat", ownBundleID: "test.copilot", mode: .weChat))
        XCTAssertFalse(FollowPolicy.accepts(bundleID: "com.apple.Safari", ownBundleID: "test.copilot", mode: .weChat))
        XCTAssertTrue(FollowPolicy.accepts(bundleID: "com.apple.Safari", ownBundleID: "test.copilot", mode: .activeApp))
        XCTAssertFalse(FollowPolicy.accepts(bundleID: "test.copilot", ownBundleID: "test.copilot", mode: .activeApp))
        XCTAssertFalse(FollowPolicy.accepts(bundleID: "com.apple.systempreferences", ownBundleID: "test.copilot", mode: .activeApp))
        XCTAssertFalse(FollowPolicy.accepts(bundleID: nil, ownBundleID: "test.copilot", mode: .activeApp))
    }
}
