import AXSwift

/// Tracks the set of notifications belonging to one focused window.
struct WindowSubscription {
    static let events: [AXNotification] = [.moved, .resized, .windowMiniaturized,
        .windowDeminiaturized, .uiElementDestroyed, .titleChanged]
    private(set) var element: UIElement?

    mutating func replace(with candidate: UIElement,
                          add: (AXNotification, UIElement) throws -> Void,
                          remove: (AXNotification, UIElement) -> Void) throws {
        guard candidate != element else { return }
        if let previous = element {
            for event in Self.events { remove(event, previous) }
        }
        element = nil
        do {
            for event in Self.events { try add(event, candidate) }
            element = candidate
        } catch {
            for event in Self.events { remove(event, candidate) }
            throw error
        }
    }
}
