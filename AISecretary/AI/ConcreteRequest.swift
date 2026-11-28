import Foundation

/// A generated interpretation with citations verified against selected OCR bodies.
/// Exact quotations establish provenance, not that the interpretation itself is true.
struct ConcreteRequest: Codable, Equatable {
    enum Status: String, Codable { case explicit, inferred, unclear, none }
    struct Evidence: Codable, Equatable {
        let messageID: UUID
        let quote: String
    }
    let status: Status
    let action: String?
    let expectedOutcome: String?
    let deadline: String?
    let evidence: [Evidence]
    let missingDetails: [String]

    var summary: String {
        switch status {
        case .explicit, .inferred: return action ?? "具体事项尚不明确"
        case .unclear: return "信息不足，还无法确定具体事项"
        case .none: return "这段话未提出具体任务"
        }
    }

    func isGrounded(in context: AIContext) -> Bool {
        func bounded(_ text: String, _ limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
        }
        guard evidence.count <= 5, missingDetails.count <= 5,
              missingDetails.allSatisfy({ bounded($0, 200) }),
              evidence.allSatisfy({ item in
                  bounded(item.quote, 600) && context.sourceMessageIDs.contains(item.messageID)
                      && context.messageText[item.messageID]?.contains(item.quote) == true
              }) else { return false }
        if let action, !bounded(action, 600) { return false }
        if let expectedOutcome, !bounded(expectedOutcome, 300) { return false }
        if let deadline {
            // Preserve the original relative/absolute wording; do not invent a resolved date.
            guard bounded(deadline, 100), evidence.contains(where: { $0.quote.contains(deadline) }) else { return false }
        }
        switch status {
        case .explicit, .inferred:
            return action != nil && evidence.contains { context.targetMessageIDs.contains($0.messageID) }
        case .unclear:
            return action == nil && expectedOutcome == nil && deadline == nil && !missingDetails.isEmpty
        case .none:
            return action == nil && expectedOutcome == nil && deadline == nil
                && evidence.contains { context.targetMessageIDs.contains($0.messageID) }
        }
    }

    static let schema: [String: Any] = [
        "type": "object", "properties": [
            "status": ["type": "string", "enum": ["explicit", "inferred", "unclear", "none"]],
            "action": ["type": ["string", "null"]],
            "expectedOutcome": ["type": ["string", "null"]],
            "deadline": ["type": ["string", "null"]],
            "evidence": ["type": "array", "maxItems": 5, "items": [
                "type": "object", "properties": ["messageID": ["type": "string"], "quote": ["type": "string"]],
                "required": ["messageID", "quote"], "additionalProperties": false]],
            "missingDetails": ["type": "array", "maxItems": 5, "items": ["type": "string"]]
        ],
        "required": ["status", "action", "expectedOutcome", "deadline", "evidence", "missingDetails"],
        "additionalProperties": false
    ]
}
