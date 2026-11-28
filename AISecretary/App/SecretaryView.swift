import SwiftUI
import AppKit

struct SecretaryStatus {
    let text: String

    init(state: ContextManager.State, trusted: Bool, hasCaptureTarget: Bool, hasResult: Bool,
         automaticRecognitionEnabled: Bool, windowStatus: String, recognitionCoverage: SyncCoverage? = nil,
         hasRecognizedText: Bool = true) {
        if case .failed = state {
            text = state.message
            return
        }
        if !trusted {
            text = "仅获取应用和窗口位置。请在系统设置中允许辅助功能。"
            return
        }
        switch state {
        case .capturing, .detectingLayout, .recognizingHeader, .recognizingMessages, .syncingHistory:
            text = state.message
        default:
            if !hasCaptureTarget { text = windowStatus }
            else if hasResult && recognitionCoverage == .partial && !hasRecognizedText {
                text = "聊天正文未识别 · 消息类型未确认"
            }
            else if hasResult && recognitionCoverage == .partial { text = "部分识别 · 图片或未知内容未读取" }
            else if !automaticRecognitionEnabled { text = "自动识别已关闭 · 可手动识别" }
            else if hasResult { text = "文字已识别 · 切换会话或滚动可更新" }
            else { text = "切换微信会话或滚动消息后自动识别" }
        }
    }
}

struct AIEntryPresentation {
    let status: String?
    let canAnalyze: Bool

    init(jevEnabled: Bool, gptEnabled: Bool, report: SyncReport?) {
        let providers = [(jevEnabled, "Jev"), (gptEnabled, "GPT")]
            .compactMap { $0.0 ? $0.1 : nil }
        guard !providers.isEmpty else {
            status = nil
            canAnalyze = false
            return
        }
        canAnalyze = report?.source == .visiblePage &&
            (report?.status == .complete || report?.status == .partial)
        status = "AI 已启用：\(providers.joined(separator: "、")) · " +
            (canAnalyze ? "可分析当前屏" : "等待当前屏文字")
    }
}

struct SecretaryControlsPresentation {
    let showPageAnalysis: Bool
    let showHistoryPull: Bool
    let showWindowSummary: Bool

    init(hasResult: Bool, hasCaptureTarget: Bool, providersEnabled: Bool,
         screenPermissionMissing: Bool = false) {
        showPageAnalysis = hasResult && providersEnabled
        showHistoryPull = hasResult && hasCaptureTarget
        showWindowSummary = hasResult || !screenPermissionMissing
    }
}

struct SecretaryView: View {
    private struct ReviewSnapshot: Identifiable {
        let id = UUID()
        let image: CGImage
        let capturedAt: Date
    }

    @ObservedObject var model: CopilotModel
    @ObservedObject var context: ContextManager
    @ObservedObject var aiSettings: AISettings
    private let accent = Color(red: 0.12, green: 0.48, blue: 0.40)
    @State private var reviewProcessing = false
    @State private var reviewNotice = ""
    @State private var reviewTask: Task<Void, Never>?
    @State private var reviewSnapshot: ReviewSnapshot?
    private struct BackgroundSelection: Identifiable {
        let id: UUID
        let title: String
    }
    @State private var backgroundSelection: BackgroundSelection?

