import Foundation

enum LayoutCalibrationError: Error, Equatable {
    case corrupted, writeFailed
}

final class LayoutCalibrationStore {
    let fileURL: URL

    init(fileURL: URL = LayoutCalibrationStore.defaultURL()) {
        self.fileURL = fileURL
    }

    func layout(for bundleID: String) throws -> ChatLayout? {
        try load()[bundleID]
    }

    func save(_ layout: ChatLayout, for bundleID: String) throws {
        guard layout.isValid else { throw LayoutCalibrationError.writeFailed }
        var layouts = try load()
        layouts[bundleID] = layout
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(layouts).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch let error as LayoutCalibrationError {
            throw error
        } catch {
            throw LayoutCalibrationError.writeFailed
        }
    }

    private func load() throws -> [String: ChatLayout] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        do {
            return try JSONDecoder().decode([String: ChatLayout].self, from: Data(contentsOf: fileURL))
        } catch {
            throw LayoutCalibrationError.corrupted
        }
    }

    private static func defaultURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return root.appendingPathComponent("AI秘书", isDirectory: true)
            .appendingPathComponent("layout-calibrations.json")
    }
}
