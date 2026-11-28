import Foundation

struct AIResult: Equatable, Identifiable {
    let id: UUID
    let sessionID: UUID
    let targetRoundID: UUID
    let fingerprint: String
    var sourceMessageIDs: [UUID]
    let sourceFingerprints: [UUID: String]
    let modelID: String
    var result: String
    let createdAt: Date
    var isStale: Bool
}
