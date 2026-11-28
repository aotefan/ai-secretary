import CryptoKit
import Foundation

enum SpeakingRoundBuilder {
    /// Input is archive order, not observation time order. Original messages are never rewritten.
    static func build(_ messages: [ArchivedMessage]) -> [SpeakingRound] {
        var rounds: [SpeakingRound] = []
        var current: [ArchivedMessage] = []
        var lastReliableTime: ArchivedMessage?
        var needsReview = false

        for message in messages {
            let speaker = confirmedSpeaker(message)
            let time = reliableTimeLabel(message)
            var uncertainBoundary = false
            if let first = current.first {
                let sameSpeaker = speaker != nil && speaker == confirmedSpeaker(first)
                var split = first.sessionID != message.sessionID || first.direction != message.direction
                    || message.direction == .unknown || !sameSpeaker
                if !split, time != nil, let previous = lastReliableTime {
                    let boundary = timeBoundary(previous, message)
                    split = boundary.split
                    uncertainBoundary = boundary.uncertain
                }
                if split {
                    rounds.append(round(current, needsReview: needsReview || uncertainBoundary))
                    current = []
                    lastReliableTime = nil
                    needsReview = uncertainBoundary
                }
            }
            current.append(message)
            needsReview = needsReview || speaker == nil || message.direction == .unknown || time == nil
            if time != nil { lastReliableTime = message }
        }
        if !current.isEmpty { rounds.append(round(current, needsReview: needsReview)) }
        return rounds
    }

    private static func confirmedSpeaker(_ message: ArchivedMessage) -> String? {
        let value = (message.senderCorrection ?? message.senderRaw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != "未确定人物" else { return nil }
        if message.senderCorrection != nil { return value }
        guard message.senderConfidence == .confirmed else { return nil }
        guard message.senderSource == .ocr || message.senderSource == .manual
            || (message.senderSource == .layout && message.direction == .outgoing && value == "我") else { return nil }
        return value
    }

    private static func reliableTimeLabel(_ message: ArchivedMessage) -> String? {
        if let correction = message.timeCorrection {
            return correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : correction
        }
        guard message.timeOCRConfirmed, message.timeSource == .ocr,
              !message.timeRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return message.timeRaw
    }

    private static func timeBoundary(_ previous: ArchivedMessage, _ next: ArchivedMessage) -> (split: Bool, uncertain: Bool) {
        // A saved resolved date may predate a manual correction; corrected labels take precedence.
        if previous.timeCorrection == nil, next.timeCorrection == nil,
           let lhs = previous.timeResolvedAt, let rhs = next.timeResolvedAt {
            return (lhs != rhs, false)
        }
        // These are labels, not dates inferred from the capture timestamp.
        let lhs = reliableTimeLabel(previous)!, rhs = reliableTimeLabel(next)!
        let absolutePattern = #"^\d{4}[-年]\d{1,2}[-月]\d{1,2}"#
        let bothAbsolute = lhs.range(of: absolutePattern, options: .regularExpression) != nil
            && rhs.range(of: absolutePattern, options: .regularExpression) != nil
        // Relative / clock-only labels can only be compared within the same visible observation.
        guard bothAbsolute || previous.capturedAt == next.capturedAt else { return (true, true) }
        return (lhs != rhs, false)
    }

    private static func round(_ messages: [ArchivedMessage], needsReview: Bool) -> SpeakingRound {
        let first = messages[0]
        return SpeakingRound(id: first.id, sessionID: first.sessionID, messageIDs: messages.map(\.id),
                             direction: first.direction, speaker: confirmedSpeaker(first),
                             needsReview: needsReview, fingerprint: fingerprint(messages, needsReview: needsReview))
    }

    private static func fingerprint(_ messages: [ArchivedMessage], needsReview: Bool) -> String {
        var hash = SHA256()
        // Length-prefix each UTF-8 field and distinguish nil from an empty string.
        // This avoids delimiter collisions in arbitrary archived text without serializing observations.
        func append(_ value: String?) {
            guard let value else { hash.update(data: Data("n".utf8)); return }
            let bytes = Data(value.utf8)
            hash.update(data: Data("s\(bytes.count):".utf8))
            hash.update(data: bytes)
        }
        append("speaking-round-v1")
        append(String(needsReview))
        for message in messages {
            for field: String? in [
                message.id.uuidString, message.sessionID.uuidString, message.direction.rawValue,
                message.senderRaw, message.senderCorrection, message.senderConfidence.rawValue,
                message.senderSource.rawValue, message.timeRaw, message.timeCorrection,
                message.timeResolvedAt.map { String($0.timeIntervalSinceReferenceDate) },
                String(message.timeOCRConfirmed), message.timeSource.rawValue,
                message.contentRaw, message.kind.rawValue, message.dedupeState.rawValue
            ] { append(field) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
