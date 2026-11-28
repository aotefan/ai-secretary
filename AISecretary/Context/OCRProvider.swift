import CoreGraphics
import Foundation
import Vision

enum OCRProvider {
    private static let queue = DispatchQueue(label: "AISecretary.OCR", qos: .userInitiated)

    static func recognizeMessageBody(_ image: CGImage) async throws -> [RecognizedBlock] {
        let original = try await recognize(image)
        guard let masked = MessageBodyColorMask.make(image) else {
            return original.map { $0.withText(MessageBodyTextSanitizer.clean($0.text)) }
        }
        let cleaned = try await recognize(masked.image)
        let originalLength = original.reduce(0) { $0 + $1.text.count }
        let cleanedLength = cleaned.reduce(0) { $0 + $1.text.count }
        guard !cleaned.isEmpty,
              cleanedLength >= max(1, originalLength * 3 / 4),
              cleaned.count >= max(1, original.count - 1) else {
            return original.map { $0.withText(MessageBodyTextSanitizer.clean($0.text)) }
        }
        return cleaned.map { block in
            block.withText(MessageBodyTextSanitizer.clean(block.text))
        }
    }

    static func recognize(_ image: CGImage) async throws -> [RecognizedBlock] {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                autoreleasepool {
                    do {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        request.usesLanguageCorrection = true
                        let supported = try request.supportedRecognitionLanguages()
                        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"].filter(supported.contains)
                        guard !request.recognitionLanguages.isEmpty else { throw ContextFailure.recognition }
                        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                        let blocks = (request.results ?? []).compactMap { observation -> RecognizedBlock? in
                            guard let text = observation.topCandidates(1).first else { return nil }
                            return RecognizedBlock(text: text.string, confidence: text.confidence,
                                                   bounds: observation.boundingBox)
                        }
                        continuation.resume(returning: blocks)
                    } catch {
                        continuation.resume(throwing: ContextFailure.recognition)
                    }
                }
            }
        }
    }
}

private extension RecognizedBlock {
    func withText(_ text: String) -> RecognizedBlock {
        RecognizedBlock(text: text, confidence: confidence, bounds: bounds)
    }
}

enum MessageBodyTextSanitizer {
    static func clean(_ text: String) -> String {
        let decorative = Set("♪♫♬♥❤♡")
        let withoutEmoji = String(text.filter { character in
            !decorative.contains(character) && !character.unicodeScalars.contains {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F
            }
        })
        return withoutEmoji.trimmingCharacters(in: CharacterSet(charactersIn: "·•*★☆◎◉○●"))
    }
}

enum MessageBodyColorMask {
    static func make(_ image: CGImage) -> (image: CGImage, count: Int)? {
        let width = image.width, height = image.height
        guard width >= 20, height >= 20 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &bytes, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var coloredPositions: [Int] = []
        var backgroundBuckets: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let position = y * width + x
                let index = position * 4
                let r = Int(bytes[index]), g = Int(bytes[index + 1]), b = Int(bytes[index + 2])
                let warm = (r >= g + 25 && r >= b + 25)
                    || (r >= b + 30 && g >= b + 15 && r >= g - 10 && r >= 140)
                if warm {
                    coloredPositions.append(position)
                }
                if x.isMultiple(of: 3) && y.isMultiple(of: 3) {
                    let bucket = (r / 8 << 16) | (g / 8 << 8) | (b / 8)
                    var entry = backgroundBuckets[bucket] ?? (0, 0, 0, 0)
                    entry.count += 1; entry.r += r; entry.g += g; entry.b += b
                    backgroundBuckets[bucket] = entry
                }
            }
        }
        guard coloredPositions.count >= 8, coloredPositions.count * 10 < width * height,
              let background = backgroundBuckets.max(by: { $0.value.count < $1.value.count })?.value else {
            return nil
        }
        let fill = [UInt8(background.r / background.count), UInt8(background.g / background.count),
                    UInt8(background.b / background.count)]
        // Expand only the sparse colored pixels. The previous implementation searched
        // a 5×5 neighborhood at every pixel, including the plain message background.
        var covered = [Bool](repeating: false, count: width * height)
        for position in coloredPositions {
            let x = position % width, y = position / width
            for neighborY in max(0, y - 2)...min(height - 1, y + 2) {
                for neighborX in max(0, x - 2)...min(width - 1, x + 2) {
                    covered[neighborY * width + neighborX] = true
                }
            }
        }
        var maskedCount = 0
        for position in covered.indices where covered[position] {
            let index = position * 4
            bytes[index] = fill[0]; bytes[index + 1] = fill[1]; bytes[index + 2] = fill[2]
            maskedCount += 1
        }
        guard maskedCount * 5 < width * height, let cleaned = context.makeImage() else { return nil }
        return (cleaned, maskedCount)
    }
}
