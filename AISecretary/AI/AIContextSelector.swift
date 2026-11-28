import Foundation

struct ConversationBackground: Equatable, Hashable {
    let relationship: String
    let facts: String
    let goal: String

    init(relationship: String = "", facts: String = "", goal: String = "") {
        self.relationship = String(relationship.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.facts = String(facts.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        self.goal = String(goal.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }
    var isEmpty: Bool { relationship.isEmpty && facts.isEmpty && goal.isEmpty }
}

struct AIContext: Equatable {
    let sessionID: UUID
    let targetRoundID: UUID
    let sourceMessageIDs: [UUID]
    let sourceFingerprints: [UUID: String]
    let text: String
    let wasTruncated: Bool
    let coverage: SyncCoverage
    let blockedReason: String?
    // Exact selected text bodies, used locally to verify model-provided evidence.
    var messageText: [UUID: String] = [:]
    var targetMessageIDs: Set<UUID> = []
    var background: ConversationBackground? = nil
    var recencyWeights: [UUID: Double] = [:]
    var archiveMessageCount = 0
    var requestState: [String: Any] {
        var state: [String: Any] = ["selectedText": text, "targetRoundID": targetRoundID.uuidString]
        state["recencyPolicy"] = "优先依据本轮与较新的消息判断；旧消息用于理解指代与背景，后续明确修改或取消优先于旧要求。权重是上下文优先级，不是判断正确率。时间未确认时只依据归档先后，不把采集时间当发送时间。"
        state["recencyWeights"] = Dictionary(uniqueKeysWithValues: recencyWeights.map { ($0.key.uuidString, $0.value) })
        if let background, !background.isEmpty {
            state["background"] = ["relationship": background.relationship, "facts": background.facts,
                                   "goal": background.goal, "source": "user supplied, unverified"]
        }
        return state
    }
    var canRequest: Bool { blockedReason == nil && !sourceMessageIDs.isEmpty }
}

enum AIArchiveHistory {
    /// Use persisted identity links, never fuzzy text matching or capture dates, to place the page.
    static func prior(stored: [ArchivedMessage], current: [ArchivedMessage],
                      archiveIDs: [UUID: UUID], sessionID: UUID) -> [ArchivedMessage] {
        let sameSession = stored.filter { $0.sessionID == sessionID }
        let anchors = Set(current.filter { $0.sessionID == sessionID }.map { archiveIDs[$0.id] ?? $0.id })
        guard let first = sameSession.firstIndex(where: { anchors.contains($0.id) }) else { return [] }
        return Array(sameSession.prefix(first))
    }
}

enum AIContextSelector {
    static func select(target: SpeakingRound, history: [SpeakingRound], messages: [ArchivedMessage],
                       maxCharacters: Int, coverage: SyncCoverage = .partial, background: ConversationBackground? = nil,
                       archiveHistory: [ArchivedMessage] = []) -> AIContext {
        func blocked(_ reason: String) -> AIContext {
            AIContext(sessionID: target.sessionID, targetRoundID: target.id, sourceMessageIDs: [],
                      sourceFingerprints: [:], text: "", wasTruncated: false, coverage: coverage, blockedReason: reason)
        }
        let archived = messages.filter { $0.sessionID == target.sessionID }
        let rounds = SpeakingRoundBuilder.build(archived)
        guard let targetIndex = rounds.firstIndex(of: target) else {
            return blocked("目标轮次已变化或归档不完整，需重新选择")
        }
        let currentIDs = Set(archived.map(\.id))
        let priorArchive = archiveHistory.filter { $0.sessionID == target.sessionID && !currentIDs.contains($0.id) }
        let archiveRounds = SpeakingRoundBuilder.build(priorArchive)
        let allMessages = priorArchive + archived
        let allRounds = archiveRounds + rounds
        let archiveIDs = Set(priorArchive.map(\.id))
        let header = coverage == .partial || !priorArchive.isEmpty ? "上下文可能不完整（部分同步）" : "同步范围完整"
        let targetIDs = Set(target.messageIDs)
        let targetMessages = archived.filter { targetIDs.contains($0.id) }
        var formatted: [UUID: String] = [:]
        func text(_ selected: [ArchivedMessage]) -> String {
            let ids = Set(selected.map(\.id))
            let needsReview = allRounds.contains { $0.needsReview && !ids.isDisjoint(with: $0.messageIDs) }
            let reviewLabel = needsReview ? "；轮次需核对（人物、时间或边界不确定）" : ""
            return ([header + reviewLabel] + selected.map { message in
                if let existing = formatted[message.id] { return existing }
                let source = archiveIDs.contains(message.id) ? "同会话归档" : "当前分析范围"
                let value = "来源：\(source)\n" + format(message)
                formatted[message.id] = value
                return value
            }).joined(separator: "\n")
        }
        guard text(targetMessages).count <= maxCharacters else {
            return blocked("本轮过长，需人工缩小范围")
        }
        // Only caller-selected, still-current prior rounds may contribute history.
        let candidates = archiveRounds + Array(rounds.prefix(targetIndex)).filter { history.contains($0) }
        let originalCount = candidates.count
        var prior: [SpeakingRound] = []
        var selected = targetMessages
        var output = text(selected)
        var ids = targetIDs
        // Grow from the newest end; never repeatedly format the entire archive while trimming.
        for round in candidates.reversed() {
            let nextIDs = ids.union(round.messageIDs)
            let nextMessages = allMessages.filter { nextIDs.contains($0.id) }
            let nextText = text(nextMessages)
            guard nextText.count <= maxCharacters else { break }
            prior.insert(round, at: 0)
            ids = nextIDs; selected = nextMessages; output = nextText
        }
        return AIContext(sessionID: target.sessionID, targetRoundID: target.id,
                         sourceMessageIDs: selected.map(\.id),
                         sourceFingerprints: Dictionary(uniqueKeysWithValues: (prior + [target]).map { ($0.id, $0.fingerprint) }), text: output,
                         wasTruncated: prior.count < originalCount, coverage: coverage, blockedReason: nil,
                         messageText: Dictionary(uniqueKeysWithValues: selected.filter { $0.kind.allowsTextBody }.map { ($0.id, $0.contentRaw) }),
                         targetMessageIDs: targetIDs, background: background,
                         recencyWeights: weights(for: selected, targetIDs: targetIDs),
                         archiveMessageCount: selected.filter { archiveIDs.contains($0.id) }.count)
    }

    private static func weights(for messages: [ArchivedMessage], targetIDs: Set<UUID>) -> [UUID: Double] {
        func reliableDate(_ message: ArchivedMessage) -> Date? {
            guard message.timeCorrection == nil, message.timeOCRConfirmed, message.timeSource == .ocr else { return nil }
            return message.timeResolvedAt
        }
        let dates = messages.compactMap(reliableDate)
        // Mixed date/ordinal scores are incomparable and can make an older message win.
        // Use one policy for the entire selection; conflicting or incomplete dates fall back to order.
        let datesAreOrdered = zip(dates, dates.dropFirst()).allSatisfy { $0 <= $1 }
        let reference = dates.count == messages.count && datesAreOrdered ? dates.last : nil
        return Dictionary(uniqueKeysWithValues: messages.enumerated().map { index, message in
            let weight: Double
            if targetIDs.contains(message.id) { weight = 1 }
            else if let reference, let date = reliableDate(message) {
                let days = max(0, reference.timeIntervalSince(date) / 86400)
                weight = 0.99 * max(0.01, pow(0.5, days / 7))
            } else {
                weight = 1 / (1 + Double(messages.count - 1 - index) / 8)
            }
            return (message.id, weight)
        })
    }

    private static func format(_ message: ArchivedMessage) -> String {
        let speaker = SpeakingRoundBuilder.build([message])[0].speaker
        let senderLabel = speaker.map { "人物已确认：\($0)" } ?? "人物未确认：\(message.senderCorrection ?? message.senderRaw)"
        let correctedTime = message.timeCorrection?.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeConfirmed = correctedTime.map { !$0.isEmpty }
            ?? (message.timeOCRConfirmed && message.timeSource == .ocr && !message.timeRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let timeLabel = "时间\(timeConfirmed ? "已确认" : "未确认")：\(message.timeCorrection ?? message.timeRaw)"
        let body = message.kind.allowsTextBody ? message.contentRaw : "[\(message.kind.displayLabel)]"
        let dedupe = message.dedupeState == .unresolved ? "；重复状态未确认" : ""
        return "[\(message.id.uuidString)] \(message.direction.rawValue)；\(senderLabel)；\(timeLabel)\(dedupe)\n\(body)"
    }
}
