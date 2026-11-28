import Foundation

enum SessionType: String, Codable, CaseIterable {
    case group, direct, unknown
}

enum SessionIdentitySource: String, Codable {
    case screenHeader = "screen_header"
    case userConfirmed = "user_confirmed"
    case userEntered = "user_entered"
}

struct SessionDescriptor: Codable, Equatable {
    let type: SessionType
    let displayName: String
    let localSessionID: UUID
    let externalID: String?
    let identitySource: SessionIdentitySource
    let confidence: Float

    enum CodingKeys: String, CodingKey {
        case type, confidence
        case displayName = "display_name"
        case localSessionID = "local_session_id"
        case externalID = "external_id"
        case identitySource = "identity_source"
    }
}

struct SessionTitle: Equatable {
    let rawTitle: String
    let displayName: String
    let type: SessionType
    let confidence: Float
}

enum SessionTitleParser {
    static func parse(blocks: [RecognizedBlock]) -> SessionTitle? {
        let candidates = blocks.compactMap { block -> Candidate? in
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || standaloneTimePattern.firstMatch(in: text,
                range: NSRange(text.startIndex..., in: text)) != nil
                ? nil : Candidate(block: block, text: text)
        }
        let titleCandidates = candidates.filter { !isMemberCount($0.text) }
        guard let leadingX = titleCandidates.map(\.block.bounds.minX).min() else { return nil }
        let leadingColumn = titleCandidates.filter {
            $0.block.bounds.minX <= leadingX + leadingColumnTolerance
        }
        guard let candidate = leadingColumn.max(by: { lhs, rhs in
            if abs(lhs.block.bounds.midY - rhs.block.bounds.midY) > titleRowTolerance {
                return lhs.block.bounds.midY < rhs.block.bounds.midY
            }
            if lhs.block.bounds.height != rhs.block.bounds.height {
                return lhs.block.bounds.height < rhs.block.bounds.height
            }
            if lhs.block.bounds.minX != rhs.block.bounds.minX {
                return lhs.block.bounds.minX > rhs.block.bounds.minX
            }
            if lhs.block.confidence != rhs.block.confidence {
                return lhs.block.confidence < rhs.block.confidence
            }
            return lhs.text.count < rhs.text.count
        }) else { return nil }

        let suffix = candidates.filter { isMemberCount($0.text) }
            .filter { isSameLine($0.block.bounds, candidate.block.bounds) }
            .filter {
                let gap = $0.block.bounds.minX - candidate.block.bounds.maxX
                return gap >= -maximumSuffixOverlap && gap <= maximumSuffixGap
            }
            .min { $0.block.bounds.minX < $1.block.bounds.minX }
        let raw = candidate.text + (suffix?.text ?? "")
        let range = NSRange(raw.startIndex..., in: raw)
        if let match = groupCountPattern.firstMatch(in: raw, range: range),
           let suffixRange = Range(match.range, in: raw) {
            let name = raw[..<suffixRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return SessionTitle(rawTitle: raw, displayName: name, type: .group,
                                confidence: candidate.block.confidence)
        }
        if let opening = raw.last, opening == "（" || opening == "(",
           !raw.dropLast().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SessionTitle(rawTitle: raw,
                                displayName: String(raw.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines),
                                type: .group, confidence: candidate.block.confidence * 0.8)
        }
        if let badge = raw.range(of: #"\s+@[^@]+$"#, options: .regularExpression) {
            let name = raw[..<badge.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                return SessionTitle(rawTitle: raw, displayName: name, type: .direct,
                                    confidence: candidate.block.confidence)
            }
        }
        return SessionTitle(rawTitle: raw, displayName: raw, type: .unknown,
                            confidence: candidate.block.confidence)
    }

    private struct Candidate {
        let block: RecognizedBlock
        let text: String
    }

    private static func isMemberCount(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return memberCountPattern.firstMatch(in: text, range: range) != nil
    }

    private static func isSameLine(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let overlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        return overlap > 0 && overlap / min(lhs.height, rhs.height) >= minimumLineOverlap
    }

    private static let leadingColumnTolerance: CGFloat = 0.06
    private static let titleRowTolerance: CGFloat = 0.08
    private static let maximumSuffixGap: CGFloat = 0.12
    private static let maximumSuffixOverlap: CGFloat = 0.02
    private static let minimumLineOverlap: CGFloat = 0.5
    private static let memberCountPattern = try! NSRegularExpression(pattern: #"^[\(（]\s*\d+\s*[\)）]$"#)
    private static let groupCountPattern = try! NSRegularExpression(pattern: #"\s*[\(（]\s*\d+\s*[\)）]\s*$"#)
    private static let standaloneTimePattern = try! NSRegularExpression(
        pattern: #"^(?:星期[一二三四五六日天]|周[一二三四五六日天]|今天|昨天|前天|\d{1,2}:\d{2})$"#)
}
