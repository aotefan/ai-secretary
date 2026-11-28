import CoreGraphics
import Foundation
import ScreenCaptureKit
import AppKit

struct CapturedWindow {
    let image: CGImage
    let timestamp: Date
}

enum ScreenProvider {
    static func capture(_ target: WindowCaptureTarget) async throws -> CapturedWindow {
        guard CGPreflightScreenCaptureAccess() else { throw ContextFailure.permission }
        try Task.checkCancellation()
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        catch { throw CGPreflightScreenCaptureAccess() ? ContextFailure.capture : .permission }
        try Task.checkCancellation()
        let candidates = content.windows.filter { $0.windowLayer == 0 }.compactMap { window -> CaptureCandidate? in
            guard let owner = window.owningApplication else { return nil }
            return CaptureCandidate(id: window.windowID, pid: owner.processID, title: window.title, frame: window.frame)
        }
        let id = try WindowMatcher.match(target: target, candidates: candidates)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw ContextFailure.noWindow }
        let isFrontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid }
        guard isFrontmost else { throw ContextFailure.noWindow }
        try Task.checkCancellation()
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale), 4096 / max(window.frame.width, window.frame.height))
        configuration.width = max(1, Int((window.frame.width * scale).rounded()))
        configuration.height = max(1, Int((window.frame.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true
        if #available(macOS 14.2, *) { configuration.includeChildWindows = false }
        let timestamp = Date()
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            try Task.checkCancellation()
            return CapturedWindow(image: image, timestamp: timestamp)
        } catch is CancellationError { throw CancellationError() }
        catch { throw CGPreflightScreenCaptureAccess() ? ContextFailure.capture : .permission }
    }
}
