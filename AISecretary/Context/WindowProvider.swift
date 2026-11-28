import AppKit
import AXSwift

struct WindowSnapshot {
    let appName: String
    let bundleID: String
    let title: String
    let axFrame: CGRect
    let pid: pid_t
    let identity: UUID
    let isMainWindow: Bool

    init(appName: String, bundleID: String, title: String, axFrame: CGRect,
         pid: pid_t = 0, identity: UUID = UUID(), isMainWindow: Bool = true) {
        self.appName = appName
        self.bundleID = bundleID
        self.title = title
        self.axFrame = axFrame
        self.pid = pid
        self.identity = identity
        self.isMainWindow = isMainWindow
    }
}

struct WindowUpdate {
    let generation: Int
    let snapshot: WindowSnapshot?
    let status: String
    let receivedAt: TimeInterval
    let isGeometryEvent: Bool
}

struct WeChatWindowCandidate {
    let title: String
    let isStandard: Bool
    let isMinimized: Bool
    let hasUsableFrame: Bool
}

enum WeChatPrimaryWindowSelector {
    static func selectIndex(in candidates: [WeChatWindowCandidate], pinnedIndex: Int?) -> Int? {
        if let pinnedIndex, candidates.indices.contains(pinnedIndex) { return pinnedIndex }

        let visibleStandard = candidates.indices.filter {
            candidates[$0].isStandard && !candidates[$0].isMinimized && candidates[$0].hasUsableFrame
        }
        if let explicit = visibleStandard.first(where: { isWeChatTitle(candidates[$0].title) }) {
            return explicit
        }
        return nil
    }

    private static func isWeChatTitle(_ title: String) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "微信" || normalized == "wechat"
    }
}

private final class WindowRequest: NSObject {
    let pid: pid_t?
    let appName: String
    let bundleID: String
    let generation: Int

    init(pid: pid_t?, appName: String, bundleID: String, generation: Int) {
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.generation = generation
    }
}

/// AX objects and their observer are confined to one thread with a live run loop.
final class WindowProvider {
    private let worker: WindowWorker
    private let thread: Thread

