import XCTest
import AppKit
import SwiftUI
import AXSwift
@testable import CopilotRuntime

private final class FakeConversationClickMonitor: ConversationClickMonitoring {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: ((CGPoint) -> Void)?
    private var scrollHandler: ((CGPoint, VisiblePageDirection) -> Void)?

    func start(clickHandler: @escaping (CGPoint) -> Void,
               scrollHandler: @escaping (CGPoint, VisiblePageDirection) -> Void) {
        startCount += 1
        self.handler = clickHandler
        self.scrollHandler = scrollHandler
    }

    func stop() {
        stopCount += 1
        handler = nil
        scrollHandler = nil
    }

    func click(_ point: CGPoint) { handler?(point) }
    func scroll(_ point: CGPoint) { scrollHandler?(point, .unknown) }
}

private struct ReviewSheetHarness: View {
    let image: CGImage
    @State private var presented = true

    var body: some View {
        Text("synthetic review host").sheet(isPresented: $presented) {
            MessageRegionReviewView(image: image, onCancel: { presented = false }, onConfirm: { _, _ in })
        }
    }
}

final class RecoveryTests: XCTestCase {
    @MainActor func testConversationBackgroundCannotBeAppliedToAnotherSessionAndClearsOnStop() async throws {
        let model = inlineModel()
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        let session = try XCTUnwrap(model.context.result?.session?.localSessionID)
        let other = UUID()
        let background = ConversationBackground(relationship: "客户", facts: "尚未确认交期", goal: "避免过度承诺")
        XCTAssertFalse(model.setConversationBackground(background, sessionID: other))
        XCTAssertTrue(model.conversationBackground(for: other).isEmpty)
        XCTAssertTrue(model.setConversationBackground(background, sessionID: session))
        XCTAssertEqual(model.conversationBackground(for: session), background)
        XCTAssertTrue(model.conversationBackground(for: other).isEmpty)
        model.stop()
        XCTAssertTrue(model.conversationBackground(for: session).isEmpty)
    }

    @MainActor func testSyntheticModelCanStartWithoutObservingRealSystemWindows() {
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(), observesSystemWindows: false)
        defer { model.stop() }
        model.trusted = true
        let fixture = weChatSnapshot()
        model.snapshot = fixture

        model.start()

