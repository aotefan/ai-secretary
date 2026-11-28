import Foundation

enum MessageKind: Codable, Equatable, CaseIterable {
    case textMessage, image, video, file, linkCard, map, miniProgram, sticker, voice, systemMessage
    case mergedChatRecord, quotedMessage, unknown

    init?(rawValue: String) {
        switch rawValue {
        case "text_message", "text": self = .textMessage
        case "image": self = .image
        case "video": self = .video
        case "file": self = .file
        case "link_card", "link": self = .linkCard
        case "map": self = .map
        case "mini_program": self = .miniProgram
        case "sticker": self = .sticker
        case "voice": self = .voice
        case "system_message": self = .systemMessage
        case "merged_chat_record": self = .mergedChatRecord
        case "quoted_message": self = .quotedMessage
        case "unknown", "unknownMedia": self = .unknown
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .textMessage: "text_message"
        case .image: "image"
        case .video: "video"
        case .file: "file"
        case .linkCard: "link_card"
        case .map: "map"
        case .miniProgram: "mini_program"
        case .sticker: "sticker"
        case .voice: "voice"
        case .systemMessage: "system_message"
        case .mergedChatRecord: "merged_chat_record"
        case .quotedMessage: "quoted_message"
        case .unknown: "unknown"
        }
    }

    var allowsTextBody: Bool { self == .textMessage }

    var displayLabel: String {
        switch self {
        case .textMessage: "正文"
        case .image: "图片"
        case .video: "视频"
        case .file: "文件"
        case .linkCard: "链接卡片"
        case .map: "地图"
        case .miniProgram: "小程序"
        case .sticker: "表情"
        case .voice: "语音"
        case .systemMessage: "系统消息"
        case .mergedChatRecord: "合并聊天记录"
        case .quotedMessage: "引用消息"
        case .unknown: "未知"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let kind = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown message kind")
        }
        self = kind
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum MessageDedupeState: String, Codable, Equatable {
    case unresolved, confirmed
}

struct ArchivedMessage: Codable, Equatable, Identifiable {
    let id: UUID
    let sessionID: UUID
    let direction: MessageDirection
    let senderRaw: String
    var senderCorrection: String?
    let timeRaw: String
    let timeOCRConfirmed: Bool
    var timeCorrection: String?
    var timeResolvedAt: Date?
    let capturedAt: Date
    let contentRaw: String
    let kind: MessageKind
    let sourcePage: Int
    let sourceBlockIndexes: [Int]
    var dedupeState: MessageDedupeState
    let firstSeenAt: Date
    var lastSeenAt: Date
    let senderConfidence: MessageFieldConfidence
    let senderSource: MessageFieldSource
    let timeSource: MessageFieldSource
}
