import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class LocalMessageClassifierTests: XCTestCase {
    func testPaleOutgoingBubbleStillAuthorizesBodyOCR() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 234.0 / 255, green: 249.0 / 255,
                                         blue: 231.0 / 255, alpha: 1))
            context.fill(CGRect(x: 250, y: 180, width: 200, height: 50))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 270, y: 205, width: 110, height: 3))
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testLargeBubbleDoesNotBecomePageBackground() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 25, y: 85, width: 450, height: 230))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            for row in 0..<6 {
                context.fill(CGRect(x: 50, y: 105 + row * 30, width: 340, height: 3))
            }
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testTallClippedBubbleCanAuthorizeVisibleText() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 60, y: 0, width: 360, height: 400))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            for row in 0..<12 {
                context.fill(CGRect(x: 80, y: 15 + row * 30, width: 300, height: 3))
            }
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testPaleGreenBubbleWithTextTextureIsNotAWhiteLinkCard() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 239.0 / 255, green: 248.0 / 255,
                                         blue: 238.0 / 255, alpha: 1))
            context.fill(CGRect(x: 60, y: 120, width: 350, height: 90))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            for row in 0..<3 {
                context.fill(CGRect(x: 80, y: 145 + row * 17, width: 290, height: 2))
            }
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testDenseDarkGlyphsDoNotMakePlainBubbleALinkCard() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1))
            context.fill(CGRect(x: 60, y: 120, width: 350, height: 95))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 95, y: 145, width: 280, height: 4))
            context.fill(CGRect(x: 240, y: 160, width: 35, height: 35))
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testCardThumbnailNearMiddleIsStillAOneCard() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1))
            context.fill(CGRect(x: 60, y: 60, width: 360, height: 220))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 235, y: 130, width: 68, height: 68))
            context.setFillColor(CGColor(red: 0.48, green: 0.38, blue: 0.92, alpha: 1))
            context.fill(CGRect(x: 256, y: 154, width: 20, height: 20))
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.linkCard])
    }

    func testTallTexturedPictureIsClassifiedAsImage() {
        let image = fixture { context in
            for row in 0..<250 {
                for column in 0..<135 {
                    context.setFillColor(CGColor(red: row.isMultiple(of: 3) ? 0.84 : 0.45,
                                                 green: column.isMultiple(of: 3) ? 0.73 : 0.55,
                                                 blue: 0.38, alpha: 1))
                    context.fill(CGRect(x: 65 + column, y: 75 + row, width: 1, height: 1))
                }
            }
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.image])
    }
    func testLocalCardVetoesOverlappingGPTTextSuggestion() {
        let bounds = CGRect(x: 0.12, y: 0.2, width: 0.5, height: 0.25)
        let suggested = VisibleMessageClassification(bounds: bounds, kind: .textMessage,
                                                      confidence: 0.9, source: .gptVision)
        let card = VisibleMessageClassification(bounds: bounds, kind: .linkCard,
                                                 confidence: 0.8, source: .localLayout)
        XCTAssertEqual(LocalMessageClassifier.reconcile([suggested], with: [card]).map(\.kind), [.linkCard])
    }

    func testOneLocalBubbleReplacesTwoGPTTextFragments() {
        let whole = CGRect(x: 0.12, y: 0.2, width: 0.6, height: 0.3)
        let fragments = [CGRect(x: 0.12, y: 0.36, width: 0.6, height: 0.14),
                         CGRect(x: 0.12, y: 0.2, width: 0.6, height: 0.14)]
            .map { VisibleMessageClassification(bounds: $0, kind: .textMessage,
                                                 confidence: 0.9, source: .gptVision) }
        let local = VisibleMessageClassification(bounds: whole, kind: .textMessage,
                                                 confidence: 0.8, source: .localLayout)
        XCTAssertEqual(LocalMessageClassifier.reconcile(fragments, with: [local]).map(\.bounds), [whole])
    }
    func testPlainBubbleIsAutomaticallyAuthorizedButPatternedCardIsNot() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 60, y: 40, width: 330, height: 115))
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 83, y: 90, width: 170, height: 3))
            context.fill(CGRect(x: 83, y: 115, width: 210, height: 3))

            for row in 0..<12 {
                for column in 0..<20 {
                    context.setFillColor(CGColor(gray: (row + column).isMultiple(of: 2) ? 0.35 : 0.72, alpha: 1))
                    context.fill(CGRect(x: 60 + column * 16, y: 220 + row * 8, width: 16, height: 8))
                }
            }
        }
        let regions = LocalMessageClassifier.classify(image)
        XCTAssertEqual(regions.filter(\.authorizesTextOCR).count, 1)
        XCTAssertTrue(regions.contains { $0.kind == .image || $0.kind == .unknown })
        let text = regions.first(where: \.authorizesTextOCR)!
        XCTAssertEqual(text.bounds.minX, 0.12, accuracy: 0.02)
        XCTAssertEqual(text.bounds.minY, 0.10, accuracy: 0.02)
    }

    func testBlankPageNeverAuthorizesOCR() {
        let image = fixture { _ in }
        XCTAssertFalse(LocalMessageClassifier.classify(image).contains(where: \.authorizesTextOCR))
    }

    func testNestedQuoteCardIsLeftForReview() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 60, y: 50, width: 330, height: 150))
            context.setFillColor(CGColor(red: 0.87, green: 0.89, blue: 0.91, alpha: 1))
            context.fill(CGRect(x: 75, y: 65, width: 300, height: 58))
        }
        XCTAssertFalse(LocalMessageClassifier.classify(image).contains(where: \.authorizesTextOCR))
    }

    func testUniformOutgoingGreenBubbleIsRecognized() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.58, green: 0.91, blue: 0.42, alpha: 1))
            context.fill(CGRect(x: 250, y: 180, width: 200, height: 50))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 270, y: 205, width: 110, height: 3))
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).filter(\.authorizesTextOCR).count, 1)
    }

    func testCardWithEmbeddedPhotoDoesNotAuthorizeBodyOCR() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.92, green: 0.93, blue: 0.94, alpha: 1))
            context.fill(CGRect(x: 55, y: 70, width: 365, height: 210))
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 75, y: 240, width: 250, height: 3))
            for row in 0..<50 {
                for column in 0..<50 {
                    context.setFillColor(CGColor(red: row.isMultiple(of: 2) ? 0.18 : 0.85,
                                                 green: column.isMultiple(of: 2) ? 0.35 : 0.68,
                                                 blue: 0.54, alpha: 1))
                    context.fill(CGRect(x: 340 + column, y: 90 + row, width: 1, height: 1))
                }
            }
        }
        let regions = LocalMessageClassifier.classify(image)
        XCTAssertFalse(regions.contains(where: \.authorizesTextOCR))
        XCTAssertTrue(regions.contains { $0.kind == .linkCard })
    }

    func testTexturedPictureIsClassifiedAsImageWithoutOCR() {
        let image = fixture { context in
            for row in 0..<180 {
                for column in 0..<170 {
                    context.setFillColor(CGColor(gray: (row / 8 + column / 8).isMultiple(of: 2) ? 0.18 : 0.65,
                                                 alpha: 1))
                    context.fill(CGRect(x: 65 + column, y: 90 + row, width: 1, height: 1))
                }
            }
        }
        let regions = LocalMessageClassifier.classify(image)
        XCTAssertEqual(regions.filter { $0.kind == .image }.count, 1)
        XCTAssertFalse(regions.contains(where: \.authorizesTextOCR))
    }

    func testPaleLinkPreviewInsetIsAOneCardEvenWithoutColorfulPhoto() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.90, green: 0.90, blue: 0.91, alpha: 1))
            context.fill(CGRect(x: 60, y: 60, width: 360, height: 220))
            context.setFillColor(CGColor(red: 0.94, green: 0.94, blue: 0.94, alpha: 1))
            context.fill(CGRect(x: 330, y: 145, width: 60, height: 60))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 80, y: 245, width: 200, height: 3))
        }
        let regions = LocalMessageClassifier.classify(image)
        XCTAssertEqual(regions.map(\.kind), [.linkCard])
        XCTAssertFalse(regions.contains(where: \.authorizesTextOCR))
    }

    func testDenseChineseGlyphsInsideLongBubbleRemainText() {
        let image = fixture { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 60, y: 60, width: 360, height: 120))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            for row in 0..<4 {
                context.fill(CGRect(x: 80, y: 78 + row * 24, width: 310, height: 2))
            }
            for y in 90..<155 {
                for x in 245..<350 where (x + y).isMultiple(of: 3) == false {
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).map(\.kind), [.textMessage])
    }

    func testPanelColoredCornersDoNotTurnWhitePageIntoOneUnknownRegion() {
        let image = fixture { context in
            context.setFillColor(CGColor(gray: 0.75, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 15, height: 400))
            context.fill(CGRect(x: 485, y: 0, width: 15, height: 400))
            context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 65, y: 80, width: 300, height: 110))
        }
        XCTAssertEqual(LocalMessageClassifier.classify(image).filter(\.authorizesTextOCR).count, 1)
    }

    private func fixture(draw: (CGContext) -> Void) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: 500, height: 400, bitsPerComponent: 8,
                                bytesPerRow: 0, space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
        draw(context)
        return context.makeImage()!
    }
}
