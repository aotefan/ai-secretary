import XCTest
import AppKit
@testable import CopilotRuntime

enum OCRFixture {
    @MainActor static func image(text: String = "客户需求  Price 1200") -> CGImage {
        let image = NSImage(size: NSSize(width: 900, height: 160))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 900, height: 160).fill()
        (text as NSString).draw(at: NSPoint(x: 30, y: 60), withAttributes: [
            .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black
        ])
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}

final class OCRProviderTests: XCTestCase {
    @MainActor func testColorEmojiMaskKeepsSmallBubbleOCRResponsive() async throws {
        let image = OCRFixture.image(text: "🎯【主题】今天练习AI广告制作")
        let maskStart = Date()
        let mask = MessageBodyColorMask.make(image)
        let elapsed = Date().timeIntervalSince(maskStart)
        XCTAssertNotNil(mask)
        XCTAssertLessThan(elapsed, 1.0, "Color emoji masking is delaying each message OCR")
    }
    @MainActor func testColoredEmojiBeforeHeadingDoesNotLeaveOCRResidue() async throws {
        let image = OCRFixture.image(text: "🎯【主题】今天练习AI广告制作")
        let body = try await OCRProvider.recognizeMessageBody(image)
        let text = body.map(\.text).joined()
        XCTAssertTrue(text.hasPrefix("【主题】"), "Colored emoji left OCR residue before the heading")
        XCTAssertTrue(text.contains("今天练习AI广告制作"))
    }
    func testBodySanitizerOmitsEmojiButPreservesSurroundingText() {
        XCTAssertEqual(MessageBodyTextSanitizer.clean("@所有人 各位家长好❤️🌹今天排练♪"),
                       "@所有人 各位家长好今天排练")
    }
    func testMessageMaskRemovesWarmEmojiPixelsAndKeepsBlueTextAndGreenBubble() throws {
        let context = CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.6, green: 0.9, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
        context.setFillColor(CGColor(red: 0.95, green: 0.18, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 12, height: 12))
        context.setFillColor(CGColor(red: 0.15, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 65, y: 20, width: 12, height: 12))
        let result = try XCTUnwrap(MessageBodyColorMask.make(context.makeImage()!))
        let bitmap = NSBitmapImageRep(cgImage: result.image)
        let warm = try XCTUnwrap(bitmap.colorAt(x: 25, y: 35)?.usingColorSpace(.deviceRGB))
        let blue = try XCTUnwrap(bitmap.colorAt(x: 70, y: 35)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(warm.greenComponent, 0.75)
        XCTAssertGreaterThan(blue.blueComponent, 0.8)
    }
    @MainActor func testRecognizesGeneratedChineseAndEnglishWithoutFiles() async throws {
        let blocks = try await OCRProvider.recognize(OCRFixture.image())
        let text = blocks.map(\.text).joined(separator: " ")
        XCTAssertTrue(text.contains("客户需求"), "Missing synthetic Chinese text")
        XCTAssertTrue(text.contains("1200"), "Missing synthetic digits")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Price"))
        XCTAssertTrue(blocks.allSatisfy { (0...1).contains($0.confidence) && !$0.bounds.isEmpty })
    }
}
