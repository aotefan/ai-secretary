import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class MediaSampleRepositoryTests: XCTestCase {
    private let key = Data(repeating: 0x2a, count: 32)

    func testConfirmedCropSurvivesEncryptedReopenAndIsAbsentFromFileBytes() throws {
        let url = try archiveURL()
        let sample = fixture(kind: .linkCard, png: Data("private crop\0bytes".utf8))
        let store = try ArchiveStore(url: url, key: key)
        try ArchiveRepository(store: store).saveMediaSample(sample)
        store.close()

        XCTAssertNil(try Data(contentsOf: url).range(of: sample.pngData))
        let reopened = try ArchiveStore(url: url, key: key)
        XCTAssertEqual(try ArchiveRepository(store: reopened).mediaSamples(), [sample])
    }

    func testUnknownHumanLabelIsAValidRejectionSample() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let sample = fixture(kind: .unknown)
        try repository.saveMediaSample(sample)
        let restored = try XCTUnwrap(repository.mediaSamples().first)
        XCTAssertEqual(restored.id, sample.id)
        XCTAssertEqual(restored.kind, sample.kind)
        XCTAssertEqual(restored.pngData, sample.pngData)
        XCTAssertEqual(restored.source, sample.source)
        XCTAssertEqual(restored.suggestionModel, sample.suggestionModel)
        XCTAssertEqual(restored.suggestionKind, sample.suggestionKind)
    }

    func testGPTTeacherLabelAndProvenanceRoundTripEncryptedWithoutClaimingHumanConfirmation() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let sample = ConfirmedMediaSample(id: UUID(), kind: .quotedMessage, pngData: Data("crop".utf8),
            cropBounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), capturedAt: Date(),
            confirmedAt: Date(), source: .gptTeacher, suggestionModel: "gpt-6-luna",
            suggestionKind: .quotedMessage, suggestionConfidence: nil)
        try repository.saveMediaSample(sample)
        let restored = try XCTUnwrap(repository.mediaSamples().first)
        XCTAssertEqual(restored.id, sample.id)
        XCTAssertEqual(restored.kind, sample.kind)
        XCTAssertEqual(restored.pngData, sample.pngData)
        XCTAssertEqual(restored.source, sample.source)
        XCTAssertEqual(restored.suggestionModel, sample.suggestionModel)
        XCTAssertEqual(restored.suggestionKind, sample.suggestionKind)
        XCTAssertEqual(try repository.mediaSampleSummaries().first?.labelSource, .gptTeacher)
        XCTAssertEqual(try repository.mediaSampleSummaries().first?.modelPrediction, .quotedMessage)
    }

    func testReviewChangesGroundTruthButPreservesGPTPredictionAndEncryptedCrop() throws {
        let repository = try ArchiveRepository(store: ArchiveStore(url: archiveURL(), key: key))
        let teacher = ConfirmedMediaSample(id: UUID(), kind: .quotedMessage, pngData: Data("crop".utf8),
            cropBounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), capturedAt: Date(timeIntervalSince1970: 100),
            confirmedAt: Date(timeIntervalSince1970: 200), source: .gptTeacher,
            suggestionModel: "gpt-6-luna", suggestionKind: .quotedMessage, suggestionConfidence: nil)
        try repository.saveMediaSample(teacher)
        XCTAssertEqual(try repository.mediaSample(id: teacher.id), teacher)

        try repository.confirmMediaSample(id: teacher.id, kind: .mergedChatRecord)
        let reviewed = try XCTUnwrap(repository.mediaSample(id: teacher.id))
        XCTAssertEqual(reviewed.kind, .mergedChatRecord)
        XCTAssertEqual(reviewed.source, .humanConfirmed)
        XCTAssertEqual(reviewed.suggestionModel, "gpt-6-luna")
        XCTAssertEqual(reviewed.suggestionKind, .quotedMessage)
        XCTAssertEqual(reviewed.pngData, teacher.pngData)
        XCTAssertEqual(reviewed.cropBounds, teacher.cropBounds)
        XCTAssertEqual(try repository.mediaSampleSummaries().first?.labelSource, .humanConfirmed)
        XCTAssertThrowsError(try repository.confirmMediaSample(id: teacher.id, kind: .image))
        XCTAssertThrowsError(try repository.confirmMediaSample(id: UUID(), kind: .image))
    }

    func testUnknownGPTPredictionCanBeCorrectedWhileUnknownRemainsRecorded() throws {
        let repository = try ArchiveRepository(store: ArchiveStore(url: archiveURL(), key: key))
        let teacher = ConfirmedMediaSample(id: UUID(), kind: .unknown, pngData: Data("crop".utf8),
            cropBounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), capturedAt: Date(),
            confirmedAt: Date(), source: .gptTeacher, suggestionModel: "gpt-6-luna",
            suggestionKind: .unknown, suggestionConfidence: nil)
        try repository.saveMediaSample(teacher)
        try repository.confirmMediaSample(id: teacher.id, kind: .textMessage)
        let reviewed = try XCTUnwrap(repository.mediaSample(id: teacher.id))
        XCTAssertEqual(reviewed.kind, .textMessage)
        XCTAssertEqual(reviewed.suggestionKind, .unknown)
    }

    func testCompositeCategoriesRoundTripAsHumanConfirmedSamples() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let kinds = try ["merged_chat_record", "quoted_message"].map {
            try XCTUnwrap(MessageKind(rawValue: $0))
        }
        let samples = kinds.map { fixture(kind: $0) }
        for sample in samples { try repository.saveMediaSample(sample) }

        XCTAssertEqual(try repository.mediaSamples(), samples)
        XCTAssertEqual(try repository.mediaSampleSummaries().map(\.kind), kinds)
    }

    func testMetadataListingReturnsOnlySummaryFields() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let first = fixture(kind: .image, png: Data(repeating: 0x41, count: 1024 * 1024))
        let second = fixture(kind: .voice, png: Data(repeating: 0x42, count: 1024 * 1024))
        try repository.saveMediaSample(first)
        try repository.saveMediaSample(second)

        XCTAssertEqual(try repository.mediaSampleSummaries(), [
            MediaSampleSummary(id: first.id, kind: first.kind, confirmedAt: first.confirmedAt),
            MediaSampleSummary(id: second.id, kind: second.kind, confirmedAt: second.confirmedAt)
        ])
    }

    func testInvalidCropSourceBoundsSizeAndDuplicateIDAreRejectedWithoutChangingSavedSample() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let valid = fixture()
        try repository.saveMediaSample(valid)
        let invalid = [
            fixture(png: Data()),
            fixture(bounds: CGRect(x: 0.8, y: 0, width: 0.3, height: 0.5)),
            fixture(bounds: CGRect(x: 0, y: 0, width: 0, height: 0.5)),
            fixture(bounds: CGRect(x: .nan, y: 0, width: 0.5, height: 0.5)),
            fixture(source: .offlineVLM),
            fixture(png: Data(repeating: 0x41, count: 8 * 1024 * 1024 + 1)),
            fixture(id: valid.id)
        ]
        for sample in invalid {
            XCTAssertThrowsError(try repository.saveMediaSample(sample))
            XCTAssertEqual(try repository.mediaSamples(), [valid])
        }
    }

    func testSuggestionChangesOnlyPredictionMetadataAndRequiresOfflineVLM() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let sample = fixture(kind: .unknown)
        try repository.saveMediaSample(sample)
        XCTAssertThrowsError(try repository.recordMediaSampleSuggestion(id: sample.id, model: "model-1", kind: .image,
            confidence: 0.9, source: .coreML))
        XCTAssertEqual(try repository.mediaSamples(), [sample])

        try repository.recordMediaSampleSuggestion(id: sample.id, model: "model-1", kind: .image,
            confidence: 0.9, source: .offlineVLM)
        let updated = try XCTUnwrap(repository.mediaSamples().first)
        XCTAssertEqual(updated.id, sample.id)
        XCTAssertEqual(updated.kind, .unknown)
        XCTAssertEqual(updated.pngData, sample.pngData)
        XCTAssertEqual(updated.cropBounds, sample.cropBounds)
        XCTAssertEqual(updated.suggestionModel, "model-1")
        XCTAssertEqual(updated.suggestionKind, .image)
        XCTAssertEqual(updated.suggestionConfidence, 0.9)
        XCTAssertThrowsError(try repository.recordMediaSampleSuggestion(id: UUID(), model: "model-1", kind: .image,
            confidence: 0.9, source: .offlineVLM))
    }

    func testSingleAndAllDeletionRemoveSamplesWithoutDeletingMessages() throws {
        let store = try ArchiveStore(url: archiveURL(), key: key)
        let repository = try ArchiveRepository(store: store)
        let message = syncPage(["retain message"]).messages[0]
        _ = try repository.insertPage([message], sessionID: message.sessionID, syncID: UUID())
        let first = fixture(), second = fixture()
        try repository.saveMediaSample(first)
        try repository.saveMediaSample(second)

        try repository.deleteMediaSample(first.id)
        XCTAssertEqual(try repository.mediaSamples().map(\.id), [second.id])
        XCTAssertEqual(try repository.message(id: message.id), message)
        try repository.deleteAllMediaSamples()
        XCTAssertEqual(try repository.mediaSamples(), [])
        XCTAssertEqual(try repository.message(id: message.id), message)
    }

    private func fixture(id: UUID = UUID(), kind: MessageKind = .image,
                         png: Data = Data("crop fixture".utf8),
                         bounds: CGRect = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
                         source: ClassificationSource = .humanConfirmed) -> ConfirmedMediaSample {
        ConfirmedMediaSample(id: id, kind: kind, pngData: png, cropBounds: bounds,
                             capturedAt: Date(timeIntervalSince1970: 1000),
                             confirmedAt: Date(timeIntervalSince1970: 2000), source: source,
                             suggestionModel: nil, suggestionKind: nil, suggestionConfidence: nil)
    }

    private func archiveURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("archive.sqlite")
    }
}
