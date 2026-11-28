import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class VisibleHistoryPageBuilderTests: XCTestCase {
    func testOnlyRecognizedChatTextIsArchivedWithSessionAndEvidence() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 80, height: 80,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let session = SessionDescriptor(type: .group, displayName: "测试群", localSessionID: UUID(),
                                        externalID: nil, identitySource: .screenHeader, confidence: 1)
        let target = WindowCaptureTarget(pid: 42, identity: UUID(), appName: "WeChat",
            bundleID: "com.tencent.xinWeChat", title: "测试群", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let message = ChatMessage(id: UUID(), sender: .init(value: "小王", confidence: .confirmed,
            source: .ocr), time: .init(value: "今天 10:00", confidence: .confirmed,
            source: .ocr), content: "您好", direction: .incoming, sourceBlockIndexes: [0])
        let context = WorkContext(target: target, capturedAt: capturedAt, session: session,
            messages: [message], blocks: [], classifications: [
                .init(bounds: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                      kind: .image, confidence: 0.8, source: .localLayout)
            ], cardPreviews: [.init(regionID: UUID(), text: "卡片预览")])
        let page = try XCTUnwrap(VisibleHistoryPageBuilder.make(context, messageImage: image, index: 3))
        XCTAssertEqual(page.messages.count, 1)
        XCTAssertEqual(page.messages[0].contentRaw, "您好")
        XCTAssertEqual(page.messages[0].sessionID, session.localSessionID)
        XCTAssertEqual(page.messages[0].sourcePage, 3)
        XCTAssertEqual(page.confirmedTimeLabels, ["今天 10:00"])
        XCTAssertFalse(page.messages[0].contentRaw.contains("卡片预览"))
        XCTAssertEqual(page.imageSignature.count, 64 * 64 * 4)
    }
}
