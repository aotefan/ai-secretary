import Foundation
import CoreGraphics

enum ClassificationSource: String, Codable, Equatable {
    case offlineVLM, gptTeacher, gptVision, humanConfirmed, coreML, localLayout, unavailable
}

struct VisibleMessageClassification: Codable, Equatable, Identifiable {
    let id: UUID
    /// Normalized message-page coordinates, origin at bottom left.
    let bounds: CGRect
    let kind: MessageKind
    let confidence: Float?
    let source: ClassificationSource

    init(id: UUID = UUID(), bounds: CGRect, kind: MessageKind, confidence: Float?,
         source: ClassificationSource) {
        self.id = id
        self.bounds = bounds
        self.kind = kind
        self.confidence = confidence
        self.source = source
    }

    var authorizesTextOCR: Bool {
        kind == .textMessage && (source == .humanConfirmed || source == .coreML
            || source == .gptVision || source == .localLayout)
    }
}

struct MessagePageResult: Equatable {
    let textBlocks: [RecognizedBlock]
    let items: [VisibleMessageClassification]
    let coverage: SyncCoverage
    var metadataBlocks: [RecognizedBlock] = []
    var cardPreviews: [VisibleCardPreview] = []
}

struct VisibleCardPreview: Codable, Equatable {
    let regionID: UUID
    let text: String
}

typealias MessagePageProcessing = (CGImage) async throws -> MessagePageResult
