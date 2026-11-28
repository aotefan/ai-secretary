import Foundation
import CoreGraphics

struct ConfirmedMediaSample: Equatable, Identifiable {
    let id: UUID
    let kind: MessageKind
    let pngData: Data
    /// Normalized message-page coordinates, origin at bottom left.
    let cropBounds: CGRect
    let capturedAt: Date
    let confirmedAt: Date
    let source: ClassificationSource
    let suggestionModel: String?
    let suggestionKind: MessageKind?
    let suggestionConfidence: Float?
}