    init(model: CopilotModel) {
        self.model = model
        self.context = model.context
        self.aiSettings = model.aiSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: model.compact ? 8 : 10) {
            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 26, height: 26)
                        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    Text("AI秘书").font(.system(size: 13, weight: .semibold))
                }
                .overlay(DragHandle().accessibilityHidden(true))
                .help("拖动以调整位置")
                Spacer()
                Button(action: model.minimizeAssistant) {
                    Image(systemName: "minus")
                }
                .accessibilityLabel("最小化 AI秘书")
                .help("最小化并暂停识别与 AI；可从菜单栏恢复")
                Button(action: model.closeAssistant) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("退出 AI秘书")
                .help("完全退出 AI秘书")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(height: 24)

            if model.expanded, let result = context.result {
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.session?.displayName ?? result.window)
                        .font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Text("已识别 \(context.archiveProjection.messages.count) 条文字 · 当前可见 \(result.messages.count) 条")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            } else if !model.compact && controls.showWindowSummary {
                HStack(spacing: 6) {
                    Circle().fill(model.snapshot == nil ? Color.orange : accent).frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                    Text(model.snapshot?.appName ?? (model.trusted ? "窗口助手" : "开启窗口感知"))
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(model.detached ? "自由位置" : "跟随")
                        .font(.system(size: 10)).foregroundStyle(accent)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(accent.opacity(0.08), in: Capsule())
                }
                Text(model.snapshot?.title ?? model.status)
                    .font(.system(size: 16, weight: .medium)).lineLimit(1)
            }

            Text(statusPresentation.text)
                .font(.system(size: model.compact ? 10 : 11))
                .foregroundStyle(.secondary)
                .lineLimit(model.compact ? 1 : 2)
                .help(statusPresentation.text)
            if let aiStatus = aiEntry.status {
                Text(aiStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(accent)
                    .lineLimit(2)
            }
            if controls.showPageAnalysis {
                HStack(spacing: 10) {
                    Toggle("Jev 意图分析", isOn: Binding(
                        get: { model.pageJevEnabled },
                        set: { model.setPageAnalysis($0, provider: .jev) }))
                    Toggle("GPT 诉求与回复", isOn: Binding(
                        get: { model.pageGPTEnabled },
                        set: { model.setPageAnalysis($0, provider: .gpt) }))
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 10))
                .help("分析当前消息、同会话历史归档及你填写的背景；较新消息优先，候选回复需人工确认")
                if let session = context.result?.session {
                    HStack {
                        Button("关系与沟通目标…") {
                            model.beginMessageReview()
                            backgroundSelection = BackgroundSelection(id: session.localSessionID, title: session.displayName)
                        }
                        Spacer(minLength: 0)
                        Text((model.aiUpdate?.contextScope ?? "同会话归档 · 较新优先")
                             + (model.conversationBackground(for: session.localSessionID).isEmpty ? "" : " · 含背景"))
                            .foregroundStyle(.secondary)
                    }.font(.system(size: 10)).buttonStyle(.borderless)
                }
            }
            if let notice = model.aiNotice {
                Text(notice).font(.system(size: 10)).foregroundStyle(.secondary)
            } else if model.isAnalyzing {
                ProgressView("正在分析当前屏…").font(.system(size: 10))
            }
            if let update = model.aiUpdate,
               update.syncID == context.currentPageReport?.syncID {
                ForEach(AIProviderKind.allCases, id: \.self) { provider in
                    if let error = update.errors[provider] {
                        Text("\(provider.title)：\(error)")
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if let report = context.historyReport {
                Text("已加密保存 \(report.insertedCount) 条 · \(report.scannedPages) 屏 · \(report.reason)")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            } else if let notice = context.archiveNotice {
                Text(notice).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            if context.state == .failed(.permission) {
                Button("打开屏幕录制设置", action: PermissionManager.requestScreenCapture)
                    .font(.system(size: 11)).buttonStyle(.borderless).foregroundStyle(accent)
            }
            if context.reviewImage != nil, context.result?.recognitionCoverage == .partial {
                Button("选择一条消息并确认类型") {
                    guard let image = context.reviewImage, let capturedAt = context.result?.timestamp else { return }
                    reviewNotice = ""
                    model.beginMessageReview()
                    reviewSnapshot = ReviewSnapshot(image: image, capturedAt: capturedAt)
                }
                    .font(.system(size: 11)).buttonStyle(.borderless).foregroundStyle(accent)
            }
            if controls.showHistoryPull {
                Button(context.state == .syncingHistory ? "拉取中…" : "拉取近24小时聊天") {
                    model.syncRecentHistory()
                }
                .font(.system(size: 11)).buttonStyle(.borderless).foregroundStyle(accent)
                .disabled(context.isBusy)
                .help("仅滚动并截取当前可见微信会话；本机识别、加密保存，无法验证覆盖范围时标记部分采集")
            }
            if model.expanded, context.result != nil {
                InlineMessageListView(model: model)
            } else {
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if !model.trusted {
                    Button("开启权限", action: PermissionManager.request)
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.white)
                } else {
                    Button(context.isProcessing ? "识别中…" : "手动识别", action: model.recognizeCurrentWindow)
                        .buttonStyle(.borderedProminent).tint(accent)
                        .disabled(model.captureTarget == nil || context.isProcessing)
                        .help(model.captureTarget == nil ? "请切换到微信窗口" : "仅截取当前微信窗口，本地识别，不上传")
                    Button(model.automaticRecognitionEnabled ? "自动关闭" : "自动开启",
                           action: model.toggleAutomaticRecognition)
                        .buttonStyle(.bordered).tint(accent)
                        .help(model.automaticRecognitionEnabled ? "关闭切换会话和滚动消息后的自动识别" : "开启切换会话和滚动消息后的自动识别")
                    if model.detached {
                        Button("恢复跟随", action: model.resumeAttachment)
                            .buttonStyle(.borderless).foregroundStyle(accent)
                    }
                }
                Spacer(minLength: 0)
                Button("AI…", action: model.showAISettings)
                    .buttonStyle(.borderless).foregroundStyle(accent)
                    .accessibilityLabel("启用 AI 设置")
            }.font(.system(size: 11))
        }
        .padding(model.compact ? 12 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.18))
        .background(FrostedGlass())
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .sheet(item: $backgroundSelection, onDismiss: { model.endMessageReview() }) { selection in
            ConversationBackgroundEditor(title: selection.title,
                initial: model.conversationBackground(for: selection.id),
                onCancel: { backgroundSelection = nil },
                onApply: { value in model.setConversationBackground(value, sessionID: selection.id) }) {
                    backgroundSelection = nil
                }
        }
        .sheet(item: $reviewSnapshot, onDismiss: {
            reviewTask?.cancel()
            reviewTask = nil
            reviewProcessing = false
            model.endMessageReview()
        }) { snapshot in
                let image = snapshot.image
                let capturedAt = snapshot.capturedAt
                MessageRegionReviewView(image: image, isProcessing: reviewProcessing, notice: reviewNotice,
                    onCancel: {
                        reviewTask?.cancel()
                        reviewSnapshot = nil
                    }) { bounds, kind in
                    guard reviewTask == nil else { return }
                    reviewNotice = ""
                    reviewProcessing = true
                    reviewTask = Task {
                        let succeeded = await context.confirmMessageRegion(bounds, as: kind)
                        guard !Task.isCancelled else { return }
                        reviewTask = nil
                        reviewProcessing = false
                        guard succeeded else {
                            reviewNotice = kind == .textMessage
                                ? "框内没有识别到文字，请调整框选后重试。"
                                : "确认失败，请重新框选后重试。"
                            return
                        }
                        _ = model.mediaSamples.saveConfirmedRegion(bounds, kind: kind, image: image,
                                                                   capturedAt: capturedAt)
                        reviewSnapshot = nil
                    }
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(
            LinearGradient(colors: [.white.opacity(0.8), .black.opacity(0.07)],
                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.7))
        .foregroundStyle(Color(red: 0.16, green: 0.20, blue: 0.22))
        .preferredColorScheme(.light)
    }

    private var statusPresentation: SecretaryStatus {
        SecretaryStatus(state: context.state, trusted: model.trusted,
                        hasCaptureTarget: model.captureTarget != nil, hasResult: context.result != nil,
                        automaticRecognitionEnabled: model.automaticRecognitionEnabled,
                        windowStatus: model.status, recognitionCoverage: context.result?.recognitionCoverage,
                        hasRecognizedText: !(context.result?.messages.isEmpty ?? true))
    }

    private var aiEntry: AIEntryPresentation {
        AIEntryPresentation(jevEnabled: aiSettings.jevEnabled,
                            gptEnabled: aiSettings.gptEnabled,
                            report: context.currentPageReport)
    }

    private var controls: SecretaryControlsPresentation {
        SecretaryControlsPresentation(hasResult: context.result != nil,
            hasCaptureTarget: model.captureTarget != nil,
            providersEnabled: aiSettings.jevEnabled || aiSettings.gptEnabled,
            screenPermissionMissing: context.state == .failed(.permission))
    }
}

struct MessageRegionReviewView: View {
    let image: CGImage
    var isProcessing = false
    var notice = ""
    let onCancel: () -> Void
    let onConfirm: (CGRect, MessageKind) -> Void
    @State private var bounds = CGRect.zero
    @State private var kind: MessageKind?
    @State private var isSelecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认一条消息").font(.headline)
            Text("框选完整的单条消息。此处只有选择“正文”才会读取框内正文；自动识别出的链接卡片可提取可见标题和摘要，图片、引用与合并记录不读正文。启用样本采集后，确认样本会加密保存在本机，供后续训练。")
                .font(.caption).foregroundStyle(.secondary)
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: previewSize.width, height: previewSize.height)
                .overlay(selectionOverlay)
            Picker("消息类型", selection: $kind) {
                Text("请选择").tag(Optional<MessageKind>.none)
                ForEach(MessageKind.allCases, id: \.rawValue) { item in
                    Text(item.displayLabel).tag(Optional(item))
                }
            }
            if isProcessing {
                ProgressView(kind == .textMessage ? "正在本机识别正文…" : "正在确认类型…")
                    .controlSize(.small)
            } else {
                Text(notice.isEmpty ? (selectionReady ? "已框选，请选择消息类型并确认。" : "请在截图上拖动框选一条消息。") : notice)
                    .font(.caption).foregroundStyle(notice.isEmpty ? Color.secondary : Color.orange)
            }
            HStack {
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button(kind == .textMessage ? "确认并识别正文" : "确认类型") {
                    if let kind { onConfirm(bounds, kind) }
                }.disabled(!selectionReady || kind == nil || isProcessing)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 680)
    }

    private var previewSize: CGSize {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(620 / width, 460 / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private var selectionReady: Bool {
        isSelecting && bounds.width * CGFloat(image.width) >= 4
            && bounds.height * CGFloat(image.height) >= 4
    }

    private var selectionOverlay: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                if isSelecting {
                    Rectangle().fill(.blue.opacity(0.15))
                        .overlay(Rectangle().stroke(.blue, lineWidth: 2))
                        .frame(width: bounds.width * size.width, height: bounds.height * size.height)
                        .offset(x: bounds.minX * size.width, y: (1 - bounds.maxY) * size.height)
                }
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                        guard !isProcessing else { return }
                        let startX = min(1, max(0, value.startLocation.x / size.width))
                        let endX = min(1, max(0, value.location.x / size.width))
                        let topY = min(1, max(0, value.startLocation.y / size.height))
                        let bottomY = min(1, max(0, value.location.y / size.height))
                        bounds = CGRect(x: min(startX, endX), y: 1 - max(topY, bottomY),
                                        width: abs(endX - startX), height: abs(bottomY - topY))
                        isSelecting = true
                    })
            }
        }
    }
}

