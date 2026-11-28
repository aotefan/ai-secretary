import XCTest
@testable import CopilotRuntime

final class LayoutCalibrationStoreTests: XCTestCase {
    func testSavesOnlyNormalizedLayoutAndReloadsItByBundleID() throws {
        let fixture = try CalibrationFixture()
        try fixture.store.save(.manualSuggestion, for: "com.tencent.xinWeChat")

        let reloaded = LayoutCalibrationStore(fileURL: fixture.url)
        XCTAssertEqual(try reloaded.layout(for: "com.tencent.xinWeChat"), .manualSuggestion)
        let json = try String(contentsOf: fixture.url, encoding: .utf8)
        XCTAssertFalse(json.contains("content"))
        XCTAssertFalse(json.contains("image"))
    }

    func testCorruptCalibrationFileIsPreserved() throws {
        let fixture = try CalibrationFixture(contents: Data("broken".utf8))

        XCTAssertThrowsError(try fixture.store.save(.manualSuggestion, for: "com.tencent.xinWeChat")) {
            XCTAssertEqual($0 as? LayoutCalibrationError, .corrupted)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.url), Data("broken".utf8))
    }
}

private struct CalibrationFixture {
    let url: URL
    let store: LayoutCalibrationStore

    init(contents: Data? = nil) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("layouts.json")
        if let contents { try contents.write(to: url) }
        store = LayoutCalibrationStore(fileURL: url)
    }
}
