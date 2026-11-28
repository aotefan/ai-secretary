import CoreGraphics

enum ChatLayoutDetector {
    static func detect(_ image: CGImage) -> ChatLayout? {
        guard image.width >= 480, image.height >= 320,
              let pixels = GrayPixels(image: image) else { return nil }

        let sidebarRange = Int(Double(pixels.width) * 0.15)..<Int(Double(pixels.width) * 0.62)
        let sidebar = strongestVerticalEdge(in: sidebarRange, pixels: pixels)

        let rightStart = min(pixels.width - 2, (sidebar?.position ?? 0) + 3)
        // Pixel rows are top-down; public layout coordinates follow Vision's bottom-left convention.
        let headerRange = Int(Double(pixels.height) * 0.05)..<Int(Double(pixels.height) * 0.32)
        let composerRange = Int(Double(pixels.height) * 0.55)..<Int(Double(pixels.height) * 0.98)
        guard let header = strongestHorizontalEdge(in: headerRange, fromX: rightStart,
                                                  minimumCoverage: 0.85, pixels: pixels),
              let composer = strongestHorizontalEdge(in: composerRange, fromX: rightStart,
                                                    minimumCoverage: 0.85, pixels: pixels),
              header.score >= 6, composer.score >= 6, header.position < composer.position else { return nil }

        let x = CGFloat(sidebar?.position ?? 0) / CGFloat(pixels.width)
        let headerY = min(0.90, 1 - CGFloat(header.position) / CGFloat(pixels.height))
        let composerY = 1 - CGFloat(composer.position) / CGFloat(pixels.height)
        let message = CGRect(x: x, y: composerY, width: 1 - x, height: headerY - composerY)
        guard message.width >= 0.35, message.height >= 0.30 else { return nil }

        let rawConfidence = min((sidebar?.score ?? 18) / 18, header.score / 10, composer.score / 14)
        let confidence = Float(min(1, max(0, rawConfidence)))
        guard confidence >= ChatLayout.minimumAutomaticConfidence else { return nil }
        return ChatLayout(
            headerRegion: CGRect(x: x, y: headerY, width: 1 - x, height: 1 - headerY),
            messageRegion: message,
            composerRegion: CGRect(x: x, y: 0, width: 1 - x, height: composerY),
            confidence: confidence
        )
    }

    private static func strongestVerticalEdge(in range: Range<Int>, pixels: GrayPixels) -> Edge? {
        range.compactMap { x -> Edge? in
            guard x > 0, x < pixels.width else { return nil }
            var total = 0
            var samples = 0
            var strongSamples = 0
            for y in stride(from: 0, to: pixels.height, by: 2) {
                let difference = abs(Int(pixels[x, y]) - Int(pixels[x - 1, y]))
                total += difference
                samples += 1
                if difference >= 8 { strongSamples += 1 }
            }
            let score = Double(total) / Double(max(1, samples))
            guard score >= 8, Double(strongSamples) / Double(samples) >= 0.65 else { return nil }
            return Edge(position: x, score: score)
        }.max { $0.score < $1.score }
    }

    private static func strongestHorizontalEdge(in range: Range<Int>, fromX: Int,
                                                minimumCoverage: Double, pixels: GrayPixels) -> Edge? {
        range.compactMap { y -> Edge? in
            guard y > 0, y < pixels.height else { return nil }
            var total = 0
            var samples = 0
            var strongSamples = 0
            for x in stride(from: fromX, to: pixels.width, by: 2) {
                let difference = abs(Int(pixels[x, y]) - Int(pixels[x, y - 1]))
                total += difference
                samples += 1
                if difference >= 4 { strongSamples += 1 }
            }
            guard Double(strongSamples) / Double(samples) >= minimumCoverage else { return nil }
            return Edge(position: y, score: Double(total) / Double(max(1, samples)))
        }.max { $0.score < $1.score }
    }

    private struct Edge {
        let position: Int
        let score: Double
    }
}

struct GrayPixels {
    let width: Int
    let height: Int
    private let storage: [UInt8]

    init?(image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &bytes, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        storage = bytes
    }

    subscript(_ x: Int, _ y: Int) -> UInt8 { storage[y * width + x] }
}
