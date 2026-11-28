import Foundation
import CoreGraphics

struct RecognizedBlock: Codable, Equatable {
    let text: String
    let confidence: Float
    /// Vision normalized coordinates, origin at bottom left.
    let bounds: CGRect
}

struct WorkContext: Codable, Equatable {
    let app: String
    let bundleID: String
    let window: String
    let timestamp: Date
    let source: String
    let session: SessionDescriptor?
    var content: String
    var messages: [ChatMessage]
    let blocks: [RecognizedBlock]
    let metadataBlocks: [RecognizedBlock]
    let classifications: [VisibleMessageClassification]
    let cardPreviews: [VisibleCardPreview]
    let recognitionCoverage: SyncCoverage

    enum CodingKeys: String, CodingKey {
        case app, window, timestamp, source, session, content, messages, blocks, metadataBlocks
        case classifications, cardPreviews, recognitionCoverage
        case bundleID = "bundle_id"
    }

    init(target: WindowCaptureTarget, capturedAt: Date, session: SessionDescriptor? = nil,
         messages: [ChatMessage] = [], blocks: [RecognizedBlock],
         metadataBlocks: [RecognizedBlock] = [],
         classifications: [VisibleMessageClassification] = [],
         cardPreviews: [VisibleCardPreview] = [], recognitionCoverage: SyncCoverage = .partial) {
        app = target.appName
        bundleID = target.bundleID
        window = target.title
        timestamp = capturedAt
        source = "window_ocr"
        self.session = session
        self.messages = messages
        self.blocks = Self.normalizedBlocks(blocks)
        self.metadataBlocks = Self.normalizedBlocks(metadataBlocks)
        self.classifications = classifications
        self.cardPreviews = cardPreviews
        self.recognitionCoverage = recognitionCoverage
        content = Self.composedContent(messages: messages, blocks: self.blocks, cardPreviews: cardPreviews)
    }

    static func composedContent(messages: [ChatMessage], blocks: [RecognizedBlock],
                                cardPreviews: [VisibleCardPreview]) -> String {
        let body = messages.isEmpty ? blocks.map(\.text) : messages.map(\.content)
        return (body + cardPreviews.map(\.text)).joined(separator: "\n")
    }

    static func normalizedBlocks(_ blocks: [RecognizedBlock]) -> [RecognizedBlock] {
        normalizedBlockOrder(blocks).map(\.block)
    }

    static func normalizedBlockOrder(_ blocks: [RecognizedBlock]) -> [(index: Int, block: RecognizedBlock)] {
        blocks.enumerated()
            .filter { !$0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted {
                if $0.element.bounds.maxY != $1.element.bounds.maxY {
                    return $0.element.bounds.maxY > $1.element.bounds.maxY
                }
                if $0.element.bounds.minX != $1.element.bounds.minX {
                    return $0.element.bounds.minX < $1.element.bounds.minX
                }
                return $0.offset < $1.offset
            }
            .map { (index: $0.offset, block: $0.element) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        app = try container.decode(String.self, forKey: .app)
        bundleID = try container.decode(String.self, forKey: .bundleID)
        window = try container.decode(String.self, forKey: .window)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        source = try container.decode(String.self, forKey: .source)
        session = try container.decodeIfPresent(SessionDescriptor.self, forKey: .session)
        content = try container.decode(String.self, forKey: .content)
        messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        blocks = try container.decode([RecognizedBlock].self, forKey: .blocks)
        metadataBlocks = try container.decodeIfPresent([RecognizedBlock].self, forKey: .metadataBlocks) ?? []
        classifications = try container.decodeIfPresent([VisibleMessageClassification].self, forKey: .classifications) ?? []
        cardPreviews = try container.decodeIfPresent([VisibleCardPreview].self, forKey: .cardPreviews) ?? []
        recognitionCoverage = try container.decodeIfPresent(SyncCoverage.self, forKey: .recognitionCoverage) ?? .partial
    }

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
