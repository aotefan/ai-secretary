import XCTest
import CoreGraphics
import AppKit
@testable import CopilotRuntime

@MainActor final class MessagePageProcessorTests: XCTestCase {
    private let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testUntrustedTextSuggestionsCannotInvokeBodyOCR() async throws {
        var calls = 0
        let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [] })
        for source in [ClassificationSource.offlineVLM, .unavailable] {
            let item = VisibleMessageClassification(bounds: unitRect, kind: .textMessage,
                                                     confidence: 1, source: source)
            let result = try await processor.process(OCRFixture.image(), regions: [item])
            XCTAssertFalse(item.authorizesTextOCR)
            XCTAssertEqual(result.textBlocks, [])
            XCTAssertEqual(result.items, [item])
            XCTAssertEqual(result.coverage, .partial)
        }
        XCTAssertEqual(calls, 0)
    }

    func testEveryNonTextKindCannotInvokeBodyOCREvenWhenTrusted() async throws {
        var calls = 0
        let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [] })
        for kind in MessageKind.allCases where kind != .textMessage {
            for source in [ClassificationSource.humanConfirmed, .coreML, .gptVision, .localLayout] {
                let item = VisibleMessageClassification(bounds: unitRect, kind: kind,
                                                         confidence: 1, source: source)
                let result = try await processor.process(OCRFixture.image(), regions: [item])
                XCTAssertFalse(item.authorizesTextOCR)
                XCTAssertEqual(result.textBlocks, [])
                XCTAssertEqual(result.coverage, .partial)
            }
        }
        XCTAssertEqual(calls, 0)
    }

    func testLinkCardCanExtractVisiblePreviewWithoutRunningMessageBodyOCR() async throws {
        var bodyCalls = 0, previewCalls = 0
        let processor = MessagePageProcessor(recognize: { _ in bodyCalls += 1; return [] },
            recognizeCardPreview: { _ in
                previewCalls += 1
                return [RecognizedBlock(text: "科技前哨｜苹果新功能", confidence: 0.9,
                                        bounds: CGRect(x: 0.05, y: 0.55, width: 0.65, height: 0.2)),
                        RecognizedBlock(text: "图中文字", confidence: 0.9,
                                        bounds: CGRect(x: 0.82, y: 0.1, width: 0.15, height: 0.2))]
            })
        let card = VisibleMessageClassification(bounds: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.4),
                                                kind: .linkCard, confidence: 0.8, source: .localLayout)
        let image = VisibleMessageClassification(bounds: CGRect(x: 0.1, y: 0.65, width: 0.2, height: 0.2),
                                                 kind: .image, confidence: 0.8, source: .localLayout)
        let result = try await processor.process(OCRFixture.image(), regions: [card, image])
        XCTAssertEqual(bodyCalls, 0)
        XCTAssertEqual(previewCalls, 1)
        XCTAssertEqual(result.textBlocks, [])
        XCTAssertEqual(result.cardPreviews.map(\.text), ["科技前哨｜苹果新功能"])
        XCTAssertEqual(result.cardPreviews.map(\.regionID), [card.id])
    }

    func testCardPreviewFailureDoesNotDiscardRecognizedTextBubble() async throws {
        let processor = MessagePageProcessor(recognize: { _ in
            [RecognizedBlock(text: "正文", confidence: 1, bounds: self.unitRect)]
        }, recognizeCardPreview: { _ in throw ContextFailure.recognition })
        let card = VisibleMessageClassification(bounds: CGRect(x: 0, y: 0, width: 0.4, height: 0.4),
                                                kind: .linkCard, confidence: 0.8, source: .localLayout)
        let text = VisibleMessageClassification(bounds: CGRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4),
                                                kind: .textMessage, confidence: 0.8, source: .localLayout)
        let result = try await processor.process(OCRFixture.image(), regions: [card, text])
        XCTAssertEqual(result.textBlocks.map(\.text), ["正文"])
        XCTAssertEqual(result.cardPreviews, [])
    }

    func testMapCardReadsOnlyVisiblePreviewAndNotChatBody() async throws {
        var bodyCalls = 0
        let processor = MessagePageProcessor(recognize: { _ in bodyCalls += 1; return [] },
            recognizeCardPreview: { _ in
                [RecognizedBlock(text: "海沧天虹", confidence: 0.9,
                                 bounds: CGRect(x: 0.1, y: 0.6, width: 0.6, height: 0.2))]
            })
        let map = VisibleMessageClassification(bounds: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.4),
                                               kind: .map, confidence: 0.9, source: .humanConfirmed)
        let result = try await processor.process(OCRFixture.image(), regions: [map])
        XCTAssertEqual(bodyCalls, 0)
        XCTAssertEqual(result.cardPreviews.map(\.text), ["海沧天虹"])
        XCTAssertEqual(result.textBlocks, [])
    }

    func testMalformedAndOutOfBoundsRegionsCannotInvokeOCR() async throws {
        var calls = 0
        let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [] })
        let invalid: [CGRect] = [
            .zero, .null, .infinite,
            CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1),
            CGRect(x: 0.5, y: 0, width: -0.2, height: 1),
            CGRect(x: 0, y: 0.5, width: 1, height: -0.2),
            CGRect(x: -0.1, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: -0.1, width: 1, height: 1),
            CGRect(x: 0.8, y: 0, width: 0.3, height: 1),
            CGRect(x: 0, y: 0.8, width: 1, height: 0.3),
            CGRect(x: 0.0001, y: 0.0001, width: 0.00001, height: 0.00001)
        ]
        for bounds in invalid {
            let result = try await processor.process(OCRFixture.image(), regions: [
                .init(bounds: bounds, kind: .textMessage, confidence: 1, source: .humanConfirmed)
            ])
            XCTAssertEqual(result.textBlocks, [])
            XCTAssertEqual(result.coverage, .partial)
        }
        XCTAssertEqual(calls, 0)
    }

    func testTrustedTextIsCroppedAndCoordinatesRemapped() async throws {
        let image = OCRFixture.image()
        let crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let block = RecognizedBlock(text: "正文", confidence: 0.9,
                                    bounds: CGRect(x: 0.2, y: 0.4, width: 0.6, height: 0.2))
        var calls = 0
        let processor = MessagePageProcessor(recognize: { cropped in
            calls += 1
            XCTAssertEqual(cropped.width, image.width / 2)
            XCTAssertEqual(cropped.height, image.height / 2)
            return [block]
        })
        for source in [ClassificationSource.humanConfirmed, .coreML, .gptVision, .localLayout] {
            let item = VisibleMessageClassification(bounds: crop, kind: .textMessage,
                                                     confidence: nil, source: source)
            let result = try await processor.process(image, regions: [item])
            XCTAssertEqual(result.coverage, source == .localLayout ? .partial : .complete)
            XCTAssertEqual(result.items, [item])
            let recognized = try XCTUnwrap(result.textBlocks.first)
            XCTAssertEqual(recognized.text, block.text)
            XCTAssertEqual(recognized.confidence, block.confidence)
            XCTAssertEqual(recognized.bounds.minX, 0.35, accuracy: 0.00001)
            XCTAssertEqual(recognized.bounds.minY, 0.45, accuracy: 0.00001)
            XCTAssertEqual(recognized.bounds.width, 0.3, accuracy: 0.00001)
            XCTAssertEqual(recognized.bounds.height, 0.1, accuracy: 0.00001)
        }
        XCTAssertEqual(calls, 4)
    }

    func testMetadataForSeveralMessagesUsesOneMaskedOCRPass() async throws {
        let image = OCRFixture.image()
        let regions = [0.15, 0.45, 0.75].map { y in
            VisibleMessageClassification(bounds: CGRect(x: 0.12, y: y, width: 0.55, height: 0.1),
                                         kind: .textMessage, confidence: 0.8, source: .localLayout)
        }
        var metadataCalls = 0
        let processor = MessagePageProcessor(recognize: { _ in [] }, recognizeMetadata: { masked in
            metadataCalls += 1
            XCTAssertEqual(masked.width, image.width)
            XCTAssertEqual(masked.height, image.height)
            return []
        })

        _ = try await processor.process(image, regions: regions)

        XCTAssertEqual(metadataCalls, 1)
    }

    func testMetadataOCRReceivesOnlyPixelsAboveTheMessageBubble() async throws {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 500, height: 400,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
        canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 100, y: 350, width: 30, height: 10)) // nickname strip
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        canvas.fill(CGRect(x: 100, y: 310, width: 30, height: 10)) // message body
        let image = try XCTUnwrap(canvas.makeImage())
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.12, y: 0.75, width: 0.55, height: 0.1),
                                                   kind: .textMessage, confidence: 0.8, source: .localLayout)
        let processor = MessagePageProcessor(recognize: { _ in [] }, recognizeMetadata: { masked in
            let bitmap = NSBitmapImageRep(cgImage: masked)
            var red = 0, blue = 0
            for y in stride(from: 0, to: masked.height, by: 2) {
                for x in stride(from: 0, to: masked.width, by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent > 0.8 && color.greenComponent < 0.2 { red += 1 }
                    if color.blueComponent > 0.8 && color.redComponent < 0.2 { blue += 1 }
                }
            }
            XCTAssertGreaterThan(red, 0)
            XCTAssertEqual(blue, 0)
            return []
        })

        _ = try await processor.process(image, regions: [region])
    }

    @MainActor func testBatchedMetadataStillRecognizesVisibleNicknameAndTime() async throws {
        let canvas = NSImage(size: NSSize(width: 900, height: 600))
        canvas.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 900, height: 600).fill()
        for (text, x) in [("Alice", 150), ("12:34", 450)] {
            (text as NSString).draw(at: NSPoint(x: x, y: 468), withAttributes: [
                .font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black
            ])
        }
        canvas.unlockFocus()
        let image = try XCTUnwrap(canvas.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.12, y: 0.55, width: 0.55, height: 0.2),
                                                   kind: .textMessage, confidence: 0.8, source: .localLayout)
        let result = try await MessagePageProcessor(recognize: { _ in [] },
            recognizeMetadata: OCRProvider.recognize).process(image, regions: [region])

        XCTAssertTrue(result.metadataBlocks.contains {
            $0.text.contains("Alice") && (0.1..<0.45).contains($0.bounds.midX)
        })
        XCTAssertTrue(result.metadataBlocks.contains {
            $0.text.contains("12:34") && (0.35..<0.65).contains($0.bounds.midX)
        })
    }

    func testMixedPageKeepsOnlyApprovedTextAndPartialCoverage() async throws {
        var calls = 0
        let block = RecognizedBlock(text: "授权正文", confidence: 1, bounds: unitRect)
        let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [block] })
        let items: [VisibleMessageClassification] = [
            .init(bounds: CGRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8),
                  kind: .textMessage, confidence: 1, source: .humanConfirmed),
            .init(bounds: CGRect(x: 0.55, y: 0.55, width: 0.4, height: 0.35),
                  kind: .image, confidence: 1, source: .humanConfirmed),
            .init(bounds: CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.35),
                  kind: .unknown, confidence: nil, source: .unavailable)
        ]
        let result = try await processor.process(OCRFixture.image(), regions: items)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.textBlocks.map(\.text), [block.text])
        XCTAssertEqual(result.items, items)
        XCTAssertEqual(result.coverage, .partial)
    }

    func testTrustedTextOverlappingAnyUnauthorizedRegionCannotInvokeOCR() async throws {
        var calls = 0
        let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [] })
        let trusted = VisibleMessageClassification(
            bounds: CGRect(x: 0.1, y: 0.1, width: 0.7, height: 0.7),
            kind: .textMessage, confidence: 1, source: .humanConfirmed)
        let conflicts: [VisibleMessageClassification] = [
            .init(bounds: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
                  kind: .image, confidence: 1, source: .humanConfirmed),
            .init(bounds: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
                  kind: .textMessage, confidence: 1, source: .offlineVLM)
        ]

        for conflict in conflicts {
            let result = try await processor.process(OCRFixture.image(), regions: [trusted, conflict])
            XCTAssertTrue(result.textBlocks.isEmpty)
            XCTAssertEqual(result.coverage, .partial)
        }
        XCTAssertEqual(calls, 0)
    }

    func testBoundaryContactIsNotOverlapAndStillAllowsTrustedTextOCR() async throws {
        var calls = 0
        let processor = MessagePageProcessor(recognize: { _ in
            calls += 1
            return [RecognizedBlock(text: "边界正文", confidence: 1, bounds: self.unitRect)]
        })
        let items: [VisibleMessageClassification] = [
            .init(bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1),
                  kind: .textMessage, confidence: 1, source: .coreML),
            .init(bounds: CGRect(x: 0.5, y: 0, width: 0.5, height: 1),
                  kind: .video, confidence: 1, source: .coreML)
        ]

        let result = try await processor.process(OCRFixture.image(), regions: items)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.textBlocks.map(\.text), ["边界正文"])
        XCTAssertEqual(result.coverage, .partial)
    }

    func testEmptyClassificationIsPartialAndDoesNotRunOCR() async throws {
        let processor = MessagePageProcessor(recognize: { _ in XCTFail("No authorization"); return [] })
        let result = try await processor.process(OCRFixture.image(), regions: [])
        XCTAssertEqual(result.textBlocks, [])
        XCTAssertEqual(result.coverage, .partial)
    }

    func testFailClosedReturnsOneUnknownItemWithoutOCRDependency() async throws {
        let result = try await MessagePageProcessor.failClosed(OCRFixture.image())
        XCTAssertEqual(result.textBlocks, [])
        XCTAssertEqual(result.coverage, .partial)
        let item = try XCTUnwrap(result.items.only)
        XCTAssertEqual(item.bounds, unitRect)
        XCTAssertEqual(item.kind, .unknown)
        XCTAssertEqual(item.source, .unavailable)
        XCTAssertNil(item.confidence)
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
