import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class ChatLayoutTests: XCTestCase {
    func testFallbackHeaderExcludesTrailingTextFromAThirtyFivePercentSidebar() throws {
        let image = try XCTUnwrap(makeWindow(sidebarX: 315))
        let header = try XCTUnwrap(ImageCropper.crop(image, to: ChatLayout.manualSuggestion.headerRegion))

        XCTAssertLessThanOrEqual(header.width, 585,
            "An empty chat must not take a clipped sidebar preview as its conversation title")
    }

    func testWideOutgoingBubbleNearBottomDoesNotBecomeComposerBoundary() throws {
        let width = 900, height = 600
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.65, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 56, width: width, height: 2))
        context.fill(CGRect(x: 0, y: height - 581, width: width, height: 2))
        context.setFillColor(CGColor(red: 0.65, green: 0.94, blue: 0.65, alpha: 1))
        context.fill(CGRect(x: 170, y: height - 501, width: 650, height: 60))

        let layout = try XCTUnwrap(ChatLayoutDetector.detect(try XCTUnwrap(context.makeImage())))
        XCTAssertEqual(layout.messageRegion.minY, 1 - (580.0 / 600.0), accuracy: 0.035)
    }

    func testMediaEdgeDoesNotMasqueradeAsSidebarInStandaloneChat() throws {
        let image = try XCTUnwrap(makeStandaloneWindow())
        let layout = try XCTUnwrap(ChatLayoutDetector.detect(image))

        XCTAssertEqual(layout.messageRegion.minX, 0, accuracy: 0.025)
        XCTAssertEqual(layout.headerRegion.minY, 1 - (55.0 / 600.0), accuracy: 0.035)
        XCTAssertEqual(layout.messageRegion.minY, 1 - (470.0 / 600.0), accuracy: 0.035)
        XCTAssertGreaterThanOrEqual(layout.confidence, ChatLayout.minimumAutomaticConfidence)
    }
    func testDetectsVariableSidebarAndSeparatesHeaderMessageComposer() throws {
        for sidebarX in [220, 310] {
            let image = try XCTUnwrap(makeWindow(sidebarX: sidebarX))
            let layout = try XCTUnwrap(ChatLayoutDetector.detect(image))

            XCTAssertEqual(layout.headerRegion.minX, CGFloat(sidebarX) / 900, accuracy: 0.025)
            XCTAssertEqual(layout.headerRegion.minY, 1 - (110.0 / 600.0), accuracy: 0.035)
            XCTAssertEqual(layout.messageRegion.maxY, layout.headerRegion.minY, accuracy: 0.001)
            XCTAssertEqual(layout.messageRegion.minY, 1 - (470.0 / 600.0), accuracy: 0.035)
            XCTAssertEqual(layout.composerRegion.maxY, layout.messageRegion.minY, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(layout.confidence, ChatLayout.minimumAutomaticConfidence)
        }
    }

    func testRejectsWindowWithoutStableRegionBoundaries() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: colorSpace,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        XCTAssertNil(ChatLayoutDetector.detect(try XCTUnwrap(context.makeImage())))
    }

    func testCropUsesVisionBottomLeftCoordinates() throws {
        let image = try XCTUnwrap(makeWindow(sidebarX: 240))
        let region = CGRect(x: 240.0 / 900.0, y: 130.0 / 600.0,
                            width: 660.0 / 900.0, height: 360.0 / 600.0)
        let crop = try XCTUnwrap(ImageCropper.crop(image, to: region))

        XCTAssertEqual(crop.width, 660)
        XCTAssertEqual(crop.height, 360)
    }

    private func makeWindow(sidebarX: Int) -> CGImage? {
        let width = 900
        let height = 600
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: sidebarX, height: height))
        context.setFillColor(CGColor(gray: 0.42, alpha: 1))
        context.fill(CGRect(x: sidebarX - 1, y: 0, width: 2, height: height))
        // CGContext uses bottom-left coordinates: these are top-down y=110 and y=470.
        context.fill(CGRect(x: sidebarX, y: height - 111, width: width - sidebarX, height: 2))
        context.fill(CGRect(x: sidebarX, y: height - 471, width: width - sidebarX, height: 2))
        return context.makeImage()
    }

    private func makeStandaloneWindow() -> CGImage? {
        let width = 900
        let height = 600
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.35, alpha: 1))
        context.fill(CGRect(x: 120, y: 210, width: 380, height: 210))
        context.setFillColor(CGColor(gray: 0.20, alpha: 1))
        context.fill(CGRect(x: 80, y: height - 145, width: 740, height: 35))
        context.setFillColor(CGColor(gray: 0.42, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 56, width: width, height: 2))
        context.fill(CGRect(x: 0, y: height - 471, width: width, height: 2))
        return context.makeImage()
    }
}