    init(deliver: @escaping (WindowUpdate) -> Void) {
        let worker = WindowWorker(deliver: deliver)
        self.worker = worker
        thread = Thread(target: worker, selector: #selector(WindowWorker.run), object: nil)
        thread.name = "AISecretary.WindowObserver"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func observe(pid: pid_t?, appName: String = "", bundleID: String = "", generation: Int) {
        let request = WindowRequest(pid: pid, appName: appName, bundleID: bundleID, generation: generation)
        worker.perform(#selector(WindowWorker.configure(_:)), on: thread, with: request, waitUntilDone: false)
    }

    func shutdown() {
        worker.perform(#selector(WindowWorker.shutdown), on: thread, with: nil, waitUntilDone: false)
    }
}

private final class WindowWorker: NSObject {
    private let deliver: (WindowUpdate) -> Void
    private var observer: AXSwift.Observer?
    private var application: AXSwift.Application?
    private var subscription = WindowSubscription()
    private var windowIdentity = UUID()
    private var request: WindowRequest?
    private var running = true
    private var unsupported = Set<String>()
    private var pinnedWeChatWindow: UIElement?

    init(deliver: @escaping (WindowUpdate) -> Void) { self.deliver = deliver }

    @objc func run() {
        let port = Port()
        RunLoop.current.add(port, forMode: .default)
        while running {
            autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        RunLoop.current.remove(port, forMode: .default)
    }

    @objc func shutdown() {
        observer?.stop()
        observer = nil
        application = nil
        subscription = WindowSubscription()
        pinnedWeChatWindow = nil
        running = false
    }

    @objc func configure(_ request: WindowRequest) {
        let preserveWeChatPin = self.request?.pid == request.pid && request.pid != nil &&
            self.request?.bundleID == "com.tencent.xinWeChat" && request.bundleID == "com.tencent.xinWeChat"
        let preservedWindow = preserveWeChatPin ? pinnedWeChatWindow : nil
        observer?.stop()
        observer = nil
        subscription = WindowSubscription()
        application = nil
        pinnedWeChatWindow = preservedWindow
        unsupported.removeAll()
        self.request = request
        guard let pid = request.pid else { return }
        let time = ProcessInfo.processInfo.systemUptime
        do {
            guard let app = AXSwift.Application(forProcessID: pid) else {
                publish(nil, status: "目标应用已退出", time: time)
                return
            }
            app.messagingTimeout = 0.2
            application = app
            let newObserver = try AXSwift.Observer(processID: pid) { [weak self] _, element, event in
                self?.receive(element, event: event)
            }
            observer = newObserver
            for event: AXNotification in [.focusedWindowChanged, .mainWindowChanged, .windowCreated,
                                          .applicationHidden, .applicationShown] {
                try register(event, on: app)
            }
            refresh(time: time)
        } catch {
            publish(nil, status: errorMessage(error), time: time)
        }
    }

    private func register(_ event: AXNotification, on element: UIElement) throws {
        do { try observer?.addNotification(event, forElement: element) }
        catch AXError.notificationUnsupported { unsupported.insert(event.rawValue) }
    }

    private func receive(_ element: UIElement, event: AXNotification) {
        let time = ProcessInfo.processInfo.systemUptime
        if event == .applicationHidden {
            publish(nil, status: "目标应用已隐藏", time: time)
            return
        }
        if element == subscription.element && (event == .uiElementDestroyed || event == .windowMiniaturized) {
            publish(nil, status: "窗口已关闭或最小化", time: time)
            // Re-read the focused window on the next run-loop pass, after the app's focus settles.
            perform(#selector(refreshAfterLifecycle), with: nil, afterDelay: 0.1)
            return
        }
        refresh(time: time, geometryEvent: event == .moved || event == .resized)
    }

    @objc private func refreshAfterLifecycle() {
        refresh(time: ProcessInfo.processInfo.systemUptime)
    }

    private func refresh(time: TimeInterval, geometryEvent: Bool = false) {
        guard let application, let request, let pid = request.pid else { return }
        guard let runningApp = NSRunningApplication(processIdentifier: pid),
              !runningApp.isTerminated, !runningApp.isHidden else {
            publish(nil, status: "目标应用不可见", time: time)
            return
        }
        do {
            let focused: UIElement? = try application.attribute(.focusedWindow)
            let mainWindow: UIElement? = try? application.attribute(.mainWindow)
            guard let target = try targetWindow(for: application, request: request,
                                                focused: focused, mainWindow: mainWindow) else {
                publish(nil, status: "当前应用未提供可跟随的窗口", time: time)
                return
            }
            target.messagingTimeout = 0.2
            if target != subscription.element { windowIdentity = UUID() }
            try subscription.replace(with: target, add: { try self.register($0, on: $1) },
                                     remove: { try? self.observer?.removeNotification($0, forElement: $1) })
            let attributes = try target.getMultipleAttributes([.position, .size, .title, .minimized])
            guard attributes[.minimized] as? Bool != true,
                  let position = attributes[.position] as? CGPoint,
                  let size = attributes[.size] as? CGSize, size.width > 0, size.height > 0 else {
                publish(nil, status: "窗口不可见或未提供位置", time: time)
                return
            }
            let snapshot = WindowSnapshot(appName: request.appName, bundleID: request.bundleID,
                                          title: attributes[.title] as? String ?? "未提供窗口标题",
                                          axFrame: CGRect(origin: position, size: size), pid: pid,
                                          identity: windowIdentity,
                                          isMainWindow: target == focused && target == mainWindow)
            publish(snapshot, status: unsupported.isEmpty ? "已连接 · 本地窗口感知" : "已连接 · 部分窗口通知不受支持",
                    time: time, geometryEvent: geometryEvent)
        } catch { publish(nil, status: errorMessage(error), time: time) }
    }

    private func targetWindow(for application: AXSwift.Application, request: WindowRequest,
                              focused: UIElement?, mainWindow: UIElement?) throws -> UIElement? {
        guard request.bundleID == "com.tencent.xinWeChat" else { return focused }
        let windows = try application.windows() ?? []
        if let pinnedWeChatWindow, windows.contains(pinnedWeChatWindow) { return pinnedWeChatWindow }
        let readable = windows.compactMap { window -> (UIElement, WeChatWindowCandidate)? in
            do {
                window.messagingTimeout = 0.2
                let attributes = try window.getMultipleAttributes([.role, .subrole, .title, .position, .size, .minimized])
                let size = attributes[.size] as? CGSize
                let candidate = WeChatWindowCandidate(
                    title: attributes[.title] as? String ?? "",
                    isStandard: attributes[.role] as? String == Role.window.rawValue &&
                        ((attributes[.subrole] as? String) == nil ||
                         attributes[.subrole] as? String == Subrole.standardWindow.rawValue),
                    isMinimized: attributes[.minimized] as? Bool == true,
                    hasUsableFrame: attributes[.position] is CGPoint &&
                        (size?.width ?? 0) > 0 && (size?.height ?? 0) > 0
                )
                return (window, candidate)
            } catch {
                return nil
            }
        }
        guard let selectedIndex = WeChatPrimaryWindowSelector.selectIndex(
            in: readable.map(\.1), pinnedIndex: nil
        ) else { return nil }
        let selected = readable[selectedIndex].0
        pinnedWeChatWindow = selected
        return selected
    }

    private func publish(_ snapshot: WindowSnapshot?, status: String, time: TimeInterval, geometryEvent: Bool = false) {
        guard let request else { return }
        let update = WindowUpdate(generation: request.generation, snapshot: snapshot, status: status,
                                  receivedAt: time, isGeometryEvent: geometryEvent)
        DispatchQueue.main.async { [deliver] in deliver(update) }
    }

    private func errorMessage(_ error: Error) -> String {
        switch error {
        case AXError.apiDisabled: return "辅助功能权限未开启"
        case AXError.cannotComplete: return "目标应用暂未响应，请从菜单重新连接"
        case AXError.invalidUIElement: return "目标窗口已失效，请重新连接"
        default: return "无法读取窗口元数据（\(error)）"
        }
    }
}
