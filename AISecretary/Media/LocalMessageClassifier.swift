import CoreGraphics

/// Conservative visual preflight. It never transcribes pixels: only large, light,
/// mostly uniform message bubbles may reach the local OCR provider.
enum LocalMessageClassifier {
    static func reconcile(_ suggested: [VisibleMessageClassification],
                          with local: [VisibleMessageClassification]) -> [VisibleMessageClassification] {
        var result = suggested.filter { suggestion in
            !local.contains { region in
                let intersection = region.bounds.intersection(suggestion.bounds)
                guard !intersection.isNull else { return false }
                let covered = intersection.width * intersection.height
                    / max(0.0001, suggestion.bounds.width * suggestion.bounds.height)
                return covered >= 0.5 && (region.kind == .image || region.kind == .linkCard
                    || (region.kind == .textMessage && suggestion.kind == .textMessage))
            }
        }
        result += local.filter { region in
            guard region.kind == .image || region.kind == .linkCard || region.kind == .textMessage else {
                return false
            }
            if region.kind != .textMessage { return true }
            return !suggested.contains { suggestion in
                guard suggestion.kind != .textMessage else { return false }
                let intersection = region.bounds.intersection(suggestion.bounds)
                return !intersection.isNull && intersection.width * intersection.height
                    >= region.bounds.width * region.bounds.height * 0.5
            }
        }
        return result
    }

    static func classify(_ image: CGImage) -> [VisibleMessageClassification] {
        guard let pixels = ColorPixels(image: image) else { return [unknownPage] }
        let background = pixels.pageBackground()
        let width = pixels.width
        let height = pixels.height
        var visited = [Bool](repeating: false, count: width * height)
        var regions: [VisibleMessageClassification] = []

        for y in 0..<height {
            for x in 0..<width {
                let start = y * width + x
                guard !visited[start], pixels[x, y].distance(to: background) > 12 else { continue }
                var queue = [start]
                visited[start] = true
                var offset = 0
                var minX = x, maxX = x, minY = y, maxY = y
                var colors: [Int: Int] = [:]
                while offset < queue.count {
                    let position = queue[offset]
                    offset += 1
                    let px = position % width, py = position / width
                    minX = min(minX, px); maxX = max(maxX, px)
                    minY = min(minY, py); maxY = max(maxY, py)
                    colors[pixels[px, py].bucket, default: 0] += 1
                    for neighbor in [position - 1, position + 1, position - width, position + width] {
                        let nx = neighbor % width, ny = neighbor / width
                        guard neighbor >= 0, neighbor < visited.count,
                              abs(nx - px) + abs(ny - py) == 1,
                              !visited[neighbor], pixels[nx, ny].distance(to: background) > 12 else { continue }
                        visited[neighbor] = true
                        queue.append(neighbor)
                    }
                }
                let boxWidth = maxX - minX + 1, boxHeight = maxY - minY + 1
                let verticallyClipped = (minY == 0 || maxY == height - 1)
                    && boxHeight >= height * 2 / 5 && minX > 0 && maxX < width - 1
                guard boxWidth >= max(24, width / 10), boxHeight >= max(12, height / 40),
                      boxWidth <= width * 9 / 10,
                      boxHeight <= height * 9 / 10 || verticallyClipped else { continue }
                let fill = Double(queue.count) / Double(boxWidth * boxHeight)
                let dominant = colors.max { $0.value < $1.value }
                let uniform = Double(dominant?.value ?? 0) / Double(queue.count)
                let color = pixels[x, y]
                let touchesEdge = minX == 0 || minY == 0 || maxX == width - 1 || maxY == height - 1
                let isText = (!touchesEdge || verticallyClipped) && fill >= 0.68 && uniform >= 0.68
                    && color.isBubbleColor
                    && (boxWidth >= boxHeight || (verticallyClipped && boxWidth >= width / 2))
                let bubbleBox = CGRect(x: minX, y: minY, width: boxWidth, height: boxHeight)
                let interior = pixels[min(width - 1, minX + boxWidth * 3 / 5),
                                      min(height - 1, minY + boxHeight * 4 / 5)]
                let hasPhoto = color.isPaleBubble && !color.isOutgoingGreen &&
                    (pixels.hasColorfulInset(in: bubbleBox)
                     || (interior.isPaleBubble
                         && pixels.hasPaleInset(in: bubbleBox, background: interior)))
                let isCard = fill >= 0.75 && boxHeight >= 50 && boxWidth >= boxHeight
                    && uniform >= 0.35 && hasPhoto
                let texturedPortrait = Double(boxHeight) > Double(boxWidth) * 1.4 && uniform < 0.35
                let isImage = !isText && !isCard && (fill >= 0.6 || (texturedPortrait && fill >= 0.55))
                    && (!touchesEdge || uniform < 0.5 || !color.isBubbleColor)
                    && (boxHeight > boxWidth || !color.isBubbleColor || uniform < 0.5)
                let kind: MessageKind = isCard ? .linkCard : isText ? .textMessage
                    : isImage ? .image : .unknown
                let rect = CGRect(x: CGFloat(minX) / CGFloat(width),
                                  y: 1 - CGFloat(maxY + 1) / CGFloat(height),
                                  width: CGFloat(boxWidth) / CGFloat(width),
                                  height: CGFloat(boxHeight) / CGFloat(height))
                regions.append(.init(bounds: rect, kind: kind,
                                     confidence: kind == .unknown ? nil : 0.8,
                                     source: kind == .unknown ? .unavailable : .localLayout))
            }
        }
        return regions.isEmpty ? [unknownPage] : regions
    }

