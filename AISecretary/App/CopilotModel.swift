import AppKit
import SwiftUI
import Combine
import CopilotCore

@MainActor
final class CopilotModel: ObservableObject {
    private enum RecognitionSource { case automatic, manual }
    private struct PageAnalysisKey: Hashable {
        let syncID: UUID
        let messageIDs: Set<UUID>
        let fingerprints: [String]
        let archiveFingerprints: [String]
        let archiveIDs: [UUID: UUID]
        let jev: Bool
        let gpt: Bool
        let background: ConversationBackground
    }

    let context: ContextManager
    let aiSettings: AISettings
    let mediaSamples: MediaSampleCollector
    @Published private(set) var aiUpdate: AIUpdate?
    @Published private(set) var isAnalyzing = false
    @Published private(set) var aiNotice: String?
    @Published private(set) var pageJevEnabled = false
    @Published private(set) var pageGPTEnabled = false
    @Published private var conversationBackgrounds: [UUID: ConversationBackground] = [:]
    private let archiveAccess: ArchiveRepositoryAccess
    private var aiOrchestrator: AIOrchestrator?
    private var aiTask: Task<Void, Never>?
    private var analyzingSessionID: UUID?
    private var analysisGeneration = 0
    private var pageAnalysisCache: [PageAnalysisKey: AIUpdate] = [:]
    private var pageSubscription: AnyCancellable?
    private var archiveSubscription: AnyCancellable?
    private lazy var aiSettingsWindow = AISettingsWindowController(settings: aiSettings, samples: mediaSamples)
    private let screenCaptureAllowed: () -> Bool
    private let clickMonitor: ConversationClickMonitoring
    private let frontmostPID: () -> pid_t?
    private let frontmostApplication: () -> NSRunningApplication?
    private let activateTarget: (pid_t) -> Bool
    private let automaticDelayNanoseconds: UInt64
    private let screens: () -> [(frame: CGRect, visibleFrame: CGRect)]
    private let observesSystemWindows: Bool
    private var pendingAutomaticRecognition: Task<Void, Never>?
    private var pendingManualRecognition: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var recognitionSource: RecognitionSource?
    private let terminateApplication: @MainActor () -> Void

