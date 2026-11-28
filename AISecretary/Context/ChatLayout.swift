import CoreGraphics

struct ChatLayout: Codable, Equatable {
    static let minimumAutomaticConfidence: Float = 0.68

    let headerRegion: CGRect
    let messageRegion: CGRect
    let composerRegion: CGRect
    let confidence: Float

    var isValid: Bool {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        return unit.contains(headerRegion) && unit.contains(messageRegion) && unit.contains(composerRegion)
            && messageRegion.width >= 0.35 && messageRegion.height >= 0.25
            && abs(headerRegion.minX - messageRegion.minX) < 0.001
            && abs(composerRegion.minX - messageRegion.minX) < 0.001
            && abs(headerRegion.minY - messageRegion.maxY) < 0.001
            && abs(composerRegion.maxY - messageRegion.minY) < 0.001
    }

    static let manualSuggestion = ChatLayout(
        headerRegion: CGRect(x: 0.35, y: 0.82, width: 0.65, height: 0.18),
        messageRegion: CGRect(x: 0.35, y: 0.22, width: 0.65, height: 0.60),
        composerRegion: CGRect(x: 0.35, y: 0, width: 0.65, height: 0.22),
        confidence: 0
    )

    func differsSignificantly(from other: ChatLayout) -> Bool {
        let deltas = [
            abs(messageRegion.minX - other.messageRegion.minX),
            abs(messageRegion.minY - other.messageRegion.minY),
            abs(messageRegion.maxY - other.messageRegion.maxY)
        ]
        return deltas.contains { $0 > 0.08 }
    }
}
