import XCTest
import AppKit
@testable import CopilotRuntime

final class FloatingPanelTests: XCTestCase {
    func testPanelDoesNotBecomeKeyOrMainAndUsesNonactivatingStyle() async {
        await MainActor.run {
            _ = NSApplication.shared
            let panel = FloatingPanel()
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.styleMask.contains(.resizable))
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
            panel.allowsTextInput = true
            XCTAssertTrue(panel.canBecomeKey)
            panel.allowsTextInput = false
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertEqual(panel.contentMinSize.width, 300)
            XCTAssertEqual(panel.contentMaxSize.width, 520)
            XCTAssertEqual(panel.level, .normal)
            XCTAssertFalse(panel.isOpaque)
        }
    }

    func testLiveResizeClampsWidthAndPreservesCurrentHeight() async {
        await MainActor.run {
            _ = NSApplication.shared
            let panel = FloatingPanel()
            let height = panel.frame.height
            XCTAssertTrue(panel.delegate === panel)
            XCTAssertEqual(panel.windowWillResize(panel, to: NSSize(width: 280, height: 600)),
                           NSSize(width: 300, height: height))
            XCTAssertEqual(panel.windowWillResize(panel, to: NSSize(width: 410, height: 600)),
                           NSSize(width: 410, height: height))
            XCTAssertEqual(panel.windowWillResize(panel, to: NSSize(width: 700, height: 600)),
                           NSSize(width: 520, height: height))
        }
    }

    func testLiveResizeReportsFinalWidthOnceButProgrammaticFrameDoesNot() async {
        await MainActor.run {
            _ = NSApplication.shared
            let panel = FloatingPanel()
            var widths: [CGFloat] = []
            panel.onLiveResizeEnded = { widths.append($0) }
            panel.setFrame(NSRect(x: 0, y: 0, width: 410, height: 320), display: false)
            XCTAssertTrue(widths.isEmpty)
            panel.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification,
                                                      object: panel))
            XCTAssertEqual(widths, [410])
        }
    }

    func testProgrammaticMovementDoesNotDetach() async {
        await MainActor.run {
            _ = NSApplication.shared
            let panel = FloatingPanel()
            var detached = false
            panel.onDrag = { detached = true }
            panel.setFrameOrigin(NSPoint(x: 123, y: 456))
            XCTAssertFalse(detached)
        }
    }

    func testOldSnapshotsAreRejectedAfterTargetChangeAndStop() {
        var gate = SnapshotGate()
        let first = gate.advance()
        XCTAssertTrue(gate.accepts(first))
        let second = gate.advance()
        XCTAssertFalse(gate.accepts(first))
        XCTAssertTrue(gate.accepts(second))
        _ = gate.advance()
        XCTAssertFalse(gate.accepts(second))
    }
}
