import CoreGraphics

struct MessagePageProcessor {
    let recognize: (CGImage) async throws -> [RecognizedBlock]
    var recognizeMetadata: ((CGImage) async throws -> [RecognizedBlock])? = nil
    var recognizeCardPreview: ((CGImage) async throws -> [RecognizedBlock])? = nil

    /// Stage 1 has no trusted automatic classifier and no body OCR dependency.
    static func failClosed(_ image: CGImage) async throws -> MessagePageResult {
        MessagePageResult(textBlocks: [], items: [
            .init(bounds: CGRect(x: 0, y: 0, width: 1, height: 1), kind: .unknown,
                  confidence: nil, source: .unavailable)
        ], coverage: .partial)
    }

    func process(_ image: CGImage, regions: [VisibleMessageClassification]) async throws -> MessagePageResult {
        var blocks: [RecognizedBlock] = []
        var cardPreviews: [VisibleCardPreview] = []
        var coverage: SyncCoverage = regions.isEmpty || regions.contains(where: { $0.source == .localLayout })
            ? .partial : .complete
        for region in regions {
            try Task.checkCancellation()
            if region.kind == .linkCard || region.kind == .map,
               [.humanConfirmed, .coreML, .gptVision, .localLayout].contains(region.source),
               let recognizeCardPreview,
               let pixels = Self.authorizedPixels(region.bounds, in: image),
               let cropped = image.cropping(to: pixels) {
                do {
                    let recognized = try await recognizeCardPreview(cropped)
                    let preview = recognized
                        .filter { $0.confidence >= 0.3 && $0.bounds.midX <= 0.78 }
                        .sorted { $0.bounds.maxY > $1.bounds.maxY }
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    if !preview.isEmpty {
                        cardPreviews.append(.init(regionID: region.id, text: preview))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A decorative card cannot erase separately recognized chat text.
                }
            }
            guard region.authorizesTextOCR,
                  !Self.overlapsUnauthorizedRegion(region, among: regions),
                  let pixels = Self.authorizedPixels(region.bounds, in: image),
                  let cropped = image.cropping(to: pixels) else {
                coverage = .partial
                continue
            }
            let recognized = try await recognize(cropped)
            let width = CGFloat(image.width)
            let height = CGFloat(image.height)
            blocks += recognized.map { block in
                RecognizedBlock(text: block.text, confidence: block.confidence,
                                bounds: CGRect(x: (pixels.minX + block.bounds.minX * pixels.width) / width,
                                               y: (height - pixels.maxY + block.bounds.minY * pixels.height) / height,
                                               width: block.bounds.width * pixels.width / width,
                                               height: block.bounds.height * pixels.height / height))
            }
        }
        var metadata: [RecognizedBlock] = []
        let sorted = regions.sorted { $0.bounds.maxY > $1.bounds.maxY }
        if let recognizeMetadata {
            var nameStrips: [CGRect] = []
            var timeStrips: [CGRect] = []
            for (index, region) in sorted.enumerated() {
                try Task.checkCancellation()
                guard (region.source == .localLayout || region.source == .gptVision),
                      Self.valid(region.bounds) else { continue }
                let upperLimit = index == 0 ? CGFloat(1) : sorted[index - 1].bounds.minY
                let gapTop = min(upperLimit, region.bounds.maxY + 0.17)
                guard gapTop - region.bounds.maxY >= 0.025 else { continue }
                let gap = region.bounds.maxY..<gapTop
                nameStrips.append(CGRect(x: 0.10, y: gap.lowerBound, width: 0.36,
                                         height: min(0.09, gap.upperBound - gap.lowerBound)))
                timeStrips.append(CGRect(x: 0.35, y: gap.lowerBound, width: 0.30,
                                         height: gap.upperBound - gap.lowerBound))
            }
            if let masked = Self.metadataImage(image, strips: nameStrips + timeStrips) {
                let recognized = try await recognizeMetadata(masked)
                metadata = recognized.compactMap { block in
                    let value = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let center = CGPoint(x: block.bounds.midX, y: block.bounds.midY)
                    guard (Self.plausibleTime(value) && timeStrips.contains { $0.contains(center) })
                        || (Self.plausibleNickname(value) && nameStrips.contains { $0.contains(center) }) else {
                        return nil
                    }
                    return RecognizedBlock(text: value, confidence: block.confidence, bounds: block.bounds)
                }
            }
        }
        return MessagePageResult(textBlocks: blocks, items: regions, coverage: coverage,
                                 metadataBlocks: metadata, cardPreviews: cardPreviews)
    }

    private static func plausibleNickname(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 24 && !value.contains(where: { ":：/\\".contains($0) })
            && !plausibleTime(value)
    }

    private static func metadataImage(_ image: CGImage, strips: [CGRect]) -> CGImage? {
        guard !strips.isEmpty,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(frame)
        context.clip(to: strips.map {
            CGRect(x: $0.minX * frame.width, y: $0.minY * frame.height,
                   width: $0.width * frame.width, height: $0.height * frame.height)
        })
        context.draw(image, in: frame)
        return context.makeImage()
    }

    private static func plausibleTime(_ value: String) -> Bool {
        value.range(of: #"^(?:(?:昨天|前天|今天|星期[一二三四五六日天])|\d{1,2}月\d{1,2}日)?\s*(?:上午|下午)?\s*(?:[01]?\d|2[0-3]):[0-5]\d$"#,
                    options: .regularExpression) != nil
    }

    private static func overlapsUnauthorizedRegion(
        _ region: VisibleMessageClassification,
        among regions: [VisibleMessageClassification]
    ) -> Bool {
        guard valid(region.bounds) else { return false }
        return regions.contains { other in
            guard !other.authorizesTextOCR, valid(other.bounds) else { return false }
            let overlap = region.bounds.intersection(other.bounds)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
    }

    private static func authorizedPixels(_ bounds: CGRect, in image: CGImage) -> CGRect? {
        guard valid(bounds) else { return nil }
        // Round inward: never give OCR pixels outside the authorized region.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let minX = ceil(bounds.minX * width)
        let maxX = floor(bounds.maxX * width)
        let minY = ceil((1 - bounds.maxY) * height)
        let maxY = floor((1 - bounds.minY) * height)
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func valid(_ bounds: CGRect) -> Bool {
        [bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height].allSatisfy(\.isFinite)
            && bounds.size.width > 0 && bounds.size.height > 0
            && bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 1 && bounds.maxY <= 1
    }
}