    init(context: ContextManager? = nil,
         aiSettings: AISettings? = nil,
         archiveAccess: ArchiveRepositoryAccess? = nil,
         screenCaptureAllowed: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         clickMonitor: ConversationClickMonitoring = ConversationClickMonitor(),
         frontmostPID: @escaping () -> pid_t? = {
             NSWorkspace.shared.frontmostApplication?.processIdentifier
         },
         frontmostApplication: @escaping () -> NSRunningApplication? = {
             NSWorkspace.shared.frontmostApplication
         },
         activateTarget: @escaping (pid_t) -> Bool = {
             NSRunningApplication(processIdentifier: $0)?.activate() ?? false
         },
         automaticDelayNanoseconds: UInt64 = 350_000_000,
         screens: @escaping () -> [(frame: CGRect, visibleFrame: CGRect)] = {
             NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
         }, observesSystemWindows: Bool = true,
         archiveEnabled: Bool = false,
         terminateApplication: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        let settings = aiSettings ?? AISettings()
        let archiveAccess = archiveAccess ?? ArchiveRepositoryAccess()
        let samples = MediaSampleCollector(repository: { try archiveAccess.open() })
        self.aiSettings = settings
        self.mediaSamples = samples
        self.archiveAccess = archiveAccess
        if let context {
            self.context = context
        } else {
            self.context = ContextManager(processMessagePage: { image in
                let authorization = await MainActor.run {
                    settings.gptEnabled && settings.gptVisionLabelsEnabled
                }
                guard authorization else {
                    let regions = await Task.detached(priority: .userInitiated) {
                        LocalMessageClassifier.classify(image)
                    }.value
                    return try await MessagePageProcessor(recognize: OCRProvider.recognizeMessageBody,
                                                          recognizeMetadata: OCRProvider.recognize,
                                                          recognizeCardPreview: OCRProvider.recognize)
                        .process(image, regions: regions)
                }
                do {
                    let suggested = try await GPTVisionClassifier(
                        client: CodexAppServerClient(codexHome: settings.codexHomeURL)).classifyPage(image)
                    try Task.checkCancellation()
                    let local = await Task.detached(priority: .userInitiated) {
                        LocalMessageClassifier.classify(image)
                    }.value
                    let regions = LocalMessageClassifier.reconcile(suggested, with: local)
                    _ = await MainActor.run {
                        samples.saveGPTClassifiedRegions(regions, in: image,
                            model: "codex-cli", capturedAt: Date())
                    }
                    return try await MessagePageProcessor(recognize: OCRProvider.recognizeMessageBody,
                                                          recognizeMetadata: OCRProvider.recognize,
                                                          recognizeCardPreview: OCRProvider.recognize)
                        .process(image, regions: regions)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let regions = await Task.detached(priority: .userInitiated) {
                        LocalMessageClassifier.classify(image)
                    }.value
                    return try await MessagePageProcessor(recognize: OCRProvider.recognizeMessageBody,
                                                          recognizeMetadata: OCRProvider.recognize,
                                                          recognizeCardPreview: OCRProvider.recognize)
                        .process(image, regions: regions)
                }
            }, scrollVisibleWindow: { target, fraction in
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                      target.frame.width >= 480, target.frame.height >= 320 else { return false }
                let distance = Int32(max(80, min(600, target.frame.height * abs(fraction))))
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                          wheelCount: 1,
                                          wheel1: fraction >= 0 ? -distance : distance,
                                          wheel2: 0, wheel3: 0) else {
                    return false
                }
                event.location = CGPoint(x: target.frame.minX + target.frame.width * 0.65,
                                         y: target.frame.minY + target.frame.height * 0.55)
                event.post(tap: .cghidEventTap)
                return true
            }, openArchive: archiveEnabled ? { try archiveAccess.open() } : nil)
        }
        self.screenCaptureAllowed = screenCaptureAllowed
        self.clickMonitor = clickMonitor
        self.frontmostPID = frontmostPID
        self.frontmostApplication = frontmostApplication
        self.activateTarget = activateTarget
        self.automaticDelayNanoseconds = automaticDelayNanoseconds
        self.screens = screens
        self.observesSystemWindows = observesSystemWindows
        self.terminateApplication = terminateApplication
        settings.onDisable = { [weak self] provider in
            guard let self else { return }
            aiOrchestrator?.cancel(provider: provider)
            if provider == .jev { pageJevEnabled = false } else { pageGPTEnabled = false }
            pageAnalysisCache.removeAll()
            aiUpdate = nil
        }
    }

    var captureTarget: WindowCaptureTarget? {
        guard trusted, let snapshot, snapshot.pid > 0,
              snapshot.bundleID == "com.tencent.xinWeChat" else { return nil }
        return WindowCaptureTarget(pid: snapshot.pid, identity: snapshot.identity, appName: snapshot.appName,
                                   bundleID: snapshot.bundleID, title: snapshot.title, frame: snapshot.axFrame)
    }
    @Published var trusted = PermissionManager.isTrusted {
        didSet {
            if trusted != oldValue { syncClickMonitor() }
        }
    }
    @Published var automaticRecognitionEnabled = true
    @Published var detached = false
    @Published var compact = false
    @Published private(set) var expanded = false
    private(set) var panelWidth: CGFloat = 320
    private var messageContentHeight: CGFloat = 0
    private let baseChromeHeight: CGFloat = 240
    private var expandedContentHeight: CGFloat {
        max(baseChromeHeight + max(messageContentHeight, estimatedMessageContentHeight),
            panel.contentView?.fittingSize.height ?? 0)
    }
    private var estimatedMessageContentHeight: CGFloat {
        guard let result = context.result else { return 0 }
        let textWidth = max(80, panelWidth - 108)
        let font = NSFont.systemFont(ofSize: 12)
        let textRows = result.messages.reduce(CGFloat(0)) { height, message in
            let textHeight = (message.content as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]).height
            return height + ceil(textHeight) + 32
        }
        let mediaRows = result.classifications.filter { $0.kind != .textMessage }.count
        let rowCount = result.messages.count + mediaRows
        let currentHeight = 16 + textRows + CGFloat(mediaRows * 40) + CGFloat(max(0, rowCount - 1) * 12)
        let archiveHeight = CGFloat(min(context.visibleArchiveMessages.count, 12)) * 58
        return max(currentHeight, archiveHeight)
    }
    private var resultSubscription: AnyCancellable?
    @Published var mode: FollowMode = .weChat
    @Published var snapshot: WindowSnapshot?
    @Published var status = "等待微信窗口"
    private(set) var latencies: [Double] = []
    let panel = FloatingPanel()
    private var gate = SnapshotGate()
    private var permissionTimer: Timer?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private var preview = false
    private var messageReviewActive = false
    private var stopped = false
    private(set) var isMinimized = false
    private var isLayingOut = false
    private lazy var provider = WindowProvider { [weak self] update in self?.receive(update) }

    var latencyDescription: String {
        guard !latencies.isEmpty else { return "跟随延迟：尚无移动/缩放样本" }
        let sorted = latencies.sorted()
        let index = min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)
        return String(format: "事件→布局 p95 %.1f ms · %d 样本", sorted[index], sorted.count)
    }

    func start() {
        panel.contentView = NSHostingView(rootView: SecretaryView(model: self))
        panel.onDrag = { [weak self] in self?.detached = true }
        panel.onLiveResizeEnded = { [weak self] width in
            guard let self else { return }
            panelWidth = PanelSizePolicy.clampedWidth(width)
            layout()
        }
        panel.onScreenChanged = { [weak self] in
            guard let self, !stopped, detached else { return }
            layout()
        }
        resultSubscription = context.$result.sink { [weak self] result in
            guard let self else { return }
            if let result, let update = aiUpdate,
               result.session?.localSessionID != update.sessionID {
                aiTask?.cancel()
                aiOrchestrator?.cancelAll()
                aiUpdate = nil
                pageAnalysisCache.removeAll()
            }
            if let result, let analyzingSessionID,
               result.session?.localSessionID != analyzingSessionID { cancelAnalysis() }
            expanded = result != nil
            if result == nil { messageContentHeight = 0 }
            layout()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.layout()
            }
        }
        pageSubscription = context.$currentPageReport.sink { [weak self] report in
            guard let self, !self.isMinimized else { return }
            cancelAnalysis()
            aiUpdate = nil
            guard let report, pageJevEnabled || pageGPTEnabled else { return }
            // @Published emits in willSet, while analyzeCurrentPage reads the stored report.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isMinimized,
                      self.context.currentPageReport?.syncID == report.syncID else { return }
                self.analyzeCurrentPage()
            }
        }
        archiveSubscription = context.$archivedMessages.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self else { return }
            cancelAnalysis()
            aiUpdate = nil
            pageAnalysisCache.removeAll()
            let revision = analysisGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, !self.isMinimized, !self.context.isBusy,
                      self.analysisGeneration == revision,
                      self.pageJevEnabled || self.pageGPTEnabled else { return }
                self.analyzeCurrentPage()
            }
        }
        if observesSystemWindows {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                         NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                         NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
                workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.preview = false
                        self?.reconnect()
                    }
                })
            }
            screenToken = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.detached = false
                    self?.layout()
                }
            }
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let current = PermissionManager.isTrusted
                    if current != self.trusted { self.trusted = current; self.reconnect() }
                }
            }
            reconnect()
        } else {
            syncClickMonitor()
        }
        if !trusted { showAssistant() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        conversationBackgrounds.removeAll()
        cancelAnalysis()
        mediaSamples.cancel()
        context.clear()
        resultSubscription?.cancel()
        resultSubscription = nil
        pageAnalysisCache.removeAll()
        pageSubscription?.cancel()
        pageSubscription = nil
        archiveSubscription?.cancel()
        archiveSubscription = nil
        messageReviewActive = false
        endMessageEditing()
        _ = gate.advance()
        permissionTimer?.invalidate()
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        if observesSystemWindows { provider.shutdown() }
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        pendingManualRecognition?.cancel()
        pendingManualRecognition = nil
        historyTask?.cancel()
        historyTask = nil
        clickMonitor.stop()
        panel.orderOut(nil)
    }

    func minimizeAssistant() {
        guard !stopped, !isMinimized else { return }
        isMinimized = true
        preview = false
        cancelAnalysis()
        mediaSamples.cancel()
        context.invalidate()
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        pendingManualRecognition?.cancel()
        pendingManualRecognition = nil
        historyTask?.cancel()
        historyTask = nil
        recognitionSource = nil
        syncClickMonitor()
        if observesSystemWindows { provider.observe(pid: nil, generation: gate.advance()) }
        panel.orderOut(nil)
    }

    func closeAssistant() {
        stop()
        terminateApplication()
    }

    func setPageAnalysis(_ enabled: Bool, provider: AIProviderKind) {
        if enabled && !aiSettings.isEnabled(provider) {
            aiNotice = "请先在 AI 设置中启用 \(provider.title)。"
            showAISettings()
            return
        }
        if provider == .jev { pageJevEnabled = enabled } else { pageGPTEnabled = enabled }
        cancelAnalysis()
        aiUpdate = nil
        if pageJevEnabled || pageGPTEnabled { analyzeCurrentPage() }
        else { aiNotice = nil }
    }

    func conversationBackground(for sessionID: UUID) -> ConversationBackground {
        conversationBackgrounds[sessionID] ?? ConversationBackground()
    }

    @discardableResult
    func setConversationBackground(_ background: ConversationBackground, sessionID: UUID) -> Bool {
        guard !stopped, context.result?.session?.localSessionID == sessionID else { return false }
        conversationBackgrounds[sessionID] = background.isEmpty ? nil : background
        cancelAnalysis()
        aiUpdate = nil
        pageAnalysisCache.removeAll()
        if pageJevEnabled || pageGPTEnabled { analyzeCurrentPage() }
        return true
    }

    func analyzeCurrentPage() {
        guard !stopped, !isMinimized,
              let report = context.currentPageReport, report.source == .visiblePage,
              (pageJevEnabled && aiSettings.jevEnabled || pageGPTEnabled && aiSettings.gptEnabled) else {
            aiNotice = "当前屏暂无可分析的文字。"
            return
        }
        cancelAnalysis()
        let selectedMessages = context.currentPageMessages
        let selectedIDs = Set(selectedMessages.map(\.id))
        guard !selectedMessages.isEmpty, selectedMessages.allSatisfy({ $0.sessionID == report.sessionID }) else {
            aiNotice = "当前屏暂无可分析的文字。"
            return
        }
        let background = conversationBackground(for: report.sessionID)
        let archive: ArchiveRepository
        let stored: [ArchivedMessage]
        do {
            archive = try archiveAccess.open()
            stored = try archive.messages(sessionID: report.sessionID)
        } catch {
            aiNotice = "无法读取加密归档，未请求 AI。"
            return
        }
        let archiveIDs = context.currentMessageArchiveIDs
        let history = AIArchiveHistory.prior(stored: stored, current: selectedMessages,
                                             archiveIDs: archiveIDs, sessionID: report.sessionID)
        let key = PageAnalysisKey(syncID: report.syncID, messageIDs: selectedIDs,
                                  fingerprints: SpeakingRoundBuilder.build(selectedMessages).map(\.fingerprint),
                                  archiveFingerprints: SpeakingRoundBuilder.build(history).map(\.fingerprint),
                                  archiveIDs: archiveIDs,
                                  jev: pageJevEnabled, gpt: pageGPTEnabled, background: background)
        let run = analysisGeneration
        aiNotice = nil
        aiUpdate = nil
        if let cached = pageAnalysisCache[key] {
            aiUpdate = cached
            return
        }
        isAnalyzing = true
        analyzingSessionID = report.sessionID
        aiTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if analysisGeneration == run {
                    isAnalyzing = false; aiTask = nil; analyzingSessionID = nil
                }
            }
            let orchestrator = AIOrchestrator(archive: archive, decisionProvider: JevProvider(),
                llmProvider: CodexReplyProvider(client: CodexAppServerClient(
                    codexHome: aiSettings.codexHomeURL)), credentials: ProviderCredentialStore())
            aiOrchestrator = orchestrator
            let update = await orchestrator.process(report: report, settings: aiSettings,
                visibleMessageIDs: selectedIDs, visibleMessages: selectedMessages, archiveIDs: archiveIDs,
                isVisiblePageCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.context.currentPageReport?.syncID == report.syncID
                        && self.context.currentPageMessages == selectedMessages
                        && self.context.currentMessageArchiveIDs == archiveIDs
                        && self.conversationBackground(for: report.sessionID) == background
                }, runJev: pageJevEnabled, runGPT: pageGPTEnabled, background: background)
            guard !Task.isCancelled, analysisGeneration == run,
                  context.currentPageReport?.syncID == report.syncID,
                  context.result?.session?.localSessionID == report.sessionID else { return }
            if update.status == .processed && update.errors.isEmpty { pageAnalysisCache[key] = update }
            aiUpdate = update
        }
    }

    func cancelAnalysis() {
        analysisGeneration &+= 1
        aiTask?.cancel()
        aiOrchestrator?.cancelAll()
        isAnalyzing = false
    }

    func reconnect() {
        guard !stopped, !isMinimized, observesSystemWindows else { return }
        if PermissionManager.isTrusted, messageReviewActive, snapshot != nil { return }
        let app = frontmostApplication()
        if PermissionManager.isTrusted, panel.isVisible, snapshot != nil,
           app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return
        }
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        context.invalidate()
        recognitionSource = nil
        trusted = PermissionManager.isTrusted
        syncClickMonitor()
        let generation = gate.advance()
        snapshot = nil
        latencies.removeAll()
        guard trusted else {
            provider.observe(pid: nil, generation: generation)
            status = "需要辅助功能权限"
            if !trusted { showAssistant() }
            return
        }
        guard let app, !app.isHidden,
              FollowPolicy.accepts(bundleID: app.bundleIdentifier,
                                   ownBundleID: Bundle.main.bundleIdentifier ?? "local.macbusiness.AISecretary", mode: mode) else {
            provider.observe(pid: nil, generation: generation)
            status = mode == .weChat ? "请切换到微信窗口" : "当前应用不在可跟随范围"
            if !preview { panel.orderOut(nil) }
            return
        }
        status = "正在连接 \(app.localizedName ?? "当前应用")…"
        if !preview { panel.orderOut(nil) }
        provider.observe(pid: app.processIdentifier, appName: app.localizedName ?? "当前应用",
                         bundleID: app.bundleIdentifier ?? "", generation: generation)
    }

    func receive(_ update: WindowUpdate) {
        guard !stopped, !isMinimized, gate.accepts(update.generation), trusted else { return }
        if messageReviewActive { return }
        if snapshot != nil, panel.isVisible,
           frontmostApplication()?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return
        }
        let windowChanged = update.snapshot == nil || snapshot?.identity != update.snapshot?.identity
        let lostMainWindow = snapshot?.isMainWindow == true && update.snapshot?.isMainWindow != true
        if windowChanged || lostMainWindow {
            pendingAutomaticRecognition?.cancel()
            pendingAutomaticRecognition = nil
        }
        if windowChanged || lostMainWindow || snapshot?.title != update.snapshot?.title {
            context.invalidate()
            recognitionSource = nil
        }
        snapshot = update.snapshot
        status = update.status
        if snapshot == nil {
            if !preview { panel.orderOut(nil) }
            return
        }
        layout()
        if update.isGeometryEvent && !detached {
            latencies.append((ProcessInfo.processInfo.systemUptime - update.receivedAt) * 1000)
            if latencies.count > 120 { latencies.removeFirst() }
        }
    }

    func layout() {
        guard !stopped, !isMinimized, !panel.isLiveResizing, !isLayingOut else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        guard let snapshot else {
            guard preview else { return }
            compact = false
            let screenHeight = (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 220
            let height = expanded
                ? PanelSizePolicy.expandedHeight(contentHeight: expandedContentHeight,
                                                 targetHeight: screenHeight, screenHeight: screenHeight)
                : PanelSizePolicy.collapsedHeight
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - height)
            let frame = CGRect(origin: origin, size: CGSize(width: panelWidth, height: height))
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible { panel.orderFront(nil) }
            return
        }
        let displays = screens()
        guard let primary = displays.first else { return }
        let target = PanelPlacement.fromAX(snapshot.axFrame, primaryHeight: primary.frame.height)
        let screens = displays.map(\.visibleFrame)
        guard let screen = PanelPlacement.screen(for: detached ? panel.frame : target, screens: screens) else { return }
        let height = expanded
            ? PanelSizePolicy.expandedHeight(contentHeight: expandedContentHeight,
                                             targetHeight: target.height, screenHeight: screen.height)
            : PanelSizePolicy.collapsedHeight
        guard let placement = PanelPlacement.place(target: target, screens: screens,
                                                    panelSize: CGSize(width: panelWidth, height: height)) else { return }
        compact = placement.compact
        if detached {
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - placement.frame.height)
            let frame = CGRect(origin: origin, size: placement.frame.size)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        } else {
            if panel.frame != placement.frame { panel.setFrame(placement.frame, display: true) }
        }
        if !panel.isVisible { panel.orderFront(nil) }
    }

    func showAssistant() {
        guard !stopped else { return }
        if isMinimized {
            isMinimized = false
            syncClickMonitor()
            reconnect()
        }
        preview = snapshot == nil
        layout()
        if preview { panel.center() }
        panel.orderFront(nil)
    }

    func showAISettings() { aiSettingsWindow.present(target: captureTarget) }

    func handleApplicationReopen() {
        showAssistant()
        // Reopening an LSUIElement app can emit a workspace activation callback that hides
        // unsupported frontmost apps. Restore the panel after that callback has completed.
        DispatchQueue.main.async { [weak self] in self?.showAssistant() }
    }

    func collapseResult() {
        expanded = false
        layout()
    }

    func showInlineResult() {
        expanded = context.result != nil
        showAssistant()
    }

    func updateMessageContentHeight(_ height: CGFloat) {
        guard height.isFinite, height >= 0, abs(height - messageContentHeight) >= 1 else { return }
        messageContentHeight = height
        layout()
    }

    func beginMessageEditing() {
        panel.allowsTextInput = true
        panel.makeKey()
    }

    func beginMessageReview() {
        messageReviewActive = true
        beginMessageEditing()
    }

    func endMessageReview() {
        messageReviewActive = false
        endMessageEditing()
        guard observesSystemWindows else { return }
        let app = frontmostApplication()
        let isOwnApp = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let acceptsApp = FollowPolicy.accepts(bundleID: app?.bundleIdentifier,
            ownBundleID: Bundle.main.bundleIdentifier ?? "local.macbusiness.AISecretary", mode: mode)
        if !isOwnApp && !acceptsApp { reconnect() }
    }

    func endMessageEditing() {
        guard !messageReviewActive else { return }
        if panel.isKeyWindow { panel.resignKey() }
        panel.allowsTextInput = false
    }

    func selectMode(_ mode: FollowMode) {
        self.mode = mode
        detached = false
        preview = false
        reconnect()
    }

    func resumeAttachment() {
        detached = false
        preview = false
        reconnect()
    }

    func toggleAutomaticRecognition() {
        automaticRecognitionEnabled.toggle()
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        if !automaticRecognitionEnabled, recognitionSource == .automatic {
            context.invalidate()
            recognitionSource = nil
        }
        syncClickMonitor()
    }

    func handleConversationClick(at point: CGPoint) {
        guard !stopped, !isMinimized, automaticRecognitionEnabled, trusted, !messageReviewActive,
              !context.isAutoScrolling,
              let snapshot, snapshot.isMainWindow, snapshot.bundleID == "com.tencent.xinWeChat",
              frontmostPID() == snapshot.pid,
              ConversationClickRegion.contains(point, windowFrame: snapshot.axFrame) else { return }
        scheduleAutomaticRecognition(snapshot: snapshot)
    }

    func handleConversationScroll(at point: CGPoint, direction: VisiblePageDirection = .unknown) {
        guard !stopped, !isMinimized, automaticRecognitionEnabled, trusted, !messageReviewActive,
              !context.isAutoScrolling,
              let snapshot, snapshot.bundleID == "com.tencent.xinWeChat",
              frontmostPID() == snapshot.pid,
              ConversationScrollRegion.contains(point, windowFrame: snapshot.axFrame) else { return }
        scheduleAutomaticRecognition(snapshot: snapshot, direction: direction)
    }

    private func scheduleAutomaticRecognition(snapshot: WindowSnapshot,
                                              direction: VisiblePageDirection = .unknown) {
        pendingAutomaticRecognition?.cancel()
        let identity = snapshot.identity
        pendingAutomaticRecognition = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: automaticDelayNanoseconds)
            guard !Task.isCancelled, !stopped, !isMinimized, trusted, automaticRecognitionEnabled,
                  !messageReviewActive,
                  let current = self.snapshot, current.identity == identity,
                  current.bundleID == "com.tencent.xinWeChat",
                  frontmostPID() == current.pid else { return }
            context.invalidate()
            context.noteViewportDirection(direction)
            guard let first = startRecognition(source: .automatic),
                  let target = captureTarget else { return }
            await first.value
            guard !Task.isCancelled, recognitionSource == .automatic,
                  context.result?.window == target.title,
                  context.result?.messages.isEmpty == true,
                  context.result?.classifications.allSatisfy({ $0.kind == .unknown }) == true else { return }
            // WeChat can still be painting the new conversation when the first capture runs.
            // Retry one settled frame only when that frame yielded no recognizable regions.
            try? await Task.sleep(nanoseconds: max(automaticDelayNanoseconds, 700_000_000))
            guard !Task.isCancelled, !stopped, !isMinimized, trusted, automaticRecognitionEnabled,
                  !messageReviewActive, !context.isBusy,
                  let latest = self.snapshot, latest.identity == target.identity,
                  latest.title == target.title, frontmostPID() == latest.pid else { return }
            context.invalidate()
            context.noteViewportDirection(direction)
            startRecognition(source: .automatic)
        }
    }

    func recognizeCurrentWindow() {
        guard !stopped, !isMinimized else { return }
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        pendingManualRecognition?.cancel()
        pendingManualRecognition = nil
        guard !stopped, let target = captureTarget else {
            aiNotice = "当前没有可识别的微信窗口。"
            return
        }
        guard screenCaptureAllowed() else { context.fail(.permission); return }
        if frontmostPID() == target.pid {
            aiNotice = nil
            context.invalidate()
            startRecognition(source: .manual)
            return
        }
        guard activateTarget(target.pid) else {
            aiNotice = "无法切回微信，当前识别结果已保留。"
            return
        }
        pendingManualRecognition = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, !stopped, !isMinimized else { return }
                if let current = captureTarget, current.pid == target.pid,
                   current.title == target.title, frontmostPID() == target.pid {
                    pendingManualRecognition = nil
                    aiNotice = nil
                    context.invalidate()
                    startRecognition(source: .manual)
                    return
                }
            }
            pendingManualRecognition = nil
            aiNotice = "微信未进入前台，当前识别结果已保留。"
        }
    }

    func syncRecentHistory() {
        guard !stopped, !isMinimized, trusted, !context.isBusy, let target = captureTarget,
              screenCaptureAllowed() else { return }
        pendingAutomaticRecognition?.cancel()
        pendingAutomaticRecognition = nil
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer { historyTask = nil }
            _ = NSRunningApplication(processIdentifier: target.pid)?.activate()
            try? await Task.sleep(nanoseconds: 350_000_000)
            var ready = false
            for attempt in 0..<4 {
                guard !Task.isCancelled, !isMinimized, let current = snapshot,
                      current.identity == target.identity, frontmostPID() == target.pid else { return }
                guard let recognition = context.start(target) else { return }
                await recognition.value
                if context.result?.session != nil, context.result?.window == target.title {
                    ready = true
                    break
                }
                if attempt < 3 { try? await Task.sleep(nanoseconds: 600_000_000) }
            }
            guard ready, !Task.isCancelled, !isMinimized, let current = snapshot,
                  current.identity == target.identity else { return }
            let task = context.startHistorySync(target) { [weak self] in
                guard let self else { return .cancelled }
                guard !isMinimized else { return .cancelled }
                guard trusted, screenCaptureAllowed() else { return .permissionRevoked }
                guard let snapshot, snapshot.identity == target.identity,
                      snapshot.pid == target.pid else { return .sessionChanged }
                guard frontmostPID() == target.pid else { return .userIntervened }
                return nil
            }
            await task?.value
            guard !Task.isCancelled, !isMinimized, let report = context.historyReport,
                  report.status == .complete || report.status == .partial,
                  let current = snapshot, current.identity == target.identity,
                  frontmostPID() == target.pid, !context.isBusy else { return }
            _ = context.start(target)
        }
    }

    @discardableResult
    private func startRecognition(source: RecognitionSource) -> Task<Void, Never>? {
        guard !stopped, !isMinimized, let target = captureTarget, !context.isProcessing else { return nil }
        guard screenCaptureAllowed() else { context.fail(.permission); return nil }
        let task = context.start(target)
        if task != nil { recognitionSource = source }
        return task
    }

    private func syncClickMonitor() {
        guard !stopped, !isMinimized, trusted, automaticRecognitionEnabled else {
            clickMonitor.stop()
            return
        }
        clickMonitor.start(clickHandler: { [weak self] point in
            Task { @MainActor [weak self] in
                self?.handleConversationClick(at: point)
            }
        }, scrollHandler: { [weak self] point, direction in
            Task { @MainActor [weak self] in
                self?.handleConversationScroll(at: point, direction: direction)
            }
        })
    }

}
