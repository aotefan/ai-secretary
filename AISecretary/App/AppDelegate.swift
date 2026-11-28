import AppKit
import CopilotCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var model: CopilotModel?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        TextEditingMenu.install(on: NSApp)
        let model = CopilotModel(archiveEnabled: true)
        self.model = model
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "AI秘书")
        item.button?.toolTip = "AI秘书 · 窗口副驾驶"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        model.start()
    }

    public func applicationWillTerminate(_ notification: Notification) { model?.stop() }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.handleApplicationReopen()
        return true
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model else { return }
        menu.removeAllItems()
        let status = menu.addItem(withTitle: model.status, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(.separator())
        add("显示助手", action: #selector(show), to: menu)
        add(model.automaticRecognitionEnabled ? "关闭自动识别" : "开启自动识别",
            action: #selector(toggleAutomaticRecognition), to: menu)
        add("恢复吸附位置", action: #selector(resume), to: menu)
        add("显示识别结果", action: #selector(showResult), to: menu)
        menu.addItem(.separator())
        let wechat = add("仅跟随微信", action: #selector(weChat), to: menu)
        wechat.state = model.mode == .weChat ? .on : .off
        let active = add("跟随当前应用", action: #selector(activeApp), to: menu)
        active.state = model.mode == .activeApp ? .on : .off
        menu.addItem(.separator())
        add("重新连接", action: #selector(reconnect), to: menu)
        add("辅助功能权限…", action: #selector(permission), to: menu)
        add("屏幕录制权限…", action: #selector(screenPermission), to: menu)
        let latency = menu.addItem(withTitle: model.latencyDescription, action: nil, keyEquivalent: "")
        latency.isEnabled = false
        menu.addItem(.separator())
        add("退出 AI秘书", action: #selector(quit), to: menu)
    }

    @discardableResult private func add(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func show() { model?.showAssistant() }
    @objc private func toggleAutomaticRecognition() { model?.toggleAutomaticRecognition() }
    @objc private func resume() { model?.resumeAttachment() }
    @objc private func weChat() { model?.selectMode(.weChat) }
    @objc private func activeApp() { model?.selectMode(.activeApp) }
    @objc private func reconnect() { model?.reconnect() }
    @objc private func permission() { PermissionManager.request() }
    @objc private func screenPermission() { PermissionManager.requestScreenCapture() }
    @objc private func showResult() { model?.showInlineResult() }
    @objc private func quit() { NSApp.terminate(nil) }
}

@MainActor
enum TextEditingMenu {
    static func install(on application: NSApplication) {
        let main = application.mainMenu ?? NSMenu(title: "Main")
        guard !main.items.contains(where: { $0.title == "编辑" }) else { return }
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [
            ("剪切", #selector(NSText.cut(_:)), "x"),
            ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"),
            ("全选", #selector(NSText.selectAll(_:)), "a")
        ] {
            let item = edit.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = .command
        }
        let item = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        item.submenu = edit
        main.addItem(item)
        application.mainMenu = main
    }
}
