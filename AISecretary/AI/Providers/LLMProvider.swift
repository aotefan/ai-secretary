import Foundation

protocol LLMProvider {
    func suggest(context: AIContext, decision: JevDecision?) async throws -> ReplySuggestion
}

struct ReplySuggestion: Codable, Equatable {
    let draft: String
    let strategy: String
    let usedJev: Bool
    let modelID: String
    let sourceMessageIDs: [UUID]
    let createdAt: Date
    var candidates: [ReplyCandidate]? = nil
    var concreteRequest: ConcreteRequest? = nil

    var displayedCandidates: [ReplyCandidate] {
        candidates ?? [ReplyCandidate(id: "legacy", text: draft, strategy: strategy)]
    }
}

struct ReplyCandidate: Codable, Equatable, Identifiable {
    let id: String
    let text: String
    let strategy: String
    var rankingProbability: Double? = nil
}

enum CodexProviderError: Error, Equatable, LocalizedError {
    case blockedContext, malformedResponse

    var errorDescription: String? {
        switch self {
        case .blockedContext: return "所选上下文不可发送，请重新选择。"
        case .malformedResponse: return "Codex 未返回完整有效的回复参考，未保存草稿。"
        }
    }
}
