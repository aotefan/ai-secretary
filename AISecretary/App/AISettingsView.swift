import SwiftUI
import AppKit

@MainActor
final class AISettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settings: AISettings
    private let samples: MediaSampleCollector
    private let activateTarget: (WindowCaptureTarget) -> Bool
    private let frontmostPID: () -> pid_t?
    private var sampleTarget: WindowCaptureTarget?
    private var sampleCaptureTask: Task<Void, Never>?
    private var sampleCaptureGeneration = 0

    init(settings: AISettings, samples: MediaSampleCollector,
         activateTarget: @escaping (WindowCaptureTarget) -> Bool = { target in
             guard let app = NSRunningApplication(processIdentifier: target.pid) else { return false }
             app.activate(options: [])
             return true
         }, frontmostPID: @escaping () -> pid_t? = {
             NSWorkspace.shared.frontmostApplication?.processIdentifier
         }) {
        self.settings = settings
        self.samples = samples
        self.activateTarget = activateTarget
        self.frontmostPID = frontmostPID
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 620),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "启用 AI"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    func loadSettingsContent() {
        window?.contentView = NSHostingView(rootView: AISettingsView(settings: settings, samples: samples,
            onCapture: { [weak self] in _ = self?.captureCurrentSamples() }))
    }

    func present(target: WindowCaptureTarget? = nil) {
        if let target { sampleTarget = target }
        if window?.isVisible != true { loadSettingsContent() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        settings.cancelEnable()
        sampleCaptureGeneration += 1
        sampleCaptureTask?.cancel()
        sampleCaptureTask = nil
        samples.cancel()
        sampleTarget = nil
        window?.contentView = nil
    }

    @discardableResult
    func captureCurrentSamples() -> Task<Void, Never>? {
        guard samples.isEnabled, sampleCaptureTask == nil else { return nil }
        let target = sampleTarget
        sampleCaptureGeneration += 1
        let generation = sampleCaptureGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if sampleCaptureGeneration == generation { sampleCaptureTask = nil } }
            guard !Task.isCancelled, sampleCaptureGeneration == generation else { return }
            // Activation is limited to the explicit capture button; ScreenProvider revalidates the window.
            if let target, activateTarget(target) {
                for _ in 0..<20 {
                    if frontmostPID() == target.pid { break }
                    do { try await Task.sleep(nanoseconds: 50_000_000) }
                    catch { return }
                    guard !Task.isCancelled, sampleCaptureGeneration == generation else { return }
                }
            }
            guard !Task.isCancelled, sampleCaptureGeneration == generation else { return }
            await samples.captureCurrent(target)
            guard !Task.isCancelled, sampleCaptureGeneration == generation,
                  window?.isVisible == true else { return }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        sampleCaptureTask = task
        return task
    }
}

struct AISettingsView: View {
    @ObservedObject var settings: AISettings
    @ObservedObject var samples: MediaSampleCollector
    let onCapture: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("启用 AI").font(.title2.bold())
                Text("Jev 使用 TypeSafe API Key；GPT 使用本机已登录的 Codex CLI，不需要在应用中配置 OpenAI API Key。")
                    .foregroundStyle(.secondary)
                ForEach(AIProviderKind.allCases, id: \.self) { provider in
                    AIProviderSettingsRow(settings: settings, provider: provider)
                }
                MediaSampleView(collector: samples, settings: settings, onCapture: onCapture)
            }.padding(22)
        }.frame(width: 510, height: 620)
    }
}

private struct AIProviderSettingsRow: View {
    @ObservedObject var settings: AISettings
    let provider: AIProviderKind
    @State private var key = ""
    @State private var codexHomeDraft = ""
    @State private var codexHomeNotice = ""
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("启用 \(provider.title)", isOn: Binding(
                get: { settings.isEnabled(provider) },
                set: { enabled in
                    if enabled { settings.requestEnable(provider) }
                    else { settings.setEnabled(false, for: provider) }
                }))
                .toggleStyle(.switch)
            Text("启用前说明").font(.headline)
            disclosure
            if provider == .gpt {
                Text("由本机 Codex CLI 管理登录；应用不读取或保存 OpenAI API Key。回复仅供人工审核。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Codex 配置目录（多账号时选择当前已登录的目录）")
                    .font(.caption)
                HStack {
                    TextField("留空使用默认 ~/.codex", text: $codexHomeDraft)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Codex 配置目录")
                    Button("使用此目录") {
                        codexHomeNotice = settings.setCodexHomePath(codexHomeDraft)
                            ? "已保存 Codex 配置目录。" : "目录不存在，请检查路径。"
                    }
                }
                if !codexHomeNotice.isEmpty {
                    Text(codexHomeNotice).font(.caption).foregroundStyle(.secondary)
                }
            }
            if settings.pendingEnable == provider {
                VStack(alignment: .leading, spacing: 6) {
                    if provider == .jev {
                        Text("输入 Jev API Key，确认时将保存到本机 Keychain。")
                            .font(.caption)
                        HStack {
                            SecureField("输入 API Key", text: $key)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Jev API Key")
                                .focused($keyFocused)
                            Button("粘贴") {
                                if let pasted = NSPasteboard.general.string(forType: .string) { key = pasted }
                            }
                            .accessibilityLabel("从剪贴板粘贴 Jev API Key")
                        }
                    }
                    HStack {
                        Text("确认启用 \(provider.title)？").font(.subheadline)
                        Spacer()
                        Button("取消") {
                            key = ""
                            settings.cancelEnable()
                        }
                        Button(provider == .jev ? "保存并启用" : "已阅读并启用") {
                            if settings.confirmEnable(credential: key) { key = "" }
                        }
                            .accessibilityLabel("已阅读并启用 \(provider.title)")
                    }
                    if settings.status(for: provider).contains("请先配置")
                        || settings.status(for: provider).contains("无法") {
                        Text(settings.status(for: provider)).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(10)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(settings.status(for: provider)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .onChange(of: settings.pendingEnable) { _, pending in
            if pending == .jev && provider == .jev { keyFocused = true }
            else if provider == .jev { keyFocused = false; key = "" }
        }
        .onAppear {
            if provider == .gpt { codexHomeDraft = settings.codexHomePath }
        }
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(provider == .jev ? "Jev · api.typesafe.ai" : "GPT · 本机 Codex app-server")
            Text("打开浮窗中的 Jev 或 GPT 开关后，回复分析发送当前可见消息及选中的同会话历史归档文字（较新优先、限长）、结构化标签及你填写的本会话背景和沟通目标；不发送整库或其他会话。Jev 判断与候选排序分别调用，可能计入服务额度。")
            Text(provider == .jev
                 ? "Jev 零数据留存（ZDR）需企业客户另行申请，并非默认。"
                 : "Codex CLI 使用本机已有的 ChatGPT 登录状态；处理仍经模型服务，可能受其数据保留政策约束。")
            if provider == .gpt {
                Text("聊天图片识别是独立功能，默认关闭；仅在下方单独授权开关后，当前可见消息区域才会上传识别。")
            }
            Link("\(provider.title) 官方说明", destination: URL(string: provider == .jev
                ? "https://docs.typesafe.ai/legal"
                : "https://developers.openai.com/codex/app-server")!)
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
    }
}
