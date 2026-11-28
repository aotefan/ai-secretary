import Foundation

/// A visual recapture hint, never a database deletion rule. Short repeated replies
/// remain separate because their identity cannot be proved from OCR text alone.
enum VisibleMessageSimilarity {
    /// A repeated pair (or longer run) is a safer short-message anchor than a single equal reply.
    static func repeatedSequences(reference: [ArchivedMessage], observed: [ArchivedMessage]) -> [UUID: UUID] {
        repeatedSequences(reference: reference, observed: observed,
                          referenceText: reference.map { normalized($0.contentRaw) },
                          observedText: observed.map { normalized($0.contentRaw) })
    }

    private static func repeatedSequences(reference: [ArchivedMessage], observed: [ArchivedMessage],
                                          referenceText: [String], observedText: [String]) -> [UUID: UUID] {
        guard reference.count >= 2, observed.count >= 2 else { return [:] }
        var mapping: [UUID: UUID] = [:]
        var offset = 0
        while offset < observed.count - 1 {
            var best: (start: Int, length: Int)?
            for start in reference.indices {
                var length = 0
                while start + length < reference.count, offset + length < observed.count,
                      sameShortMessage(reference[start + length], observed[offset + length],
                          firstText: referenceText[start + length], secondText: observedText[offset + length]) {
                    length += 1
                }
                guard length >= 2 else { continue }
                let distinct = Set(referenceText[start..<(start + length)])
                guard distinct.count >= 2 else { continue }
                if length > (best?.length ?? 0) { best = (start, length) }
            }
            if let best {
                for index in 0..<best.length {
                    mapping[observed[offset + index].id] = reference[best.start + index].id
                }
                offset += best.length
            } else { offset += 1 }
        }
        return mapping
    }

    static func repeatedSequences(in archived: [ArchivedMessage]) -> [UUID: UUID] {
        // Normalize once, not inside every comparison of every overlapping window.
        let text = archived.map { normalized($0.contentRaw) }
        var result: [UUID: UUID] = [:]
        var offset = 2
        while offset < archived.count - 1 {
            let previous = Array(archived[max(0, offset - 80)..<offset])
            let current = Array(archived[offset..<min(archived.count, offset + 24)])
            let matches = repeatedSequences(reference: previous, observed: current,
                referenceText: Array(text[max(0, offset - 80)..<offset]),
                observedText: Array(text[offset..<min(archived.count, offset + 24)]))
            var matched = 0
            for message in current {
                guard let earlier = matches[message.id] else { break }
                result[message.id] = result[earlier] ?? earlier
                matched += 1
            }
            offset += max(matched, 1)
        }
        return result
    }

    private static func sameShortMessage(_ first: ArchivedMessage, _ second: ArchivedMessage,
                                         firstText: String, secondText: String) -> Bool {
        first.sessionID == second.sessionID && first.kind == .textMessage && second.kind == .textMessage
            && first.direction == second.direction
            && (first.senderRaw == second.senderRaw || first.senderSource == .session || second.senderSource == .session)
            && first.capturedAt != second.capturedAt
            && abs(first.capturedAt.timeIntervalSince(second.capturedAt)) <= 3600
            && !firstText.isEmpty && firstText == secondText
    }
    static func likelySameCapture(_ first: ArchivedMessage, _ second: ArchivedMessage) -> Bool {
        guard first.sessionID == second.sessionID,
              first.kind == .textMessage, second.kind == .textMessage,
              first.direction == second.direction,
              (first.senderCorrection ?? first.senderRaw) == (second.senderCorrection ?? second.senderRaw),
              first.capturedAt != second.capturedAt,
              abs(first.capturedAt.timeIntervalSince(second.capturedAt)) <= 24 * 3600 else { return false }
        let lhs = normalized(first.contentRaw), rhs = normalized(second.contentRaw)
        let minimumLength = min(lhs.count, rhs.count)
        guard minimumLength >= 14 else { return false }
        if minimumLength < 20 {
            guard abs(first.capturedAt.timeIntervalSince(second.capturedAt)) <= 600,
                  first.timeRaw == second.timeRaw else { return false }
            return lhs == rhs || oneCharacterDrift(lhs, rhs)
        }
        if lhs == rhs { return true }
        guard min(lhs.count, rhs.count) >= 24,
              abs(first.capturedAt.timeIntervalSince(second.capturedAt)) <= 3600 else { return false }
        let left = bigrams(lhs), right = bigrams(rhs)
        let common = left.reduce(0) { $0 + min($1.value, right[$1.key] ?? 0) }
        let total = left.values.reduce(0, +) + right.values.reduce(0, +)
        return total > 0 && Double(2 * common) / Double(total) >= 0.90
    }

    private static func oneCharacterDrift(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs), right = Array(rhs)
        guard abs(left.count - right.count) <= 1 else { return false }
        var index = 0
        while index < min(left.count, right.count), left[index] == right[index] { index += 1 }
        if left.count == right.count {
            return index < left.count && left.dropFirst(index + 1) == right.dropFirst(index + 1)
        }
        if left.count > right.count {
            return left.dropFirst(index + 1) == right.dropFirst(index)
        }
        return left.dropFirst(index) == right.dropFirst(index + 1)
    }

    private static func normalized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    private static func bigrams(_ text: String) -> [String: Int] {
        let characters = Array(text)
        guard characters.count >= 2 else { return [:] }
        var result: [String: Int] = [:]
        for index in 0..<(characters.count - 1) {
            result[String(characters[index...index + 1]), default: 0] += 1
        }
        return result
    }
}
