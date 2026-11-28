import AppKit
import CopilotCore

public final class FloatingPanel: NSPanel, NSWindowDelegate {
    public var onDrag: (() -> Void)?
    public var allowsTextInput = false
    public var onLiveResizeEnded: ((CGFloat) -> Void)?
    public var onScreenChanged: (() -> Void)?
    private(set) var isLiveResizing = false
    public override var canBecomeKey: Bool { allowsTextInput }
    public override var canBecomeMain: Bool { false }

    public init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 320, height: 220),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        delegate = self
        contentMinSize = NSSize(width: PanelSizePolicy.widthRange.lowerBound, height: 0)
        contentMaxSize = NSSize(width: PanelSizePolicy.widthRange.upperBound, height: CGFloat.greatestFiniteMagnitude)
        level = .normal
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        title = "AI秘书"
    }

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: PanelSizePolicy.clampedWidth(frameSize.width), height: frame.height)
    }

    public func windowWillStartLiveResize(_ notification: Notification) {
        isLiveResizing = true
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        isLiveResizing = false
        onLiveResizeEnded?(PanelSizePolicy.clampedWidth(contentRect(forFrameRect: frame).width))
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        onScreenChanged?()
    }

    func drag(with event: NSEvent) {
        onDrag?()
        performDrag(with: event)
    }
}
