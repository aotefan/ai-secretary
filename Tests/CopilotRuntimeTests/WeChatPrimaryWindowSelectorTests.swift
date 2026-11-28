import XCTest
@testable import CopilotRuntime

final class WeChatPrimaryWindowSelectorTests: XCTestCase {
    func testKeepsPinnedChatWindowWhenAuxiliaryWindowBecomesFocusedAndMain() {
        let candidates = [
            WeChatWindowCandidate(title: "项目群", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "图片查看器", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertEqual(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: 0), 0)
    }

    func testKeepsMinimizedPinnedChatWindowInsteadOfSelectingAuxiliaryWindow() {
        let candidates = [
            WeChatWindowCandidate(title: "项目群", isStandard: true, isMinimized: true,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "小程序", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertEqual(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: 0), 0)
    }

    func testDoesNotRetargetAuxiliaryWindowAfterPinnedChatWindowDisappears() {
        let candidates = [
            WeChatWindowCandidate(title: "图片查看器", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertNil(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil))
    }

    func testPrefersExplicitWeChatWindowOverFocusedAuxiliaryWindow() {
        let candidates = [
            WeChatWindowCandidate(title: "微信", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "小程序", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertEqual(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil), 0)
    }

    func testRejectsSingleUnknownWindowEvenWhenItIsFocusedAndMain() {
        let candidates = [
            WeChatWindowCandidate(title: "项目群", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertNil(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil))
    }

    func testDoesNotGuessFocusedAuxiliaryWindowWhenInitialWindowsAreAmbiguous() {
        let candidates = [
            WeChatWindowCandidate(title: "项目群", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "图片查看器", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertNil(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil))
    }

    func testDoesNotTreatMatchingGeometryAsProofOfRecreatedChatWindow() {
        let candidates = [
            WeChatWindowCandidate(title: "图片查看器", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "项目群", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertNil(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil))
    }

    func testRecoversExplicitWeChatWindowAfterPinnedWindowWasDestroyed() {
        let candidates = [
            WeChatWindowCandidate(title: "图片查看器", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true),
            WeChatWindowCandidate(title: "WeChat", isStandard: true, isMinimized: false,
                                  hasUsableFrame: true)
        ]

        XCTAssertEqual(WeChatPrimaryWindowSelector.selectIndex(in: candidates, pinnedIndex: nil), 1)
    }
}
