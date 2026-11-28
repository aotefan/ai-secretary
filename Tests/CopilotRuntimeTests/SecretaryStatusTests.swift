import XCTest
@testable import CopilotRuntime

final class SecretaryStatusTests: XCTestCase {
    func testCollapsedWithoutRecognizedPageKeepsExtraControlsOutOfFixedHeightPanel() {
        let unavailable = SecretaryControlsPresentation(hasResult: false,
            hasCaptureTarget: true, providersEnabled: true)
        XCTAssertFalse(unavailable.showPageAnalysis)
        XCTAssertFalse(unavailable.showHistoryPull)

        let permissionFailure = SecretaryControlsPresentation(hasResult: false,
            hasCaptureTarget: true, providersEnabled: true, screenPermissionMissing: true)
        XCTAssertFalse(permissionFailure.showWindowSummary)

        let ready = SecretaryControlsPresentation(hasResult: true,
            hasCaptureTarget: true, providersEnabled: true)
        XCTAssertTrue(ready.showPageAnalysis)
        XCTAssertTrue(ready.showHistoryPull)
    }

    func testAIEntryShowsEnabledProvidersAndOffersAnalysisForCurrentPage() {
        let before = AIEntryPresentation(jevEnabled: true, gptEnabled: false, report: nil)
        XCTAssertEqual(before.status, "AI 已启用：Jev · 等待当前屏文字")
        XCTAssertFalse(before.canAnalyze)

        let report = SyncReport(sessionID: UUID(), syncID: UUID(), insertedCount: 2,
                                scannedPages: 1, coverage: .partial, status: .partial,
                                reason: "部分采集", source: .visiblePage)
        let after = AIEntryPresentation(jevEnabled: true, gptEnabled: true, report: report)
        XCTAssertEqual(after.status, "AI 已启用：Jev、GPT · 可分析当前屏")
        XCTAssertTrue(after.canAnalyze)
    }

    func testAIEntryDoesNotOfferAnalysisForFailedOrUntrustedReports() {
        for source: SyncReportSource in [.injectedPages, .visibleWindow, .visiblePage] {
            let report = SyncReport(sessionID: UUID(), syncID: UUID(), insertedCount: 0,
                                    scannedPages: 0, coverage: .partial, status: .failed,
                                    reason: "失败", source: source)
            XCTAssertFalse(AIEntryPresentation(jevEnabled: false, gptEnabled: true,
                                               report: report).canAnalyze)
        }
        XCTAssertNil(AIEntryPresentation(jevEnabled: false, gptEnabled: false, report: nil).status)
    }

    func testPartialResultIsVisibleInAutomaticAndManualModes() {
        for automatic in [true, false] {
            let status = SecretaryStatus(state: .ready, trusted: true, hasCaptureTarget: true,
                                         hasResult: true, automaticRecognitionEnabled: automatic,
                                         windowStatus: "Connected", recognitionCoverage: .partial)
            XCTAssertEqual(status.text, "部分识别 · 图片或未知内容未读取")
        }
    }

    func testUnclassifiedPageExplainsWhyNoChatBodyWasRecognized() {
        let status = SecretaryStatus(state: .ready, trusted: true, hasCaptureTarget: true,
            hasResult: true, automaticRecognitionEnabled: true, windowStatus: "Connected",
            recognitionCoverage: .partial, hasRecognizedText: false)
        XCTAssertEqual(status.text, "聊天正文未识别 · 消息类型未确认")
    }

    func testFailureMessageTakesPriorityInBothModes() {
        for failure: ContextFailure in [.permission, .capture, .recognition, .empty, .header, .sessionRegistry] {
            for automatic in [true, false] {
                let state = ContextManager.State.failed(failure)
                let status = SecretaryStatus(state: state, trusted: true, hasCaptureTarget: true,
                                             hasResult: false, automaticRecognitionEnabled: automatic,
                                             windowStatus: "Connected")
                XCTAssertEqual(status.text, state.message)
            }
        }
    }

    func testFailureMessageTakesPriorityOverUnavailableWindowAndPermissionHints() {
        let state = ContextManager.State.failed(.permission)
        let status = SecretaryStatus(state: state, trusted: false, hasCaptureTarget: false,
                                     hasResult: false, automaticRecognitionEnabled: false,
                                     windowStatus: "请切换到微信窗口")

        XCTAssertEqual(status.text, state.message)
    }

    func testProcessingStateRemainsVisibleWhenAutomaticRecognitionIsOff() {
        for state: ContextManager.State in [.capturing, .detectingLayout, .recognizingHeader, .recognizingMessages] {
            let status = SecretaryStatus(state: state, trusted: true, hasCaptureTarget: true,
                                         hasResult: true, automaticRecognitionEnabled: false,
                                         windowStatus: "Connected")
            XCTAssertEqual(status.text, state.message)
        }
    }

    func testAutomaticModeAndCompletedResultHaveDistinctPresentation() {
        let idle = SecretaryStatus(state: .idle, trusted: true, hasCaptureTarget: true,
                                   hasResult: false, automaticRecognitionEnabled: true,
                                   windowStatus: "Connected")
        let ready = SecretaryStatus(state: .ready, trusted: true, hasCaptureTarget: true,
                                    hasResult: true, automaticRecognitionEnabled: true,
                                    windowStatus: "Connected")
        let manual = SecretaryStatus(state: .ready, trusted: true, hasCaptureTarget: true,
                                     hasResult: true, automaticRecognitionEnabled: false,
                                     windowStatus: "Connected")

        XCTAssertEqual(idle.text, "切换微信会话或滚动消息后自动识别")
        XCTAssertEqual(ready.text, "文字已识别 · 切换会话或滚动可更新")
        XCTAssertEqual(manual.text, "自动识别已关闭 · 可手动识别")
    }

    func testUnavailableWindowShowsConnectionStatus() {
        let status = SecretaryStatus(state: .idle, trusted: true, hasCaptureTarget: false,
                                     hasResult: false, automaticRecognitionEnabled: true,
                                     windowStatus: "请切换到微信窗口")

        XCTAssertEqual(status.text, "请切换到微信窗口")
    }
}
