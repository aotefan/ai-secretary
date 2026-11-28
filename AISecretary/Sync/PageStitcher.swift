import Foundation

/// Pages arrive newest first; messages within each page are oldest first.
struct ObservedPage {
    let id: UUID
    let capturedAt: Date
    let messages: [ArchivedMessage]
    let confirmedTimeLabels: [String]
    let imageSignature: Data
    /// Set only when the caller has independently verified the conversation top; no-change images are insufficient.
    var reachedConversationTop = false
}

struct MessageOverlap: Equatable {
    let existingID: UUID
    let observedID: UUID
}

struct StitchResult {
    /// Provisional additions. A later archive anchor can retract candidates; persist orderedCandidates after scanning.
    let newMessages: [ArchivedMessage]
    let orderedCandidates: [ArchivedMessage]
    let overlaps: [MessageOverlap]
    let possibleDuplicate: Set<UUID>
    let archivedObservationIDs: [UUID]
}

struct PageStitcher {
    private(set) var messages: [ArchivedMessage] = []
    private let archived: [ArchivedMessage]
    private let visibleScrolling: Bool
    private var previous: ObservedPage?
    private var canonicalIDs: [UUID: UUID] = [:]
    private var possibleDuplicateIDs = Set<UUID>()

    init(archived: [ArchivedMessage] = [], visibleScrolling: Bool = false) {
        self.archived = archived
        self.visibleScrolling = visibleScrolling
    }

    mutating func append(_ page: ObservedPage) -> StitchResult {
        var overlaps: [MessageOverlap] = []
        var matched = Set<UUID>()
        let adjacent = visibleScrolling ? MessageAnchor.adjacentVisible : MessageAnchor.adjacent
        if let previous, let count = adjacent(page.messages, previous.messages) {
            for (old, new) in zip(page.messages.suffix(count), previous.messages.prefix(count)) {
                let existingID = canonicalIDs[new.id] ?? new.id
                overlaps.append(MessageOverlap(existingID: existingID, observedID: old.id))
                canonicalIDs[old.id] = existingID
                matched.insert(old.id)
                if let index = messages.firstIndex(where: { $0.id == existingID }) {
                    messages[index].lastSeenAt = max(messages[index].lastSeenAt, page.capturedAt)
                }
            }
        }
        var archivedIDs: [UUID] = []
        if let anchor = MessageAnchor.archived(archived, observed: page.messages) {
            for offset in 0..<anchor.count {
                let saved = archived[archived.count - anchor.count + offset]
                let observed = page.messages[anchor.start + offset]
                let provisionalID = canonicalIDs[observed.id] ?? observed.id
                overlaps.append(MessageOverlap(existingID: saved.id, observedID: observed.id))
                canonicalIDs[observed.id] = saved.id
                matched.insert(observed.id)
                archivedIDs.append(saved.id)
                // Replace an earlier observation while preserving all persisted raw/corrected values.
                messages.removeAll { $0.id == provisionalID }
            }
        }
        let additions = page.messages.filter { !matched.contains($0.id) }
        let possible = Set(additions.filter { candidate in
            (messages + archived).contains { MessageAnchor.sameContent($0, candidate) }
        }.map(\.id))
        messages = additions + messages
        possibleDuplicateIDs.formUnion(possible)
        possibleDuplicateIDs.formIntersection(Set(messages.map(\.id)))
        previous = page
        return StitchResult(newMessages: additions, orderedCandidates: messages, overlaps: overlaps,
                            possibleDuplicate: possibleDuplicateIDs, archivedObservationIDs: archivedIDs)
    }
}

/// Equality alone is insufficient: require a unique, diverse consecutive run and its edge position.
enum MessageAnchor {
    /// Within one visible scroll run, exact diverse text and consistent identity hints
    /// can prove overlap without upgrading inferred sender or capture-time metadata.
    /// This is deliberately separate from strict cross-run archive matching.
    static func adjacentVisible(older: [ArchivedMessage], newer: [ArchivedMessage]) -> Int? {
        func compatible(_ lhs: ArchivedMessage, _ rhs: ArchivedMessage) -> Bool {
            guard sameContent(lhs, rhs), lhs.kind == .textMessage, lhs.direction != .unknown,
                  !lhs.contentRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !lhs.senderRaw.isEmpty, lhs.senderRaw != "未确定人物" else { return false }
            guard (lhs.senderCorrection ?? lhs.senderRaw) == (rhs.senderCorrection ?? rhs.senderRaw) else {
                return false
            }
            // Capture time is not a message timestamp. Visible/inherited conflicting
            // labels and user corrections remain a reason to reject the overlap.
            let leftTime = lhs.timeCorrection ?? (lhs.timeSource == .captureTime ? nil : lhs.timeRaw)
            let rightTime = rhs.timeCorrection ?? (rhs.timeSource == .captureTime ? nil : rhs.timeRaw)
            if let leftTime, let rightTime, !leftTime.isEmpty, !rightTime.isEmpty,
               leftTime != rightTime { return false }
            if let leftDate = lhs.timeResolvedAt, let rightDate = rhs.timeResolvedAt,
               leftDate != rightDate { return false }
            return true
        }
        func occurrences(_ run: [ArchivedMessage], in messages: [ArchivedMessage]) -> Int {
            guard messages.count >= run.count else { return 0 }
            return (0...(messages.count - run.count)).filter { start in
                zip(run, messages[start..<(start + run.count)]).allSatisfy(sameContent)
            }.count
        }
        let limit = min(older.count, newer.count)
        guard limit >= 2 else { return nil }
        for count in stride(from: limit, through: 2, by: -1) {
            let run = Array(older.suffix(count))
            guard Set(run.map(\.contentRaw)).count >= 2,
                  zip(run, newer.prefix(count)).allSatisfy(compatible),
                  occurrences(run, in: older) == 1, occurrences(run, in: newer) == 1 else { continue }
            return count
        }
        return nil
    }