        XCTAssertEqual(model.snapshot?.identity, fixture.identity)
        XCTAssertNotNil(model.captureTarget)
    }

    @MainActor func testSuccessfulResultExpandsPanelWithoutCreatingResultWindow() async throws {
        let model = inlineModel()
        defer { model.stop() }
        let activeBefore = NSApp.isActive
        XCTAssertFalse(model.expanded)

        await model.context.start(try XCTUnwrap(model.captureTarget))?.value

        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertFalse(model.panel.isKeyWindow)
        XCTAssertEqual(NSApp.isActive, activeBefore)
        if !model.compact { XCTAssertGreaterThan(model.panel.frame.height, 220) }
        XCTAssertFalse(NSApp.windows.contains { $0.title == "识别结果 · AI秘书" })
    }

    @MainActor func testVisibleMessageRowsGrowPanelUntilVisibleScreenLimit() async throws {
        let blocks = (0..<12).map { index in
            RecognizedBlock(text: "第\(index + 1)条聊天消息的正文", confidence: 0.95,
                            bounds: CGRect(x: 0.08, y: 0.94 - CGFloat(index) * 0.075,
                                           width: 0.35, height: 0.04))
        }
        let model = inlineModel(messageBlocks: blocks)
        defer { model.stop() }

        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        for _ in 0..<20 where model.panel.frame.height < 450 {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(model.context.result?.messages.count, 12)
        XCTAssertGreaterThanOrEqual(model.panel.frame.height, 450)
        XCTAssertLessThanOrEqual(model.panel.frame.height, model.panel.screen!.visibleFrame.height)
    }

    @MainActor func testOneLongMessageScrollsWithinWechatWindowHeight() async throws {
        let block = RecognizedBlock(text: String(repeating: "这是需要完整显示的一段较长聊天正文。", count: 28),
                                    confidence: 0.95,
                                    bounds: CGRect(x: 0.08, y: 0.3, width: 0.7, height: 0.2))
        let model = inlineModel(messageBlocks: [block])
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        for _ in 0..<30 where model.panel.frame.height < model.snapshot!.axFrame.height {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(model.context.result?.messages.count, 1)
        XCTAssertEqual(model.panel.frame.height, model.snapshot!.axFrame.height)
    }

    @MainActor func testCollapsePersistsUntilNextSuccessfulRecognition() async throws {
        let model = inlineModel()
        defer { model.stop() }
        let target = try XCTUnwrap(model.captureTarget)
        await model.context.start(target)?.value

        model.collapseResult()
        model.layout()
        model.showAssistant()
        XCTAssertFalse(model.expanded)
        XCTAssertEqual(model.panel.frame.height, model.compact ? 112 : 220)
        XCTAssertNotNil(model.context.result)
        await model.context.start(target)?.value
        XCTAssertTrue(model.expanded)
    }

    @MainActor func testClearCollapsesPanel() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value

        model.context.clear()

        XCTAssertFalse(model.expanded)
        XCTAssertEqual(model.panel.frame.height, model.compact ? 112 : 220)
        XCTAssertNil(model.context.result)
    }

    @MainActor func testNoSnapshotPreviewCollapseResizesExistingPanel() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.snapshot = nil
        model.showInlineResult()
        XCTAssertGreaterThan(model.panel.frame.height, 220)
        let topLeft = CGPoint(x: model.panel.frame.minX, y: model.panel.frame.maxY)
        let activeBefore = NSApp.isActive

        model.collapseResult()

        XCTAssertFalse(model.expanded)
        XCTAssertEqual(model.panel.frame.height, 220)
        XCTAssertEqual(CGPoint(x: model.panel.frame.minX, y: model.panel.frame.maxY), topLeft)
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertEqual(NSApp.isActive, activeBefore)
    }

    @MainActor func testNoSnapshotPreviewClearResizesExistingPanel() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.snapshot = nil
        model.showInlineResult()
        XCTAssertGreaterThan(model.panel.frame.height, 220)

        model.context.clear()

        XCTAssertNil(model.context.result)
        XCTAssertFalse(model.expanded)
        XCTAssertEqual(model.panel.frame.height, 220)
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertFalse(model.panel.canBecomeKey)
    }

    @MainActor func testUserWidthIsRememberedAndClampedForCurrentModel() {
        let model = inlineModel()
        defer { model.stop() }
        XCTAssertEqual(model.panelWidth, 320)
        model.panel.onLiveResizeEnded?(410)
        model.layout()
        XCTAssertEqual(model.panelWidth, 410)
        XCTAssertEqual(model.panel.frame.width, 410)
        XCTAssertFalse(model.detached)
        model.panel.onLiveResizeEnded?(900)
        XCTAssertEqual(model.panelWidth, 520)
        XCTAssertEqual(model.panel.frame.width, 520)
        model.panel.onLiveResizeEnded?(100)
        XCTAssertEqual(model.panelWidth, 300)
        let fresh = CopilotModel(clickMonitor: FakeConversationClickMonitor())
        XCTAssertEqual(fresh.panelWidth, 320)
        fresh.stop()
    }

    @MainActor func testContentReflowDuringLiveResizePreservesDraggedWidthUntilResizeEnds() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.panel.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification,
                                                           object: model.panel))
        let before = model.panel.frame
        let dragging = CGRect(x: before.minX, y: before.minY, width: 410, height: before.height)
        model.panel.setFrame(dragging, display: false)

        model.updateMessageContentHeight(2000)
        model.layout()

        XCTAssertEqual(model.panel.frame, dragging)
        XCTAssertEqual(model.panelWidth, 320)
        XCTAssertFalse(model.detached)
        model.panel.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification,
                                                        object: model.panel))
        XCTAssertEqual(model.panelWidth, 410)
        XCTAssertEqual(model.panel.frame.width, 410)
        XCTAssertEqual(model.panel.frame.height, model.snapshot!.axFrame.height)
        XCTAssertFalse(model.detached)
        XCTAssertFalse(model.panel.canBecomeKey)
    }

    @MainActor func testExpandedLayoutHeightNeverExceedsTargetOrScreen() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.updateMessageContentHeight(2000)

        XCTAssertEqual(model.panel.frame.height, model.snapshot!.axFrame.height)
        XCTAssertLessThanOrEqual(model.panel.frame.height, model.panel.screen!.visibleFrame.height)
        let frame = model.panel.frame
        for height in [CGFloat.nan, .infinity, -1] { model.updateMessageContentHeight(height) }
        XCTAssertEqual(model.panel.frame, frame)
    }

    @MainActor func testDetachedResizePreservesPositionAndDetachedState() async throws {
        let model = inlineModel()
        defer { model.stop() }
        model.detached = true
        let before = model.panel.frame
        model.panel.onLiveResizeEnded?(380)
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.updateMessageContentHeight(500)

        XCTAssertTrue(model.detached)
        XCTAssertEqual(model.panel.frame.minX, before.minX)
        XCTAssertEqual(model.panel.frame.maxY, before.maxY)
        XCTAssertEqual(model.panel.frame.width, 380)
        if !model.compact { XCTAssertGreaterThan(model.panel.frame.height, before.height) }
    }

    @MainActor func testDetachedPanelUsesItsOwnShorterScreenHeight() async throws {
        let targetScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panelScreen = CGRect(x: 1440, y: 0, width: 1440, height: 360)
        let model = inlineModel(screens: { [(targetScreen, targetScreen), (panelScreen, panelScreen)] })
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.detached = true
        model.panel.onLiveResizeEnded?(380)
        model.panel.setFrame(CGRect(x: 1500, y: 40, width: 380, height: 320), display: false)
        let before = model.panel.frame
        let activeBefore = NSApp.isActive

        model.updateMessageContentHeight(2000)

        XCTAssertEqual(model.panel.frame.height, panelScreen.height)
        XCTAssertLessThan(model.panel.frame.height, model.snapshot!.axFrame.height)
        XCTAssertEqual(model.panel.frame.minX, before.minX)
        XCTAssertEqual(model.panel.frame.maxY, before.maxY)
        XCTAssertEqual(model.panel.frame.width, 380)
        XCTAssertTrue(model.detached)
        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertEqual(NSApp.isActive, activeBefore)
    }

    @MainActor func testDraggingExpandedDetachedPanelToShorterScreenRelayoutsOnScreenChange() async throws {
        let tallScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let shortScreen = CGRect(x: 1440, y: 100, width: 1440, height: 260)
        let model = inlineModel(screens: { [(tallScreen, tallScreen), (shortScreen, shortScreen)] })
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.panel.onLiveResizeEnded?(380)
        XCTAssertTrue(model.expanded)
        XCTAssertEqual(model.panel.frame.height, 320)
        model.panel.onDrag?()
        let activeBefore = NSApp.isActive
        let movedFrame = CGRect(x: 1500, y: 40, width: 380, height: 320)
        model.panel.setFrame(movedFrame, display: false)

        model.panel.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification,
                                                       object: model.panel))

        XCTAssertEqual(model.panel.frame.height, shortScreen.height)
        XCTAssertEqual(model.panel.frame.minX, movedFrame.minX)
        XCTAssertEqual(model.panel.frame.maxY, movedFrame.maxY)
        XCTAssertEqual(model.panel.frame.width, 380)
        XCTAssertTrue(model.detached)
        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertEqual(NSApp.isActive, activeBefore)
    }

    @MainActor func testScreenChangeAfterStopDoesNotRestoreDetachedPanel() {
        let model = inlineModel()
        model.panel.onDrag?()
        model.stop()

        model.panel.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification,
                                                       object: model.panel))

        XCTAssertFalse(model.panel.isVisible)
    }

    @MainActor func testDeferredResultLayoutAfterStopDoesNotRestorePanel() async {
        let model = inlineModel()
        model.stop()

        await Task.yield()

        XCTAssertFalse(model.panel.isVisible)
    }

    @MainActor func testMinimizingSuspendsRecognitionAndDoesNotReopenOnLayout() {
        let monitor = FakeConversationClickMonitor()
        let model = CopilotModel(clickMonitor: monitor, observesSystemWindows: false)
        defer { model.stop() }
        model.trusted = true
        model.snapshot = weChatSnapshot()
        model.start()
        model.showAssistant()
        XCTAssertTrue(model.panel.isVisible)

        model.minimizeAssistant()
        model.layout()
        XCTAssertFalse(model.panel.isVisible)
        XCTAssertFalse(model.context.isBusy)
        XCTAssertGreaterThan(monitor.stopCount, 0)

        model.showAssistant()
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertGreaterThan(monitor.startCount, 1)
    }

    @MainActor func testMinimizingCancelsInFlightOCR() async {
        let entered = expectation(description: "OCR entered")
        let messages = expectation(description: "Cancelled OCR must not process messages")
        messages.isInverted = true
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        let image = OCRFixture.image()
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            },
            processMessagePage: { _ in
                messages.fulfill()
                return Self.page([])
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0, observesSystemWindows: false)
        defer { model.stop() }
        model.trusted = true
        model.snapshot = weChatSnapshot()
        model.start()
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        await fulfillment(of: [entered], timeout: 2)

        model.minimizeAssistant()
        continuation?.resume(returning: [RecognizedBlock(text: "项目群", confidence: 1, bounds: .zero)])
        await fulfillment(of: [messages], timeout: 0.2)

        XCTAssertEqual(context.state, .idle)
        XCTAssertNil(context.result)
        XCTAssertFalse(model.panel.isVisible)
    }

    @MainActor func testCloseAssistantStopsRuntimeAndRequestsTermination() {
        var terminationCount = 0
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(),
                                 observesSystemWindows: false,
                                 terminateApplication: { terminationCount += 1 })
        model.start()
        model.showAssistant()

        model.closeAssistant()

        XCTAssertEqual(terminationCount, 1)
        XCTAssertFalse(model.panel.isVisible)
        XCTAssertFalse(model.context.isBusy)
    }

    @MainActor func testExplicitEditingTemporarilyAllowsPanelToBecomeKey() {
        let model = inlineModel()
        defer { model.stop() }
        XCTAssertFalse(model.panel.canBecomeKey)

        model.beginMessageEditing()
        XCTAssertTrue(model.panel.canBecomeKey)
        XCTAssertFalse(model.panel.canBecomeMain)
        model.endMessageEditing()

        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertFalse(model.panel.isKeyWindow)
    }

    func testRecognizedBodyCanBeReviewedAndEdited() {
        let message = ChatMessage(id: UUID(), sender: MessageField(value: "甲", confidence: .inferred, source: .layout),
                                  time: MessageField(value: "现在", confidence: .inferred, source: .captureTime),
                                  content: "原始正文", direction: .incoming, sourceBlockIndexes: [])
        var edit = InlineMessageEditState()
        XCTAssertTrue(InlineMessageEditState.canEdit(message, field: .content))
        edit.begin(message: message, field: .content)
        XCTAssertEqual(edit.draft, "原始正文")
        edit.draft = "修正正文"
        var submitted: String?
        edit.submit { _, field, value in
            XCTAssertEqual(field, .content)
            submitted = value
        }
        XCTAssertEqual(submitted, "修正正文")
    }

    @MainActor func testMessageListDoesNotDisablePanelInputWhenReviewSheetTakesFocus() async throws {
        let model = inlineModel()
        defer { model.stop() }
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.panel.contentView = NSHostingView(rootView: InlineMessageListView(model: model))
        model.panel.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        model.beginMessageEditing()
        XCTAssertTrue(model.panel.allowsTextInput)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: model.panel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertTrue(model.panel.allowsTextInput,
            "A review sheet taking focus must not disable the parent panel's input")
    }

    @MainActor func testVisiblePageMovesLongArchivedTimelineToItsMessage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x42, count: 32)))
        let target = WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
            bundleID: "com.tencent.xinWeChat", title: "项目群",
            frame: CGRect(x: 100, y: 80, width: 600, height: 500))
        var page = 0
        let pageTokens = (0..<16).map { _ in UUID().uuidString }
        let context = ContextManager(
            capture: { _ in
                let bitmap = CGContext(data: nil, width: 900, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.setFillColor(CGColor(gray: CGFloat(page + 1) / 20, alpha: 1))
                bitmap.fill(CGRect(x: 0, y: 0, width: 900, height: 400))
                return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
            },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in [RecognizedBlock(text: "项目群（8）", confidence: 1,
                                                       bounds: CGRect(x: 0, y: 0.9, width: 0.5, height: 0.1))] },
            processMessagePage: { _ in
                page += 1
                return MessagePageResult(
                    textBlocks: [RecognizedBlock(text: "第\(page)屏独立消息 \(pageTokens[page - 1])", confidence: 1,
                                                 bounds: CGRect(x: 0.15, y: 0.3, width: 0.5, height: 0.1))],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.25),
                                  kind: .textMessage, confidence: 0.9, source: .localLayout)],
                    coverage: .partial)
            }, openArchive: { archive }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 observesSystemWindows: false)
        defer { model.stop() }
        model.start()
        model.trusted = true
        model.snapshot = weChatSnapshot(title: "项目群")
        for index in 0..<16 {
            if index > 0 { context.noteViewportDirection(.newer) }
            await context.start(target)?.value
        }
        XCTAssertEqual(context.visibleArchiveMessages.count, 16)
        model.panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(250))

        let scroll = try XCTUnwrap(firstScrollView(in: model.panel.contentView))
        let newerPosition = scroll.documentVisibleRect.minY
        XCTAssertGreaterThan(newerPosition, 100,
            "The current WeChat page should be visible after the archive grows beyond the panel")
        page = 0
        context.noteViewportDirection(.older)
        await context.start(target)?.value
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertLessThan(scroll.documentVisibleRect.minY, newerPosition,
            "Returning to an older WeChat page must move the assistant timeline upward")
    }

    @MainActor func testRecentHistoryWaitsForConversationToFinishLoading() async throws {
        _ = NSApplication.shared
        var headerCalls = 0
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                headerCalls += 1
                return [RecognizedBlock(text: headerCalls == 1 ? "星期三" : "项目群（8）",
                                        confidence: 1, bounds: .zero)]
            },
            processMessagePage: { _ in
                Self.page([RecognizedBlock(text: "正文", confidence: 1, bounds: .zero)])
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 observesSystemWindows: false)
        defer { model.stop() }
        model.start()
        model.trusted = true
        model.snapshot = weChatSnapshot()

        model.syncRecentHistory()
        try await Task.sleep(for: .seconds(2))

        XCTAssertGreaterThanOrEqual(headerCalls, 2)
        XCTAssertEqual(context.result?.session?.displayName, "项目群")
    }

    private func firstScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.firstScrollView(in: $0) }.first
    }

    @MainActor func testOwnAppActivationKeepsVisibleWeChatReviewPanelAndTarget() {
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(),
                                 frontmostApplication: { .current }, observesSystemWindows: true)
        defer { model.stop() }
        let fixture = weChatSnapshot()
        model.snapshot = fixture
        model.panel.orderFrontRegardless()

        model.reconnect()

        XCTAssertEqual(model.snapshot?.identity, fixture.identity)
        XCTAssertTrue(model.panel.isVisible)
    }

    @MainActor func testReviewKeepsVisibleTargetWhenAnotherAppTakesFocus() {
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(),
                                 frontmostApplication: { nil }, observesSystemWindows: true)
        defer { model.stop() }
        let fixture = weChatSnapshot()
        model.snapshot = fixture
        model.panel.orderFrontRegardless()
        model.beginMessageReview()

        model.reconnect()

        XCTAssertEqual(model.snapshot?.identity, fixture.identity)
        XCTAssertTrue(model.panel.isVisible)

        model.endMessageReview()
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.panel.isVisible)
    }

    @MainActor func testReviewIgnoresTransientMissingWindowUpdateUntilDismissed() {
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(), observesSystemWindows: false)
        defer { model.stop() }
        let fixture = weChatSnapshot()
        model.trusted = true
        model.snapshot = fixture
        model.panel.orderFrontRegardless()
        model.beginMessageReview()
        let unavailable = WindowUpdate(generation: 0, snapshot: nil, status: "Window unavailable",
                                       receivedAt: 0, isGeometryEvent: false)

        model.receive(unavailable)

        XCTAssertEqual(model.snapshot?.identity, fixture.identity)
        XCTAssertTrue(model.panel.isVisible)

        model.endMessageReview()
        model.receive(unavailable)
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.panel.isVisible)
    }

    @MainActor func testOwnAppFocusDoesNotDiscardTargetBeforeReviewButtonRuns() {
        let model = CopilotModel(clickMonitor: FakeConversationClickMonitor(),
                                 frontmostApplication: { .current }, observesSystemWindows: false)
        defer { model.stop() }
        let fixture = weChatSnapshot()
        model.trusted = true
        model.snapshot = fixture
        model.panel.orderFrontRegardless()

        model.receive(WindowUpdate(generation: 0, snapshot: nil, status: "Window unavailable",
                                   receivedAt: 0, isGeometryEvent: false))

        XCTAssertEqual(model.snapshot?.identity, fixture.identity)
        XCTAssertTrue(model.panel.isVisible)
    }

    func testMessageReviewSheetMakesNonActivatingPanelInteractiveAndRestoresItOnDismiss() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("AISecretary/App/SecretaryView.swift"))
        XCTAssertTrue(source.contains("model.beginMessageReview()\n                    reviewSnapshot = ReviewSnapshot"))
        XCTAssertTrue(source.contains(".sheet(item: $reviewSnapshot, onDismiss: {"))
        XCTAssertTrue(source.contains("            model.endMessageReview()\n        })"))
    }

    @MainActor func testMessageReviewSheetReservesVisibleHeightForScreenshotSelection() throws {
        _ = NSApplication.shared
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 800,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let hosting = NSHostingView(rootView: MessageRegionReviewView(image: bitmap,
            onCancel: {}, onConfirm: { _, _ in }))
        XCTAssertGreaterThan(hosting.fittingSize.height, 450,
            "The screenshot must have enough height to drag a message selection")
    }

    @MainActor func testMessageReviewSheetFitsScreenshotWhenAttachedToCompactPanel() throws {
        _ = NSApplication.shared
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 800,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let panel = FloatingPanel()
        panel.allowsTextInput = true
        panel.contentView = NSHostingView(rootView: ReviewSheetHarness(image: bitmap))
        panel.orderFrontRegardless()
        panel.makeKey()
        defer { panel.close() }
        for _ in 0..<30 where panel.attachedSheet == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let sheet = try XCTUnwrap(panel.attachedSheet)
        XCTAssertGreaterThan(sheet.frame.height, 450,
            "A sheet attached to the compact panel must still show the image")
    }

    @MainActor func testShowInlineResultExpandsExistingPanelOnlyWhenResultExists() async throws {
        let model = inlineModel()
        defer { model.stop() }
        model.showInlineResult()
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertFalse(model.expanded)
        await model.context.start(try XCTUnwrap(model.captureTarget))?.value
        model.collapseResult()
        model.panel.orderOut(nil)

        model.showInlineResult()

        XCTAssertTrue(model.panel.isVisible)
        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.panel.canBecomeKey)
        XCTAssertFalse(NSApp.windows.contains { $0.title == "识别结果 · AI秘书" })
    }

    @MainActor func testPreviousInlineResultRemainsVisibleWhileProcessing() async throws {
        let entered = expectation(description: "Second capture waits")
        var continuation: CheckedContinuation<CapturedWindow, Never>?
        var captures = 0
        let model = inlineModel(capture: { _ in
            captures += 1
            if captures == 2 {
                return await withCheckedContinuation { continuation = $0; entered.fulfill() }
            }
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        defer { model.stop() }
        let target = try XCTUnwrap(model.captureTarget)
        await model.context.start(target)?.value
        let previous = model.context.result
        let task = model.context.start(target)
        await fulfillment(of: [entered], timeout: 2)

        XCTAssertTrue(model.expanded)
        XCTAssertTrue(model.context.isProcessing)
        XCTAssertEqual(model.context.result, previous)
        continuation?.resume(returning: CapturedWindow(image: OCRFixture.image(), timestamp: Date()))
        await task?.value
        XCTAssertNotEqual(model.context.result?.messages.map(\.id), previous?.messages.map(\.id))
    }

    @MainActor private func inlineModel(
        capture: @escaping (WindowCaptureTarget) async throws -> CapturedWindow = { _ in
            CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        },
        messageBlocks: [RecognizedBlock]? = nil,
        screens: @escaping () -> [(frame: CGRect, visibleFrame: CGRect)] = {
            NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
        }
    ) -> CopilotModel {
        _ = NSApplication.shared
        let context = ContextManager(capture: capture, detectLayout: { _ in .manualSuggestion },
                                     recognizeHeader: { _ in
            [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)]
        }, processMessagePage: { _ in
            Self.page(messageBlocks ?? [RecognizedBlock(text: "正文", confidence: 1, bounds: .zero)])
        }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 screens: screens, observesSystemWindows: false)
        model.start()
        model.trusted = true
        model.snapshot = weChatSnapshot()
        model.layout()
        return model
    }

    func testSecretaryViewSourceKeepsDistinctAutomaticAndManualControls() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("AISecretary/App/SecretaryView.swift"))
        XCTAssertTrue(source.contains("手动识别"))
        XCTAssertTrue(source.contains("自动开启"))
        XCTAssertTrue(source.contains("自动关闭"))
        XCTAssertTrue(source.contains("InlineMessageListView"))
        XCTAssertTrue(source.contains("打开屏幕录制设置"))
        XCTAssertFalse(source.contains("showContextResult"))
        XCTAssertFalse(source.contains("doc.text.magnifyingglass"))
        XCTAssertFalse(source.contains("resultActionLabel"))
        XCTAssertFalse(source.contains("并开启跟随"))
        for path in ["AISecretary/App/SecretaryView.swift", "AISecretary/App/AppDelegate.swift",
                     "AISecretary/App/CopilotModel.swift"] {
            let controls = try String(contentsOf: root.appendingPathComponent(path))
            XCTAssertFalse(controls.contains("暂停跟随"), path)
            XCTAssertFalse(controls.contains("继续跟随"), path)
            XCTAssertFalse(controls.contains("toggleEnabled"), path)
            XCTAssertFalse(controls.contains("var enabled"), path)
            XCTAssertFalse(controls.contains("NSApp.activate"), path)
            XCTAssertFalse(controls.contains("ContextResultController"), path)
            XCTAssertFalse(controls.contains("NSWindow("), path)
        }
        let menu = try String(contentsOf: root.appendingPathComponent("AISecretary/App/AppDelegate.swift"))
        XCTAssertTrue(menu.contains("显示识别结果"))
        XCTAssertTrue(menu.contains("model?.showInlineResult()"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(
            "AISecretary/App/ContextResultView.swift").path))
    }

    @MainActor func testConversationListClickAutomaticallyStartsRecognition() async {
        _ = NSApplication.shared
        let captured = expectation(description: "Capture starts")
        let recognized = expectation(description: "Recognition finishes")
        let image = OCRFixture.image()
        let context = ContextManager(
            capture: { _ in
                captured.fulfill()
                return CapturedWindow(image: image, timestamp: Date())
            },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)]
            },
            processMessagePage: { _ in
                recognized.fulfill()
                return Self.page([RecognizedBlock(text: "正文", confidence: 1, bounds: .zero)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )
        let monitor = FakeConversationClickMonitor()
        let model = CopilotModel(context: context, screenCaptureAllowed: { true }, clickMonitor: monitor,
                                 frontmostPID: { 42 }, automaticDelayNanoseconds: 0)
        model.trusted = true
        let snapshot = weChatSnapshot()
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        await fulfillment(of: [captured, recognized], timeout: 2)
        XCTAssertEqual(context.state, .ready)
        XCTAssertEqual(context.result?.content, "正文")
        model.stop()
    }

    @MainActor func testAutomaticRecognitionRetriesUnknownPageOnce() async {
        _ = NSApplication.shared
        let recognized = expectation(description: "Second capture recognizes the settled conversation")
        let image = OCRFixture.image()
        var attempts = 0
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)]
            },
            processMessagePage: { _ in
                attempts += 1
                if attempts == 1 {
                    return MessagePageResult(textBlocks: [], items: [
                        VisibleMessageClassification(bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                     kind: .unknown, confidence: nil, source: .unavailable)
                    ], coverage: .partial)
                }
                recognized.fulfill()
                return Self.page([RecognizedBlock(text: "你回来了吗", confidence: 1, bounds: .zero)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        defer { model.stop() }
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        await fulfillment(of: [recognized], timeout: 2)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(context.result?.content, "你回来了吗")
    }

    @MainActor func testTurningOffAutomaticRecognitionKeepsPanelAndManualTarget() {
        _ = NSApplication.shared
        let monitor = FakeConversationClickMonitor()
        let model = CopilotModel(screenCaptureAllowed: { true }, clickMonitor: monitor,
                                 frontmostPID: { 42 })
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.showAssistant()

        model.toggleAutomaticRecognition()

        XCTAssertFalse(model.automaticRecognitionEnabled)
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertNotNil(model.captureTarget)
        XCTAssertEqual(monitor.stopCount, 1)
        let previousFrame = model.panel.frame
        let moved = WindowSnapshot(appName: "微信", bundleID: "com.tencent.xinWeChat", title: "项目群",
                                   axFrame: CGRect(x: 180, y: 80, width: 600, height: 500), pid: 42,
                                   identity: model.snapshot!.identity)
        model.receive(WindowUpdate(generation: 0, snapshot: moved, status: "Moved",
                                   receivedAt: 0, isGeometryEvent: true))
        XCTAssertTrue(model.panel.isVisible)
        XCTAssertNotEqual(model.panel.frame, previousFrame)
        XCTAssertEqual(model.captureTarget?.frame, moved.axFrame)
        model.stop()
    }

    @MainActor func testAuxiliaryWeChatWindowClickDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Auxiliary window must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(isMainWindow: false),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testWindowLosingMainStatusDuringAutomaticDelayDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Window must still be the main window")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        let identity = UUID()
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        model.receive(WindowUpdate(generation: 0,
                                   snapshot: weChatSnapshot(identity: identity, isMainWindow: false),
                                   status: "Auxiliary", receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testWindowLosingMainStatusInvalidatesInFlightAutomaticRecognition() async {
        _ = NSApplication.shared
        let entered = expectation(description: "Automatic OCR entered")
        let messages = expectation(description: "Stale OCR must not reach message recognition")
        messages.isInverted = true
        let image = OCRFixture.image()
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            },
            processMessagePage: { _ in
                messages.fulfill()
                return Self.page([RecognizedBlock(text: "旧结果", confidence: 1, bounds: .zero)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        let identity = UUID()
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        await fulfillment(of: [entered], timeout: 2)

        model.receive(WindowUpdate(generation: 0,
                                   snapshot: weChatSnapshot(identity: identity, isMainWindow: false),
                                   status: "Auxiliary", receivedAt: 0, isGeometryEvent: false))

        XCTAssertEqual(context.state, .idle)
        continuation?.resume(returning: [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)])
        await fulfillment(of: [messages], timeout: 0.2)
        XCTAssertNil(context.result)
        model.stop()
    }

    @MainActor func testInvalidOrUnavailableClicksDoNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Capture must not start")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 400, y: 200))
        model.receive(WindowUpdate(generation: 0, snapshot: nil, status: "Minimized",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.toggleAutomaticRecognition()
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testRapidConversationClicksCaptureOnlyOnce() async {
        _ = NSApplication.shared
        let captured = expectation(description: "One capture")
        let image = OCRFixture.image()
        var captureCount = 0
        let context = ContextManager(capture: { _ in
            captureCount += 1
            captured.fulfill()
            return CapturedWindow(image: image, timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        await fulfillment(of: [captured], timeout: 2)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(captureCount, 1)
        model.stop()
    }

    @MainActor func testScrollingChatMessageAreaDebouncesToOneCapture() async {
        _ = NSApplication.shared
        let captured = expectation(description: "Scrolled visible page captured")
        var captureCount = 0
        let context = ContextManager(capture: { _ in
            captureCount += 1
            captured.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let monitor = FakeConversationClickMonitor()
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: monitor, frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000, observesSystemWindows: false)
        defer { model.stop() }
        model.trusted = true
        model.snapshot = weChatSnapshot()
        model.start()

        monitor.scroll(CGPoint(x: 500, y: 300))
        monitor.scroll(CGPoint(x: 500, y: 310))

        await fulfillment(of: [captured], timeout: 2)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(captureCount, 1)
    }

    @MainActor func testReviewSheetBlocksAutomaticClickAndScrollCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Review keeps its screenshot")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let monitor = FakeConversationClickMonitor()
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: monitor, frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0, observesSystemWindows: false)
        defer { model.stop() }
        model.trusted = true
        model.snapshot = weChatSnapshot()
        model.start()
        model.beginMessageReview()

        monitor.click(CGPoint(x: 150, y: 200))
        monitor.scroll(CGPoint(x: 500, y: 300))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.endMessageReview()
    }

    @MainActor func testManualRecognitionCancelsAutomaticWaitAndStartsImmediately() async {
        _ = NSApplication.shared
        let captured = expectation(description: "Manual capture starts")
        let image = OCRFixture.image()
        var captureCount = 0
        let context = ContextManager(capture: { _ in
            captureCount += 1
            captured.fulfill()
            return CapturedWindow(image: image, timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        model.recognizeCurrentWindow()

        await fulfillment(of: [captured], timeout: 2)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(captureCount, 1)
        model.stop()
    }

    @MainActor func testManualRecognitionActivatesWeChatBeforeCapturing() async {
        _ = NSApplication.shared
        let captured = expectation(description: "Capture starts after WeChat becomes frontmost")
        var frontmost: pid_t = 99
        let context = ContextManager(capture: { _ in
            XCTAssertEqual(frontmost, 42)
            captured.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
            clickMonitor: FakeConversationClickMonitor(), frontmostPID: { frontmost },
            activateTarget: { pid in
                XCTAssertEqual(pid, 42)
                frontmost = 42
                return true
            }, observesSystemWindows: false)
        model.trusted = true
        model.snapshot = weChatSnapshot()

        model.recognizeCurrentWindow()

        await fulfillment(of: [captured], timeout: 2)
        model.stop()
    }

    @MainActor func testUnavailableManualTargetDoesNotEraseCurrentPageAnalysis() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x78, count: 32)))
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in ChatLayout(headerRegion: CGRect(x: 0, y: 0.8, width: 1, height: 0.2),
                messageRegion: CGRect(x: 0, y: 0.2, width: 1, height: 0.6),
                composerRegion: CGRect(x: 0, y: 0, width: 1, height: 0.2), confidence: 1) },
            recognizeHeader: { _ in [RecognizedBlock(text: "项目群（8）", confidence: 1,
                bounds: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.2))] },
            processMessagePage: { _ in MessagePageResult(
                textBlocks: [RecognizedBlock(text: "现在可见的消息", confidence: 1,
                    bounds: CGRect(x: 0.4, y: 0.4, width: 0.3, height: 0.1))],
                items: [.init(bounds: CGRect(x: 0.35, y: 0.3, width: 0.5, height: 0.2),
                              kind: .textMessage, confidence: 0.9, source: .localLayout)],
                coverage: .partial) },
            openArchive: { archive },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
            clickMonitor: FakeConversationClickMonitor(), observesSystemWindows: false)
        await context.start(WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
            bundleID: "com.tencent.xinWeChat", title: "Fixture",
            frame: CGRect(x: 100, y: 80, width: 600, height: 500)))?.value
        let reportID = try XCTUnwrap(context.currentPageReport?.syncID)

        model.recognizeCurrentWindow()

        XCTAssertEqual(context.currentPageReport?.syncID, reportID)
        model.stop()
    }

    @MainActor func testNewVisiblePageAutomaticallyStartsEnabledAnalysis() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x79, count: 32)))
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in ChatLayout(headerRegion: CGRect(x: 0, y: 0.8, width: 1, height: 0.2),
                messageRegion: CGRect(x: 0, y: 0.2, width: 1, height: 0.6),
                composerRegion: CGRect(x: 0, y: 0, width: 1, height: 0.2), confidence: 1) },
            recognizeHeader: { _ in [RecognizedBlock(text: "项目群（8）", confidence: 1,
                bounds: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.2))] },
            processMessagePage: { _ in MessagePageResult(
                textBlocks: [RecognizedBlock(text: "请看这条可见消息", confidence: 1,
                    bounds: CGRect(x: 0.4, y: 0.4, width: 0.3, height: 0.1))],
                items: [.init(bounds: CGRect(x: 0.35, y: 0.3, width: 0.5, height: 0.2),
                              kind: .textMessage, confidence: 0.9, source: .localLayout)],
                coverage: .partial) },
            openArchive: { archive }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let defaults = UserDefaults(suiteName: "VisiblePageAnalysis.\(UUID())")!
        let settings = AISettings(jevEnabled: true, defaults: defaults)
        var archiveOpenAttempts = 0
        let model = CopilotModel(context: context, aiSettings: settings,
            archiveAccess: ArchiveRepositoryAccess(create: {
                archiveOpenAttempts += 1
                throw NSError(domain: "ExpectedArchiveOpenFailure", code: 1)
            }), clickMonitor: FakeConversationClickMonitor(), observesSystemWindows: false)
        model.start()
        model.setPageAnalysis(true, provider: .jev)
        XCTAssertEqual(model.aiNotice, "当前屏暂无可分析的文字。")

        await context.start(WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
            bundleID: "com.tencent.xinWeChat", title: "Fixture",
            frame: CGRect(x: 100, y: 80, width: 600, height: 500)))?.value
        XCTAssertNotNil(context.currentPageReport)
        for _ in 0..<100 where model.aiNotice != "无法读取加密归档，未请求 AI。" {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(model.aiNotice, "无法读取加密归档，未请求 AI。",
            "A newly published page must trigger analysis after its report becomes readable")
        let sessionID = try XCTUnwrap(context.result?.session?.localSessionID)
        let extra = syncPage(["已归档的另一条历史说明"], session: sessionID).messages
        _ = try archive.insertPage(extra, sessionID: sessionID, syncID: UUID())
        await context.start(WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
            bundleID: "com.tencent.xinWeChat", title: "Fixture",
            frame: CGRect(x: 100, y: 80, width: 600, height: 500)))?.value
        try? await Task.sleep(nanoseconds: 30_000_000)
        let attemptsBeforeEdit = archiveOpenAttempts
        let reportBeforeEdit = context.currentPageReport?.syncID
        context.updateArchivedMessage(id: extra[0].id, field: .content, value: "历史说明已人工纠正")
        for _ in 0..<30 where archiveOpenAttempts == attemptsBeforeEdit {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(context.currentPageReport?.syncID, reportBeforeEdit)
        XCTAssertGreaterThan(archiveOpenAttempts, attemptsBeforeEdit,
            "Editing archive-only context must refresh analysis even when the visible page is unchanged")
        model.stop()
    }

    @MainActor func testTurningOffAutomaticRecognitionPreservesSuspendedManualOCR() async {
        _ = NSApplication.shared
        let entered = expectation(description: "Manual OCR entered")
        let finished = expectation(description: "Manual OCR finishes")
        let image = OCRFixture.image()
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            },
            processMessagePage: { _ in
                finished.fulfill()
                return Self.page([RecognizedBlock(text: "手动结果", confidence: 1, bounds: .zero)])
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 })
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.recognizeCurrentWindow()
        await fulfillment(of: [entered], timeout: 2)

        model.toggleAutomaticRecognition()

        XCTAssertEqual(context.state, .recognizingHeader)
        continuation?.resume(returning: [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)])
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(context.state, .ready)
        XCTAssertEqual(context.result?.content, "手动结果")
        model.stop()
    }

    @MainActor func testTurningOffAutomaticRecognitionCancelsSuspendedAutomaticOCR() async {
        _ = NSApplication.shared
        let entered = expectation(description: "Automatic OCR entered")
        let messages = expectation(description: "Cancelled OCR must not continue")
        messages.isInverted = true
        let image = OCRFixture.image()
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        let context = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            },
            processMessagePage: { _ in
                messages.fulfill()
                return Self.page([RecognizedBlock(text: "旧结果", confidence: 1, bounds: .zero)])
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        await fulfillment(of: [entered], timeout: 2)

        model.toggleAutomaticRecognition()

        XCTAssertEqual(context.state, .idle)
        continuation?.resume(returning: [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)])
        await fulfillment(of: [messages], timeout: 0.2)
        XCTAssertEqual(context.state, .idle)
        XCTAssertNil(context.result)
        model.stop()
    }

    @MainActor func testTurningOffAutomaticRecognitionCancelsAutomaticWait() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Cancelled wait must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        model.toggleAutomaticRecognition()
        model.toggleAutomaticRecognition()

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testQueuedMonitorClickAfterStopDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Stopped model must not capture")
        didCapture.isInverted = true
        let monitor = FakeConversationClickMonitor()
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true }, clickMonitor: monitor,
                                 frontmostPID: { 42 }, automaticDelayNanoseconds: 0,
                                 observesSystemWindows: false)
        model.start()
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        monitor.click(CGPoint(x: 150, y: 200))
        model.stop()

        await fulfillment(of: [didCapture], timeout: 0.2)
    }

    @MainActor func testDelayedAutomaticRecognitionAfterStopDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Stopped model must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        model.stop()

        await fulfillment(of: [didCapture], timeout: 0.2)
    }

    @MainActor func testStoppedModelRejectsManualRecognition() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Stopped model must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 })
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.stop()

        model.recognizeCurrentWindow()

        await fulfillment(of: [didCapture], timeout: 0.2)
    }

    @MainActor func testMinimizedWindowDuringAutomaticDelayDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Minimized window must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        model.receive(WindowUpdate(generation: 0, snapshot: nil, status: "Minimized",
                                   receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testRestoringSameWindowAfterNilDoesNotReviveAutomaticWait() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Hidden window cancels the old click")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        let snapshot = weChatSnapshot()
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        model.receive(WindowUpdate(generation: 0, snapshot: nil, status: "Minimized",
                                   receivedAt: 0, isGeometryEvent: false))
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Restored",
                                   receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testSameWindowTitleChangeDuringDebounceCapturesLatestTargetOnce() async {
        _ = NSApplication.shared
        let captured = expectation(description: "The selected conversation captures")
        let capturedAgain = expectation(description: "One click must capture only once")
        capturedAgain.isInverted = true
        var targets: [WindowCaptureTarget] = []
        let context = ContextManager(capture: { target in
            targets.append(target)
            if targets.count == 1 { captured.fulfill() }
            else { capturedAgain.fulfill() }
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        let identity = UUID()
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        let latest = weChatSnapshot(identity: identity, title: "新项目群")

        model.receive(WindowUpdate(generation: 0, snapshot: latest, status: "Title changed",
                                   receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [captured], timeout: 2)
        await fulfillment(of: [capturedAgain], timeout: 0.2)
        XCTAssertEqual(targets, [WindowCaptureTarget(pid: latest.pid, identity: latest.identity,
                                                    appName: latest.appName, bundleID: latest.bundleID,
                                                    title: latest.title, frame: latest.axFrame)])
        model.stop()
    }

    @MainActor func testSameWindowTitleChangeWithoutClickDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "A title change alone must not capture")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        let identity = UUID()
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))

        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity, title: "新项目群"),
                                   status: "Title changed", receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testSameWindowTitleChangeInvalidatesSuspendedOCR() async {
        _ = NSApplication.shared
        let entered = expectation(description: "Previous title OCR entered")
        let messages = expectation(description: "Stale OCR must not reach message recognition")
        messages.isInverted = true
        let image = OCRFixture.image()
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        var captureCount = 0
        let context = ContextManager(
            capture: { _ in
                captureCount += 1
                return CapturedWindow(image: image, timestamp: Date())
            }, detectLayout: { _ in .manualSuggestion },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            },
            processMessagePage: { _ in
                messages.fulfill()
                return Self.page([RecognizedBlock(text: "旧结果", confidence: 1, bounds: .zero)])
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 0)
        model.trusted = true
        let identity = UUID()
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity),
                                   status: "Connected", receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        await fulfillment(of: [entered], timeout: 2)

        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(identity: identity, title: "新项目群"),
                                   status: "Title changed", receivedAt: 0, isGeometryEvent: false))

        XCTAssertEqual(context.state, .idle)
        continuation?.resume(returning: [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)])
        await fulfillment(of: [messages], timeout: 0.2)
        XCTAssertEqual(captureCount, 1)
        XCTAssertEqual(context.state, .idle)
        XCTAssertNil(context.result)
        model.stop()
    }

    @MainActor func testReturningToPreviousWindowDoesNotReviveAutomaticWait() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Target change cancels the old click")
        didCapture.isInverted = true
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            throw ContextFailure.capture
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { 42 },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        let snapshot = weChatSnapshot()
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        model.handleConversationClick(at: CGPoint(x: 150, y: 200))

        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Other window",
                                   receivedAt: 0, isGeometryEvent: false))
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Original window",
                                   receivedAt: 0, isGeometryEvent: false))

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testFrontmostPIDChangeDuringAutomaticDelayDoesNotCapture() async {
        _ = NSApplication.shared
        let didCapture = expectation(description: "Background window must not capture")
        didCapture.isInverted = true
        var frontmostPID: pid_t? = 42
        let context = ContextManager(capture: { _ in
            didCapture.fulfill()
            return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
        })
        let model = CopilotModel(context: context, screenCaptureAllowed: { true },
                                 clickMonitor: FakeConversationClickMonitor(), frontmostPID: { frontmostPID },
                                 automaticDelayNanoseconds: 50_000_000)
        model.trusted = true
        model.receive(WindowUpdate(generation: 0, snapshot: weChatSnapshot(), status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))

        model.handleConversationClick(at: CGPoint(x: 150, y: 200))
        frontmostPID = 7

        await fulfillment(of: [didCapture], timeout: 0.2)
        model.stop()
    }

    @MainActor func testRevokedScreenPermissionClearsPreviousResultAndShowsRestartGuidance() async throws {
        _ = NSApplication.shared
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("sessions.json"))
        _ = try registry.create(displayName: "Fixture", type: .group, externalID: nil)
        let context = ContextManager(capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in .manualSuggestion }, recognizeHeader: { _ in
                [RecognizedBlock(text: "Fixture (2)", confidence: 1, bounds: .zero)]
            }, processMessagePage: { _ in
                Self.page([RecognizedBlock(text: "Old result", confidence: 1, bounds: .zero)])
            }, registry: registry)
        let model = CopilotModel(context: context, screenCaptureAllowed: { false })
        model.trusted = true
        let snapshot = WindowSnapshot(appName: "微信", bundleID: "com.tencent.xinWeChat", title: "Fixture",
                                      axFrame: CGRect(x: 100, y: 100, width: 600, height: 400), pid: 42)
        model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                   receivedAt: 0, isGeometryEvent: false))
        await context.start(model.captureTarget!)?.value
        XCTAssertNotNil(context.result)
        model.recognizeCurrentWindow()
        XCTAssertNil(context.result)
        XCTAssertEqual(context.state, .failed(.permission))
        XCTAssertTrue(context.state.message.contains("重启"))
        model.stop()
    }

    @MainActor func testCaptureTargetChangesCancelWorkButGeometryDoesNot() async {
        _ = NSApplication.shared
        let image = OCRFixture.image()
        let entered = expectation(description: "Capture entered")
        var continuation: CheckedContinuation<CapturedWindow, Never>?
        let context = ContextManager(capture: { _ in
            await withCheckedContinuation { continuation = $0; entered.fulfill() }
        }, recognizeHeader: { _ in XCTFail("Changed target must discard capture"); return [] })
        let model = CopilotModel(context: context)
        model.trusted = true
        let id = UUID()
        func snapshot(_ identity: UUID, x: CGFloat) -> WindowSnapshot {
            WindowSnapshot(appName: "微信", bundleID: "com.tencent.xinWeChat", title: "Fixture",
                           axFrame: CGRect(x: x, y: 100, width: 600, height: 400), pid: 42, identity: identity)
        }
        func deliver(_ snapshot: WindowSnapshot) {
            model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                       receivedAt: 0, isGeometryEvent: false))
        }
        deliver(snapshot(id, x: 100))
        guard let target = model.captureTarget, let task = context.start(target) else { XCTFail("Missing target"); return }
        await fulfillment(of: [entered], timeout: 2)
        deliver(snapshot(id, x: 200))
        XCTAssertTrue(context.isBusy, "Moving the same window must not cancel recognition")
        deliver(snapshot(UUID(), x: 200))
        XCTAssertFalse(context.isBusy)
        continuation?.resume(returning: CapturedWindow(image: image, timestamp: Date()))
        await task.value
        XCTAssertNil(context.result)
        model.stop()
    }

    func testPartialSubscriptionFailureRollsBackAndCanRetry() throws {
        let element = UIElement(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier))
        var subscription = WindowSubscription()
        var active = Set<String>()
        XCTAssertThrowsError(try subscription.replace(with: element, add: { event, _ in
            if event == .resized { throw AXError.cannotComplete }
            active.insert(event.rawValue)
        }, remove: { event, _ in active.remove(event.rawValue) }))
        XCTAssertNil(subscription.element)
        XCTAssertTrue(active.isEmpty)

        try subscription.replace(with: element, add: { event, _ in active.insert(event.rawValue) },
                                 remove: { event, _ in active.remove(event.rawValue) })
        XCTAssertEqual(active, Set(WindowSubscription.events.map(\.rawValue)))
        XCTAssertEqual(subscription.element, element)
    }

    func testShowingAttachedAssistantDoesNotKeepItVisibleAfterWindowCloses() async {
        await MainActor.run {
            _ = NSApplication.shared
            let model = CopilotModel()
            model.trusted = true
            let snapshot = WindowSnapshot(appName: "Fixture", bundleID: "test.fixture", title: "Fixture",
                                          axFrame: CGRect(x: 100, y: 100, width: 600, height: 400))
            model.receive(WindowUpdate(generation: 0, snapshot: snapshot, status: "Connected",
                                       receivedAt: 0, isGeometryEvent: false))
            model.showAssistant()
            XCTAssertTrue(model.panel.isVisible)
            model.receive(WindowUpdate(generation: 0, snapshot: nil, status: "Closed",
                                       receivedAt: 0, isGeometryEvent: false))
            XCTAssertFalse(model.panel.isVisible)
            model.panel.orderOut(nil)
        }
    }

    @MainActor func testReopeningRunningMenuBarAppRestoresHiddenAssistant() async {
        _ = NSApplication.shared
        let model = CopilotModel()
        model.panel.orderOut(nil)
        XCTAssertFalse(model.panel.isVisible)

        model.handleApplicationReopen()
        await Task.yield()

        XCTAssertTrue(model.panel.isVisible)
        model.panel.orderOut(nil)
    }

    private func weChatSnapshot(identity: UUID = UUID(), isMainWindow: Bool = true,
                               title: String = "项目群") -> WindowSnapshot {
        WindowSnapshot(appName: "微信", bundleID: "com.tencent.xinWeChat", title: title,
                       axFrame: CGRect(x: 100, y: 80, width: 600, height: 500), pid: 42,
                       identity: identity, isMainWindow: isMainWindow)
    }

    private func temporaryRegistryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("sessions.json")
    }

    private static func page(_ blocks: [RecognizedBlock]) -> MessagePageResult {
        MessagePageResult(textBlocks: blocks, items: [], coverage: .complete)
    }
}
