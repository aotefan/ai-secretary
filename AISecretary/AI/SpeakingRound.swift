import Foundation

struct SpeakingRound: Equatable, Identifiable {
    let id: UUID
    let sessionID: UUID
    let messageIDs: [UUID]
    let direction: MessageDirection
    let speaker: String?
    let needsReview: Bool
    let fingerprint: String
}
