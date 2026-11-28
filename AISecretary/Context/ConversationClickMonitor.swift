import AppKit

enum ConversationClickRegion {
    static func contains(_ point: CGPoint, windowFrame: CGRect,
                         sidebarFraction: CGFloat = 0.30) -> Bool {
        guard windowFrame.width > 0, windowFrame.height > 0,
              windowFrame.contains(point) else { return false }
        return point.x < windowFrame.minX + windowFrame.width * sidebarFraction
    }
}

enum ConversationScrollRegion {
    static func contains(_ point: CGPoint, windowFrame: CGRect) -> Bool {
        guard windowFrame.width > 0, windowFrame.height > 0, windowFrame.contains(point) else { return false }
        let x = (point.x - windowFrame.minX) / windowFrame.width
        let y = (point.y - windowFrame.minY) / windowFrame.height
        return x >= 0.30 && ((y >= 0.12 && y <= 0.85)
            || (x >= 0.96 && y >= 0.04 && y <= 0.96))
    }
}

struct ConversationDragTracker {
    private var start: CGPoint?
    private var dragged = false

    mutating func began(_ point: CGPoint) { start = point; dragged = false }

    mutating func moved(_ point: CGPoint) {
        guard let start else { return }
        dragged = dragged || hypot(point.x - start.x, point.y - start.y) >= 8
    }

    mutating func ended(_ point: CGPoint) -> CGPoint? {
        defer { start = nil; dragged = false }
        return dragged ? point : nil
    }
}

protocol ConversationClickMonitoring: AnyObject {
    func start(clickHandler: @escaping (CGPoint) -> Void,
               scrollHandler: @escaping (CGPoint, VisiblePageDirection) -> Void)
    func stop()
}

final class ConversationClickMonitor: ConversationClickMonitoring {
    private var clickToken: Any?
    private var scrollToken: Any?
    private var dragToken: Any?
    private var releaseToken: Any?
    private var dragTracker = ConversationDragTracker()

    func start(clickHandler: @escaping (CGPoint) -> Void,
               scrollHandler: @escaping (CGPoint, VisiblePageDirection) -> Void) {
        stop()
        clickToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let point = event.cgEvent?.location else { return }
            self?.dragTracker.began(point)
            clickHandler(point)
        }
        scrollToken = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { event in
            guard let point = event.cgEvent?.location else { return }
            scrollHandler(point, event.scrollingDeltaY > 0 ? .older : event.scrollingDeltaY < 0 ? .newer : .unknown)
        }
        dragToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let point = event.cgEvent?.location else { return }
            self?.dragTracker.moved(point)
        }
        releaseToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let point = event.cgEvent?.location,
                  let release = self?.dragTracker.ended(point) else { return }
            scrollHandler(release, .unknown)
        }
    }

    func stop() {
        if let clickToken { NSEvent.removeMonitor(clickToken) }
        if let scrollToken { NSEvent.removeMonitor(scrollToken) }
        if let dragToken { NSEvent.removeMonitor(dragToken) }
        if let releaseToken { NSEvent.removeMonitor(releaseToken) }
        clickToken = nil
        scrollToken = nil
        dragToken = nil
        releaseToken = nil
        dragTracker = ConversationDragTracker()
    }

    deinit { stop() }
}
