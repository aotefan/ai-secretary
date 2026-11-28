import Foundation

public struct MediaBenchmarkItem: Equatable {
    public let id: UUID
    public let truth: String
    public static let labels = MessageKind.allCases.map(\.rawValue)
}

/// Developer-only archive boundary. No message, sender, session, or crop path is exposed.
public struct MediaBenchmarkSource {
    private let repository: ArchiveRepository?

    public init() { repository = nil }

    init(repository: ArchiveRepository) { self.repository = repository }

    public func forEachConfirmedSample(
        _ body: (MediaBenchmarkItem, Data) throws -> (prediction: String, modelID: String)
    ) throws {
        let repository: ArchiveRepository
        if let existing = self.repository {
            repository = existing
        } else {
            // An empty installation needs neither a new database nor a new Keychain key.
            guard FileManager.default.fileExists(atPath: ArchiveStore.defaultURL().path) else { return }
            let key = try ArchiveKeyStore().loadOrCreate()
            repository = try ArchiveRepository(store: ArchiveStore(key: key))
        }
        for id in try repository.mediaSampleIDs() {
            let crop = try repository.mediaSampleCrop(id: id)
            let result = try body(MediaBenchmarkItem(id: id, truth: crop.kind.rawValue), crop.png)
            let kind = MediaBenchmarkItem.labels.contains(result.prediction)
                ? MessageKind(rawValue: result.prediction)! : .unknown
            try repository.recordMediaSampleSuggestion(id: id, model: result.modelID, kind: kind,
                confidence: nil, source: .offlineVLM)
        }
    }
}
