import Foundation

enum SessionRegistryError: Error, Equatable {
    case corrupted, missingRecord, invalidName, writeFailed
}

struct SessionRecord: Codable, Equatable {
    let localSessionID: UUID
    var type: SessionType
    var displayName: String
    var aliases: [String]
    var externalID: String?
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case type, aliases
        case localSessionID = "local_session_id"
        case displayName = "display_name"
        case externalID = "external_id"
        case updatedAt = "updated_at"
    }
}

final class SessionRegistry {
    let fileURL: URL

    init(fileURL: URL = SessionRegistry.defaultURL()) {
        self.fileURL = fileURL
    }

    func records() throws -> [SessionRecord] { try load() }

    func matches(displayName: String, type: SessionType) throws -> [SessionRecord] {
        let name = normalized(displayName)
        return try load().filter { record in
            let typeMatches = type == .unknown || record.type == type
            return typeMatches && (record.displayName == name || record.aliases.contains(name))
        }
    }

    func create(displayName: String, type: SessionType, externalID: String?, now: Date = Date()) throws -> SessionRecord {
        let name = normalized(displayName)
        guard !name.isEmpty else { throw SessionRegistryError.invalidName }
        var all = try load()
        let record = SessionRecord(localSessionID: UUID(), type: type, displayName: name, aliases: [],
                                   externalID: normalizedOptional(externalID), updatedAt: now)
        all.append(record)
        try save(all)
        return record
    }

    func bindAlias(recordID: UUID, displayName: String, externalID: String?,
                   now: Date = Date()) throws -> SessionRecord {
        let name = normalized(displayName)
        guard !name.isEmpty else { throw SessionRegistryError.invalidName }
        var all = try load()
        guard let index = all.firstIndex(where: { $0.localSessionID == recordID }) else {
            throw SessionRegistryError.missingRecord
        }
        if all[index].displayName != name && !all[index].aliases.contains(all[index].displayName) {
            all[index].aliases.append(all[index].displayName)
        }
        all[index].displayName = name
        all[index].externalID = normalizedOptional(externalID)
        all[index].updatedAt = now
        try save(all)
        return all[index]
    }

    func promoteClippedGroup(recordID: UUID, rawTitle: String, displayName: String,
                             now: Date = Date()) throws -> SessionRecord {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.localSessionID == recordID }),
              all[index].type == .unknown,
              all[index].displayName == normalized(rawTitle),
              !normalized(displayName).isEmpty else { throw SessionRegistryError.missingRecord }
        all[index].type = .group
        all[index].aliases.append(all[index].displayName)
        all[index].displayName = normalized(displayName)
        all[index].updatedAt = now
        try save(all)
        return all[index]
    }

    private func load() throws -> [SessionRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([SessionRecord].self, from: data)
        } catch {
            throw SessionRegistryError.corrupted
        }
    }

    private func save(_ records: [SessionRecord]) throws {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(records).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch let error as SessionRegistryError {
            throw error
        } catch {
            throw SessionRegistryError.writeFailed
        }
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = normalized(value)
        return result.isEmpty ? nil : result
    }

    private static func defaultURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return root.appendingPathComponent("AI秘书", isDirectory: true).appendingPathComponent("sessions.json")
    }
}
