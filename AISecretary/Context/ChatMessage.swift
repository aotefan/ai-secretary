import Foundation

enum MessageDirection: String, Codable, Equatable {
    case outgoing, incoming, unknown
}

enum MessageFieldConfidence: String, Codable, Equatable {
    case confirmed, inferred
}

enum MessageFieldSource: String, Codable, Equatable {
    case ocr, layout, session, inherited, captureTime, manual
}

struct MessageField: Codable, Equatable {
    var value: String
    var confidence: MessageFieldConfidence
    var source: MessageFieldSource

    var isUncertain: Bool { confidence == .inferred }
}

struct ChatMessage: Codable, Equatable, Identifiable {
    let id: UUID
    var sender: MessageField
    var time: MessageField
    var content: String
    let direction: MessageDirection
    let sourceBlockIndexes: [Int]
}

enum EditableMessageField {
    case sender, time, content
}