    static func sameContent(_ lhs: ArchivedMessage, _ rhs: ArchivedMessage) -> Bool {
        lhs.sessionID == rhs.sessionID && lhs.direction == rhs.direction && lhs.senderRaw == rhs.senderRaw
            && lhs.contentRaw == rhs.contentRaw && lhs.kind == rhs.kind
    }

    static func equivalent(_ lhs: ArchivedMessage, _ rhs: ArchivedMessage) -> Bool {
        sameContent(lhs, rhs) && lhs.direction != .unknown && !lhs.senderRaw.isEmpty
            && lhs.senderRaw != "未确定人物" && hasConfirmedSender(lhs) && hasConfirmedSender(rhs)
            && !lhs.timeRaw.isEmpty && lhs.timeRaw == rhs.timeRaw
    }

    private static func hasConfirmedSender(_ message: ArchivedMessage) -> Bool {
        guard message.senderConfidence == .confirmed else { return false }
        return message.senderSource == .ocr || message.senderSource == .manual
            || (message.senderSource == .layout && message.direction == .outgoing && message.senderRaw == "我")
    }

    /// Inherited time remains inferred. Verify its unbroken association with a preceding OCR label in this sequence.
    private static func hasVisibleTime(at index: Int, in messages: [ArchivedMessage]) -> Bool {
        let target = messages[index]
        guard !target.timeRaw.isEmpty else { return false }
        for offset in stride(from: index, through: 0, by: -1) {
            let candidate = messages[offset]
            guard candidate.sessionID == target.sessionID, candidate.timeRaw == target.timeRaw,
                  candidate.sourcePage == target.sourcePage, candidate.capturedAt == target.capturedAt else { return false }
            if candidate.timeSource == .ocr { return candidate.timeOCRConfirmed }
            guard candidate.timeSource == .inherited, !candidate.timeOCRConfirmed else { return false }
        }
        return false
    }

    private static func positions(of run: [ArchivedMessage], in messages: [ArchivedMessage]) -> [Int] {
        guard !run.isEmpty, messages.count >= run.count else { return [] }
        return (0...(messages.count - run.count)).filter { start in
            zip(run, messages[start..<(start + run.count)]).allSatisfy(equivalent)
        }
    }

    private static func reliable(_ run: [ArchivedMessage], in lhs: [ArchivedMessage], and rhs: [ArchivedMessage]) -> Bool {
        guard run.count >= 2, let first = run.first,
              run.contains(where: { !sameContent(first, $0) }) else { return false }
        let left = positions(of: run, in: lhs), right = positions(of: run, in: rhs)
        guard left.count == 1, right.count == 1 else { return false }
        return (left[0]..<(left[0] + run.count)).allSatisfy { hasVisibleTime(at: $0, in: lhs) }
            && (right[0]..<(right[0] + run.count)).allSatisfy { hasVisibleTime(at: $0, in: rhs) }
    }

    static func adjacent(older: [ArchivedMessage], newer: [ArchivedMessage]) -> Int? {
        let limit = min(older.count, newer.count)
        guard limit >= 2 else { return nil }
        for count in stride(from: limit, through: 2, by: -1) {
            let run = Array(older.suffix(count))
            if zip(run, newer.prefix(count)).allSatisfy(equivalent), reliable(run, in: older, and: newer) {
                return count
            }
        }
        return nil
    }

    static func archived(_ archived: [ArchivedMessage], observed: [ArchivedMessage]) -> (start: Int, count: Int)? {
        let limit = min(archived.count, observed.count)
        guard limit >= 2 else { return nil }
        for count in stride(from: limit, through: 2, by: -1) {
            let run = Array(archived.suffix(count))
            // Relative labels can refer to different days across runs. Never use capture time to resolve them.
            guard run.allSatisfy({ $0.timeRaw.range(of: #"^\d{4}[-年]\d{1,2}[-月]\d{1,2}"#, options: .regularExpression) != nil }),
                  reliable(run, in: archived, and: observed), let start = positions(of: run, in: observed).first else { continue }
            return (start, count)
        }
        return nil
    }
}
