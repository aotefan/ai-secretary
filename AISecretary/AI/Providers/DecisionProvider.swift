import Foundation

protocol DecisionProvider {
    func evaluate(context: AIContext, apiKey: String) async throws -> JevDecision
    func rank(context: AIContext, suggestion: ReplySuggestion, apiKey: String) async throws -> ReplySuggestion
}

extension DecisionProvider {
    // A replaceable provider may not offer ranking; absent probabilities mean unranked.
    func rank(context: AIContext, suggestion: ReplySuggestion, apiKey: String) async throws -> ReplySuggestion {
        suggestion
    }
}

enum JevIntent: String, Codable, CaseIterable {
    case request, inform, complaint, unclear
}

enum JevActionCategory: String, Codable, CaseIterable {
    case clarify, verify, acknowledge, none, unclear
}

struct JevChoiceAnswer: Codable, Equatable {
    let type: String
    let choice: String
    let probabilities: [String: Double]
    let confidence: Double
}

struct JevScoreAnswer: Codable, Equatable {
    let type: String
    let score: Double
    let legend: [String: String]
    let probabilities: [String: Double]
    let confidence: Double
}

struct JevNoulAnswer: Codable, Equatable {
    let type: String
    let noul: Double
}

struct JevTypedAnswers: Codable, Equatable {
    let intent: JevChoiceAnswer
    let importance: JevScoreAnswer
    let risk: JevScoreAnswer
    let actionCategory: JevChoiceAnswer
    let urgent: JevNoulAnswer
}

struct JevDecision: Codable, Equatable {
    let intent: JevIntent
    let importance: JevScoreAnswer
    let risk: JevScoreAnswer
    let actionCategory: JevActionCategory
    // A model-estimate label, never a measured accuracy or permission to act.
    let estimate: Bool
    let modelID: String
    let sourceMessageIDs: [UUID]
    let typedAnswers: JevTypedAnswers
    var conversation: JevConversationJudgment? = nil
    var questionVersion: Int? = 2
}

enum JevProviderError: Error, Equatable, LocalizedError {
    case blockedContext, missingCredential, malformedResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .blockedContext: return "所选上下文不可发送，请重新选择。"
        case .missingCredential: return "请先配置 Jev API Key。"
        case .malformedResponse: return "Jev 返回的判断格式无效，未生成分析。"
        case .http(let status): return "Jev 请求失败（HTTP \(status)），请检查配置或稍后重试。"
        }
    }
}

/// Optional for archives written before conversational judgment was introduced.
struct JevConversationJudgment: Codable, Equatable {
    let literal: JevNoulAnswer
    let intent: JevChoiceAnswer
    let risk: JevScoreAnswer
    let substantiveReply: JevNoulAnswer
    let nextAction: JevChoiceAnswer
    let needs: JevChoiceAnswer
    let tensionResolved: JevNoulAnswer
}
