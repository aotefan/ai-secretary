import AppKit
import ApplicationServices

enum PermissionManager {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor static func requestScreenCapture() {
        let alert = NSAlert()
        alert.messageText = "允许 AI秘书识别窗口文字"
        alert.informativeText = """
        屏幕录制是 macOS 的系统级权限。自动识别默认开启：辅助功能已授权且微信在前台时，在当前可见且未最小化的微信主窗口左侧 30% 会话列表内左键点击，会在约 350 毫秒后复查条件并截图；也可点击“手动识别”触发。单条超出屏幕的长文字可能自动向下滚动，最多补采 6 页，仅在同一会话且正文有可靠重叠时合并。

        默认只在本机处理，不上传或保存截图。若你在 AI 设置中单独开启 GPT 图片识别，当前可见消息区域图像会通过本机已登录的 Codex CLI 交给模型分类；若另启用本地样本采集，单条裁剪会加密保存在本机。关闭 GPT 图片识别后不会再上传。关闭自动识别后仍可手动识别，浮窗继续跟随。识别前没有应用内首次确认。

        请在系统设置中自行开启；若授权后仍提示未授权，请退出并重启当前版本。
        """
        alert.addButton(withTitle: "前往授权")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
