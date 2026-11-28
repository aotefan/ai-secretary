import XCTest
@testable import CopilotRuntime

final class MediaBenchmarkSourceTests: XCTestCase {
    func testSourceStreamsConfirmedCropsAndOnlyUpdatesSuggestions() throws {
        let (repository, source) = try fixture()
        let original = try repository.mediaSamples()
        var ids: [UUID] = []
        try source.forEachConfirmedSample { item, data in
            ids.append(item.id)
            XCTAssertEqual(item.truth, "link_card")
            XCTAssertEqual(data, original[0].pngData)
            return ("image", "synthetic-model")
        }
        XCTAssertEqual(ids, original.map(\.id))
        let updated = try XCTUnwrap(repository.mediaSamples().first)
        XCTAssertEqual(updated.kind, original[0].kind)
        XCTAssertEqual(updated.pngData, original[0].pngData)
        XCTAssertEqual(updated.confirmedAt, original[0].confirmedAt)
        XCTAssertEqual(updated.suggestionKind, .image)
        XCTAssertEqual(updated.suggestionModel, "synthetic-model")
        XCTAssertNil(updated.suggestionConfidence)
        XCTAssertEqual(MediaBenchmarkItem.labels, MessageKind.allCases.map(\.rawValue))
    }

    func testMalformedAndLegacyPredictionsBecomeUnknownButThrownRuntimeFailureDoesNotWrite() throws {
        let (repository, source) = try fixture()
        enum Failure: Error { case runtime }
        XCTAssertThrowsError(try source.forEachConfirmedSample { _, _ in throw Failure.runtime })
        XCTAssertNil(try repository.mediaSamples()[0].suggestionKind)
        for bad in ["text", "unknownMedia", "invalid"] {
            try source.forEachConfirmedSample { _, _ in (bad, "synthetic-model") }
            XCTAssertEqual(try repository.mediaSamples()[0].suggestionKind, .unknown)
            XCTAssertEqual(try repository.mediaSamples()[0].kind, .linkCard)
        }
        XCTAssertThrowsError(try source.forEachConfirmedSample { _, _ in ("image", "") })
        XCTAssertEqual(try repository.mediaSamples()[0].suggestionKind, .unknown)
    }

    func testEmptySourceDoesNotInvokeClassifier() throws {
        let (repository, source) = try fixture()
        try repository.deleteAllMediaSamples()
        try source.forEachConfirmedSample { _, _ in
            XCTFail("empty source invoked classifier")
            return ("image", "synthetic-model")
        }
    }

    private func fixture() throws -> (ArchiveRepository, MediaBenchmarkSource) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 42, count: 32))
        let repository = try ArchiveRepository(store: store)
        try repository.saveMediaSample(ConfirmedMediaSample(id: UUID(), kind: .linkCard,
            pngData: Data("synthetic crop".utf8), cropBounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            capturedAt: Date(timeIntervalSince1970: 1000), confirmedAt: Date(timeIntervalSince1970: 2000),
            source: .humanConfirmed, suggestionModel: nil, suggestionKind: nil, suggestionConfidence: nil))
        return (repository, MediaBenchmarkSource(repository: repository))
    }
}
