import CoreGraphics
import CryptoKit
import Foundation

enum VisibleHistoryPageBuilder {
    static func make(_ context: WorkContext, messageImage: CGImage, index: Int) -> ObservedPage? {
        guard let session = context.session else { return nil }
        let messages = context.messages.compactMap { message -> ArchivedMessage? in
            let body = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let confirmedTime = message.time.source == .ocr && message.time.confidence == .confirmed
            return ArchivedMessage(id: message.id, sessionID: session.localSessionID,
                direction: message.direction, senderRaw: message.sender.value,
                senderCorrection: nil, timeRaw: message.time.value,
                timeOCRConfirmed: confirmedTime, timeCorrection: nil,
                timeResolvedAt: nil, capturedAt: context.timestamp, contentRaw: body,
                kind: .textMessage, sourcePage: index,
                sourceBlockIndexes: message.sourceBlockIndexes, dedupeState: .unresolved,
                firstSeenAt: context.timestamp, lastSeenAt: context.timestamp,
                senderConfidence: message.sender.confidence, senderSource: message.sender.source,
                timeSource: message.time.source)
        }
        let qualifiedTimes = messages.filter { $0.timeOCRConfirmed }.map(\.timeRaw).filter {
            $0.range(of: #"^(今天|昨天|\d{4}[-年])"#, options: .regularExpression) != nil
        }
        return ObservedPage(id: UUID(), capturedAt: context.timestamp, messages: messages,
                            confirmedTimeLabels: qualifiedTimes,
                            imageSignature: signature(messageImage))
    }

    static func signature(_ image: CGImage) -> Data {
        // Fixed-size pixel signature stays in memory; screenshots are not written to disk.
        let size = 64
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        guard let bitmap = CGContext(data: &bytes, width: size, height: size,
                                     bitsPerComponent: 8, bytesPerRow: size * 4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return Data()
        }
        bitmap.interpolationQuality = .low
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return Data(bytes)
    }

    static func runID(sessionID: UUID, imageSignature: Data) -> UUID {
        let digest = Array(SHA256.hash(data: Data(sessionID.uuidString.utf8) + imageSignature))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5],
                           digest[6], digest[7], digest[8], digest[9], digest[10], digest[11],
                           digest[12], digest[13], digest[14], digest[15]))
    }
}