    private static var unknownPage: VisibleMessageClassification {
        .init(bounds: CGRect(x: 0, y: 0, width: 1, height: 1), kind: .unknown,
              confidence: nil, source: .unavailable)
    }
}

private struct ColorPixels {
    struct Pixel {
        let r: UInt8, g: UInt8, b: UInt8
        func distance(to other: Pixel) -> Int {
            abs(Int(r) - Int(other.r)) + abs(Int(g) - Int(other.g)) + abs(Int(b) - Int(other.b))
        }
        var bucket: Int { (Int(r) / 8 << 16) | (Int(g) / 8 << 8) | (Int(b) / 8) }
        var isPaleBubble: Bool { min(r, g, b) >= 205 && max(r, g, b) - min(r, g, b) <= 12 }
        var isOutgoingGreen: Bool {
            let vivid = g >= 190 && Int(g) - Int(r) >= 20 && Int(g) - Int(b) >= 20
                && r >= 100 && b >= 60
            let pale = g >= 235 && Int(g) - Int(r) >= 8
                && Int(g) - Int(b) >= 8 && r >= 200 && b >= 190
            return vivid || pale
        }
        var isBubbleColor: Bool {
            isPaleBubble || isOutgoingGreen
        }
    }

    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(image: CGImage) {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, 512 / CGFloat(max(image.width, image.height)))
        width = max(1, Int(CGFloat(image.width) * scale))
        height = max(1, Int(CGFloat(image.height) * scale))
        var storage = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &storage, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = storage
    }

    subscript(_ x: Int, _ y: Int) -> Pixel {
        let i = (y * width + x) * 4
        return Pixel(r: bytes[i], g: bytes[i + 1], b: bytes[i + 2])
    }

    func pageBackground() -> Pixel {
        var counts: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        var white = (count: 0, r: 0, g: 0, b: 0)
        var samples = 0
        func include(_ pixel: Pixel) {
            samples += 1
            if min(pixel.r, pixel.g, pixel.b) >= 252
                && max(pixel.r, pixel.g, pixel.b) - min(pixel.r, pixel.g, pixel.b) <= 3 {
                white.count += 1
                white.r += Int(pixel.r); white.g += Int(pixel.g); white.b += Int(pixel.b)
            }
            var entry = counts[pixel.bucket] ?? (0, 0, 0, 0)
            entry.count += 1
            entry.r += Int(pixel.r)
            entry.g += Int(pixel.g)
            entry.b += Int(pixel.b)
            counts[pixel.bucket] = entry
        }
        let left = max(0, width / 40), right = min(width - 1, width - 1 - width / 40)
        let top = max(0, height / 20), bottom = min(height - 1, height - 1 - height / 20)
        for y in stride(from: 0, to: height, by: 3) {
            include(self[left, y]); include(self[right, y])
        }
        for x in stride(from: 0, to: width, by: 3) {
            include(self[x, top]); include(self[x, bottom])
        }
        if white.count >= max(8, samples / 10) {
            return Pixel(r: UInt8(white.r / white.count),
                         g: UInt8(white.g / white.count),
                         b: UInt8(white.b / white.count))
        }
        guard let dominant = counts.max(by: { $0.value.count < $1.value.count })?.value else {
            return self[0, 0]
        }
        return Pixel(r: UInt8(dominant.r / dominant.count),
                     g: UInt8(dominant.g / dominant.count),
                     b: UInt8(dominant.b / dominant.count))
    }

    func hasColorfulInset(in box: CGRect) -> Bool {
        let tile = max(24, min(Int(box.width), Int(box.height)) / 6)
        let left = Int(box.minX + box.width * 0.4), right = Int(box.maxX) - tile
        let top = Int(box.minY + box.height * 0.2), bottom = Int(box.maxY) - tile
        guard left <= right, top <= bottom else { return false }
        for y in stride(from: top, through: bottom, by: max(4, tile / 2)) {
            for x in stride(from: left, through: right, by: max(4, tile / 2)) {
                var colorful = 0, total = 0
                for py in stride(from: y, to: min(y + tile, height), by: 2) {
                    for px in stride(from: x, to: min(x + tile, width), by: 2) {
                        let pixel = self[px, py]
                        total += 1
                        if Int(max(pixel.r, pixel.g, pixel.b))
                            - Int(min(pixel.r, pixel.g, pixel.b)) >= 35,
                           min(pixel.r, pixel.g, pixel.b) < 235 { colorful += 1 }
                    }
                }
                if total > 0 && colorful * 2 >= total { return true }
            }
        }
        return false
    }

    func hasPaleInset(in box: CGRect, background: Pixel) -> Bool {
        let tile = max(12, min(Int(box.width), Int(box.height)) / 8)
        let left = Int(box.minX + box.width * 0.43), right = Int(box.maxX) - tile
        let top = Int(box.minY + box.height * 0.35), bottom = Int(box.maxY) - tile
        guard left <= right, top <= bottom else { return false }
        for y in stride(from: top, through: bottom, by: max(4, tile / 2)) {
            for x in stride(from: left, through: right, by: max(4, tile / 2)) {
                var changed = 0, total = 0
                for py in stride(from: y, to: y + tile, by: 2) {
                    for px in stride(from: x, to: x + tile, by: 2) {
                        let pixel = self[px, py]
                        total += 1
                        if Int(pixel.r) >= Int(background.r) + 2
                            && Int(pixel.g) >= Int(background.g) + 2
                            && Int(pixel.b) >= Int(background.b) + 1
                            && pixel.isPaleBubble { changed += 1 }
                    }
                }
                if total > 0 && changed * 20 >= total * 13 { return true }
            }
        }
        return false
    }
}
