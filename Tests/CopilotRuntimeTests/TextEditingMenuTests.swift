import AppKit
import XCTest
@testable import CopilotRuntime

final class TextEditingMenuTests: XCTestCase {
    @MainActor
    func testAccessoryAppInstallsStandardPasteShortcutForFocusedSecureField() throws {
        let application = NSApplication.shared
        let previous = application.mainMenu
        defer { application.mainMenu = previous }

        TextEditingMenu.install(on: application)

        let edit = try XCTUnwrap(application.mainMenu?.items.first { $0.title == "编辑" }?.submenu)
        let paste = try XCTUnwrap(edit.items.first { $0.action == #selector(NSText.paste(_:)) })
        XCTAssertEqual(paste.keyEquivalent, "v")
        XCTAssertEqual(paste.keyEquivalentModifierMask, .command)
        XCTAssertNil(paste.target, "粘贴应由当前输入框处理")
    }
}
