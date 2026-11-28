import XCTest
@testable import CopilotRuntime

final class ContextTests: XCTestCase {
    let target = WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
                                     bundleID: "com.tencent.xinWeChat", title: "Fixture",
                                     frame: CGRect(x: 100, y: 100, width: 600, height: 400))

    func testDirectChatTitleDropsRoleBadgeForSpeakerName() {
        let title = SessionTitleParser.parse(blocks: [RecognizedBlock(
            text: "林跃宗 @腾讯云高级客户经理", confidence: 1,
            bounds: CGRect(x: 0.02, y: 0.3, width: 0.36, height: 0.2))])
        XCTAssertEqual(title?.displayName, "林跃宗")
        XCTAssertEqual(title?.type, .direct)
    }

    func testMatchesOnlyCorrectProcessFrameAndTitle() throws {
        let candidates = [
            CaptureCandidate(id: 1, pid: 99, title: "Fixture", frame: target.frame),
            CaptureCandidate(id: 2, pid: 42, title: "Other", frame: target.frame),
            CaptureCandidate(id: 3, pid: 42, title: "Fixture", frame: target.frame.offsetBy(dx: 20, dy: 0)),
            CaptureCandidate(id: 4, pid: 42, title: "Fixture", frame: target.frame)
        ]
        XCTAssertEqual(try WindowMatcher.match(target: target, candidates: candidates), 4)
    }

    func testRejectsAmbiguousMatchInsteadOfFirstWindow() {
        let candidates = [1, 2].map { CaptureCandidate(id: UInt32($0), pid: 42, title: "Fixture", frame: target.frame) }
        XCTAssertThrowsError(try WindowMatcher.match(target: target, candidates: candidates)) {
            XCTAssertEqual($0 as? ContextFailure, .ambiguousWindow)
        }
    }

    func testRejectsMissingWindow() {
        XCTAssertThrowsError(try WindowMatcher.match(target: target, candidates: [])) {
            XCTAssertEqual($0 as? ContextFailure, .noWindow)
        }
    }

    func testMissingScreenTitleCanMatchUniquePIDAndGeometry() throws {
        XCTAssertEqual(try WindowMatcher.match(target: target, candidates: [
            CaptureCandidate(id: 4, pid: 42, title: nil, frame: target.frame)
        ]), 4)
    }

    func testWeChatTitleChangeStillMatchesUniqueWindowAtSameFrame() throws {
        XCTAssertEqual(try WindowMatcher.match(target: target, candidates: [
            CaptureCandidate(id: 8, pid: 42, title: "2026级一年4班家长交流群", frame: target.frame)
        ]), 8)
    }

    func testContentUsesTopToBottomThenLeftToRightAndDropsEmptyBlocks() throws {
        let context = WorkContext(target: target, capturedAt: Date(timeIntervalSince1970: 0), blocks: [
            block("bottom", x: 0, y: 0.1), block("right", x: 0.6, y: 0.8),
            block("left", x: 0.1, y: 0.8), block("  ", x: 0.1, y: 0.9)
        ])
        XCTAssertEqual(context.content, "left\nright\nbottom")
        XCTAssertEqual(context.blocks.count, 3)
        let json = try context.json()
        XCTAssertTrue(json.contains("1970-01-01T00:00:00Z"))
        XCTAssertTrue(json.contains("bundle_id"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(WorkContext.self, from: Data(json.utf8)), context)
        XCTAssertEqual(context.source, "window_ocr")
    }

    func testLegacyJSONWithoutSessionStillDecodes() throws {
        let json = #"{"app":"微信","bundle_id":"com.tencent.xinWeChat","window":"微信","timestamp":"1970-01-01T00:00:00Z","source":"window_ocr","content":"旧内容","blocks":[]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let context = try decoder.decode(WorkContext.self, from: Data(json.utf8))
        XCTAssertNil(context.session)
        XCTAssertEqual(context.content, "旧内容")
        XCTAssertEqual(context.classifications, [])
        XCTAssertEqual(context.recognitionCoverage, .partial)
    }

    func testClassificationsAndCoverageRoundTripWithoutAddingBodyText() throws {
        let item = VisibleMessageClassification(bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                 kind: .image, confidence: 0.9, source: .humanConfirmed)
        for coverage in [SyncCoverage.complete, .partial] {
            let context = WorkContext(target: target, capturedAt: Date(timeIntervalSince1970: 0),
                                      blocks: [], classifications: [item], recognitionCoverage: coverage)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(WorkContext.self, from: Data(try context.json().utf8))
            XCTAssertEqual(decoded, context)
            XCTAssertEqual(decoded.classifications, [item])
            XCTAssertEqual(decoded.recognitionCoverage, coverage)
            XCTAssertEqual(decoded.content, "")
        }
    }

    func testStructuredMessagesRoundTripWithEvidenceAndConfidence() throws {
        let message = ChatMessage(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            sender: MessageField(value: "张总", confidence: .inferred, source: .session),
            time: MessageField(value: "14:30", confidence: .confirmed, source: .ocr),
            content: "周五前能交吗？",
            direction: .incoming,
            sourceBlockIndexes: [1, 2]
        )
        let blocks = [block("周五前能交吗？", x: 0.1, y: 0.8)]
        let context = WorkContext(target: target, capturedAt: Date(timeIntervalSince1970: 0),
                                  messages: [message], blocks: blocks)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WorkContext.self, from: Data(try context.json().utf8))

        XCTAssertEqual(decoded.messages, [message])
        XCTAssertEqual(decoded.blocks, blocks)
        XCTAssertEqual(decoded.content, "周五前能交吗？")
    }

    func testLegacyJSONWithoutMessagesDecodesToEmptyMessages() throws {
        let json = #"{"app":"微信","bundle_id":"com.tencent.xinWeChat","window":"微信","timestamp":"1970-01-01T00:00:00Z","source":"window_ocr","content":"旧内容","blocks":[]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WorkContext.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.messages, [])
        XCTAssertEqual(decoded.content, "旧内容")
    }

    private func block(_ text: String, x: CGFloat, y: CGFloat) -> RecognizedBlock {
        RecognizedBlock(text: text, confidence: 0.9, bounds: CGRect(x: x, y: y, width: 0.2, height: 0.05))
    }
}