extension ContextManager.State {
    var message: String {
        switch self {
        case .idle: return "切换微信会话或滚动消息自动识别，也可点击“手动识别”。"
        case .capturing: return "正在截取目标窗口…"
        case .detectingLayout: return "正在定位聊天区域…"
        case .calibrating: return "需要确认聊天区域"
        case .recognizingHeader: return "正在识别会话名称…"
        case .recognizingMessages: return "正在识别聊天正文…"
        case .syncingHistory: return "正在滚动拉取近24小时可见聊天…"
        case .resolvingSession: return "需要确认当前会话"
        case .ready: return "文字已识别"
        case .failed(let failure): return failure.message
        }
    }
}

private struct FrostedGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .aqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct DragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ nsView: HandleView, context: Context) {}

    final class HandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { (window as? FloatingPanel)?.drag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
}


private struct ConversationBackgroundEditor: View {
    let title: String
    let onCancel: () -> Void
    let onApply: (ConversationBackground) -> Bool
    let onFinish: () -> Void
    @State private var relationship: String
    @State private var facts: String
    @State private var goal: String
    @State private var notice = ""

    init(title: String, initial: ConversationBackground, onCancel: @escaping () -> Void,
         onApply: @escaping (ConversationBackground) -> Bool, onFinish: @escaping () -> Void) {
        self.title = title; self.onCancel = onCancel; self.onApply = onApply; self.onFinish = onFinish
        _relationship = State(initialValue: initial.relationship)
        _facts = State(initialValue: initial.facts)
        _goal = State(initialValue: initial.goal)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("会话背景 · \(title)").font(.headline)
            Text("这些内容是你提供的背景，AI 无法核实。仅在本次运行中按会话保留，退出后清除；应用后会随当前消息及选中的同会话归档文字发送给你已开启的分析服务。")
                .font(.caption).foregroundStyle(.secondary)
            TextField("对方与你的关系，例如客户、同事、朋友（40 字以内）", text: $relationship)
            Text("已知背景（2000 字以内）").font(.caption)
            TextEditor(text: $facts).frame(height: 100).border(.gray.opacity(0.2))
                .accessibilityLabel("已知会话背景")
            TextField("你希望达成什么，例如先澄清再承诺（300 字以内）", text: $goal, axis: .vertical)
                .lineLimit(2...4)
            if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("清空内容") { relationship = ""; facts = ""; goal = "" }
                Spacer()
                Button("用于本会话分析") {
                    guard relationship.count <= 40, facts.count <= 2000, goal.count <= 300 else {
                        notice = "内容超过字数限制，请缩短后再应用。"; return
                    }
                    if onApply(ConversationBackground(relationship: relationship, facts: facts, goal: goal)) {
                        onFinish()
                    } else { notice = "当前会话已变化，请关闭后重新打开。" }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 450).textFieldStyle(.roundedBorder)
    }
}
