import Foundation
import Combine

enum AIProviderKind: String, CaseIterable {
    case jev, gpt
    var title: String { self == .jev ? "Jev" : "GPT" }
}

@MainActor
final class AISettings: ObservableObject {
    @Published private(set) var jevEnabled: Bool
    @Published private(set) var gptEnabled: Bool
    @Published private(set) var gptVisionLabelsEnabled: Bool
    @Published private(set) var codexHomePath: String
    @Published private(set) var pendingEnable: AIProviderKind?
    @Published private var notices: [AIProviderKind: String] = [:]
    private let defaults: UserDefaults
    private let credentials: ProviderCredentialStoring
    private let codexAvailable: () -> Bool
    // The orchestrator installs its per-provider cancellation here when connected.
    var onDisable: (AIProviderKind) -> Void

    init(jevEnabled: Bool = false, gptEnabled: Bool = false,
         defaults: UserDefaults = .standard,
         credentials: ProviderCredentialStoring = ProviderCredentialStore(),
         codexAvailable: @escaping () -> Bool = { CodexAppServerClient.executableURL() != nil },
         onDisable: @escaping (AIProviderKind) -> Void = { _ in }) {
        self.defaults = defaults
        self.credentials = credentials
        self.codexAvailable = codexAvailable
        self.onDisable = onDisable
        self.jevEnabled = defaults.object(forKey: "ai.jev.enabled") as? Bool ?? jevEnabled
        self.gptEnabled = defaults.object(forKey: "ai.gpt.enabled") as? Bool ?? gptEnabled
        self.gptVisionLabelsEnabled = defaults.bool(forKey: "ai.gpt.vision-labels-enabled")
        self.codexHomePath = defaults.string(forKey: "ai.codex.home") ?? ""
        self.pendingEnable = nil
        // Reading Jev's Keychain item at startup can block the whole menu-bar UI after a
        // rebuilt app receives a new signing identity. The provider checks it on demand.
        if gptEnabled { _ = validateCredential(for: .gpt) }
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for provider: AIProviderKind,
                    disclosureAccepted: Bool = false) -> Bool {
        if enabled {
            guard disclosureAccepted else {
                notices[provider] = "请先阅读并确认启用前说明。"
                return false
            }
            guard validateCredential(for: provider) else { return false }
        }
        let wasEnabled = isEnabled(provider)
        if pendingEnable == provider { pendingEnable = nil }
        if provider == .jev { jevEnabled = enabled } else { gptEnabled = enabled }
        defaults.set(enabled, forKey: "ai.\(provider.rawValue).enabled")
        notices[provider] = nil
        if wasEnabled && !enabled { onDisable(provider) }
        return true
    }

    func requestEnable(_ provider: AIProviderKind) {
        pendingEnable = provider
    }

    func cancelEnable() {
        pendingEnable = nil
    }

    @discardableResult
    func confirmEnable(credential: String = "") -> Bool {
        guard let provider = pendingEnable else { return false }
        if provider == .jev && !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard saveCredential(credential, for: .jev) else { return false }
        }
        return setEnabled(true, for: provider, disclosureAccepted: true)
    }

    func isEnabled(_ provider: AIProviderKind) -> Bool {
        provider == .jev ? jevEnabled : gptEnabled
    }

    var codexHomeURL: URL? {
        codexHomePath.isEmpty ? nil : URL(fileURLWithPath: codexHomePath, isDirectory: true)
    }

    @discardableResult
    func setCodexHomePath(_ path: String) -> Bool {
        let path = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if path.isEmpty {
            codexHomePath = ""
            defaults.removeObject(forKey: "ai.codex.home")
            return true
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        codexHomePath = directory.path
        defaults.set(directory.path, forKey: "ai.codex.home")
        return true
    }

    @discardableResult
    func setGPTVisionLabelsEnabled(_ enabled: Bool, disclosureAccepted: Bool = false) -> Bool {
        guard !enabled || disclosureAccepted else { return false }
        gptVisionLabelsEnabled = enabled
        defaults.set(enabled, forKey: "ai.gpt.vision-labels-enabled")
        return true
    }

    func status(for provider: AIProviderKind) -> String {
        notices[provider] ?? (isEnabled(provider)
            ? (provider == .gpt ? "已启用；使用本机登录的 Codex CLI。" : "已启用；分析时验证 Jev 密钥。")
            : "已关闭；本地归档保留。")
    }

    @discardableResult
    func saveCredential(_ key: String, for provider: AIProviderKind) -> Bool {
        guard provider == .jev else { return false }
        do {
            try credentials.save(key, for: provider)
            notices[provider] = "API Key 已保存到 Keychain；尚未验证服务端有效性。"
            return true
        } catch {
            notices[provider] = "无法保存 API Key。请检查输入与 Keychain 访问权限。"
            return false
        }
    }

    private func validateCredential(for provider: AIProviderKind) -> Bool {
        if provider == .gpt {
            if codexAvailable() { return true }
            if isEnabled(provider) { setEnabled(false, for: provider) }
            notices[provider] = "未找到 Codex CLI。请先安装并登录 Codex。"
            return false
        }
        let notice: String
        do {
            if let key = try credentials.read(provider),
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            notice = "请先配置并保存 \(provider.title) API Key。"
        } catch {
            notice = "无法读取 Keychain；请解锁钥匙串并检查访问权限。"
        }
        if isEnabled(provider) { setEnabled(false, for: provider) }
        notices[provider] = notice
        return false
    }
}
