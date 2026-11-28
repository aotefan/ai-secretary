import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class ChatMessageParserTests: XCTestCase {
    private let fixtureDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testDirectChatAssignsMeAndSessionPersonWithVisibleTime() {
        let blocks = [
            block("14:28", x: 0.45, y: 0.90, width: 0.10),
            block("能周五交付吗？", x: 0.08, y: 0.78, width: 0.38),
            block("我确认一下", x: 0.62, y: 0.66, width: 0.28)
        ]
        let messages = ChatMessageParser.parse(
            blocks: blocks,
            session: direct("张总"),
            capturedAt: Date(timeIntervalSince1970: 0)
        )

        XCTAssertEqual(messages.map(\.content), ["能周五交付吗？", "我确认一下"])
        XCTAssertEqual(messages.map(\.direction), [.incoming, .outgoing])
        XCTAssertEqual(messages[0].sender,
                       MessageField(value: "张总", confidence: .inferred, source: .session))
        XCTAssertEqual(messages[1].sender,
                       MessageField(value: "我", confidence: .confirmed, source: .layout))
        XCTAssertEqual(messages[0].time,
                       MessageField(value: "14:28", confidence: .confirmed, source: .ocr))
        XCTAssertEqual(messages[1].time,
                       MessageField(value: "14:28", confidence: .inferred, source: .inherited))
    }

    func testNoVisibleTimeUsesCaptureTimeAsInferred() {
        let messages = ChatMessageParser.parse(
            blocks: [block("收到", x: 0.64, y: 0.7, width: 0.2)],
            session: direct("张总"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages[0].time.confidence, .inferred)
        XCTAssertEqual(messages[0].time.source, .captureTime)
        XCTAssertFalse(messages[0].time.value.isEmpty)
    }

    func testWideRightAlignedGroupMessageIsMine() {
        let messages = ChatMessageParser.parse(
            blocks: [block("这是一条比较长的我发出去的消息", x: 0.18, y: 0.76, width: 0.72)],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].direction, .outgoing)
        XCTAssertEqual(messages[0].sender.value, "我")
    }

    func testRightAlignedMessageTimeIsMetadata() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("23:06", x: 0.80, y: 0.88, width: 0.12, height: 0.025),
                block("这是我发出去的一条较长消息", x: 0.18, y: 0.78, width: 0.72)
            ],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["这是我发出去的一条较长消息"])
        XCTAssertEqual(messages.first?.sender.value, "我")
        XCTAssertEqual(messages.first?.time,
                       MessageField(value: "23:06", confidence: .confirmed, source: .ocr))
    }

    func testQuotedTextWithSpeakerPrefixIsBodyNotNickname() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("李总：明天再说", x: 0.08, y: 0.90, width: 0.20, height: 0.025),
                block("收到，我来跟进", x: 0.08, y: 0.84, width: 0.30)
            ],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["李总：明天再说\n收到，我来跟进"])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1])
        XCTAssertFalse(messages.contains { $0.sender.confidence == .confirmed })
    }

    func testGroupNicknameUsesSmallerTextThanMessage() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.10, height: 0.025),
                block("方案我看过了", x: 0.08, y: 0.84, width: 0.32)
            ],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["方案我看过了"])
        XCTAssertEqual(messages[0].sender,
                       MessageField(value: "张总", confidence: .confirmed, source: .ocr))
    }

    func testScreenshotNicknameSlightlySmallerAndLeftOfBubbleIsSender() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("群友", x: 0.083, y: 0.442, width: 0.029, height: 0.018),
                block("这是一条群聊消息", x: 0.094, y: 0.400,
                      width: 0.254, height: 0.020)
            ],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["这是一条群聊消息"])
        XCTAssertEqual(messages.first?.sender.value, "群友")
    }

    func testCroppedScreenshotNicknameGapStillLinksToBubble() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("Member-A", x: 0.116, y: 0.75, width: 0.067, height: 0.024),
                block("@同事 这条消息能看到吗", x: 0.138, y: 0.68,
                      width: 0.337, height: 0.030)
            ],
            session: group("摩登家庭*每日打卡学习"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["@同事 这条消息能看到吗"])
        XCTAssertEqual(messages.first?.sender.value, "Member-A")
    }

    func testSmallQuoteLineAlignedWithBodyIsNotNickname() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("引用标题", x: 0.094, y: 0.40, width: 0.12, height: 0.016),
                block("引用正文", x: 0.094, y: 0.36, width: 0.12, height: 0.024)
            ],
            session: group("海沧千亿俱乐部"), capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["引用标题\n引用正文"])
        XCTAssertEqual(messages.first?.sender.value, "未确定人物")
    }

    func testGroupBubbleWithParagraphGapsAndOverlappingOCRLinesStaysOneMessage() throws {
        let image = try XCTUnwrap(messageImage(bubbles: [CGRect(x: 120, y: 20, width: 680, height: 370)]))
        let messages = ChatMessageParser.parse(
            blocks: [
                block("群友", x: 0.121, y: 0.416, width: 0.20, height: 0.026),
                block("第一段第一行", x: 0.142, y: 0.338, width: 0.63, height: 0.045),
                block("第一段第二行", x: 0.138, y: 0.307, width: 0.40, height: 0.036),
                block("第二段第一行", x: 0.147, y: 0.220, width: 0.60, height: 0.038),
                block("第二段第二行", x: 0.144, y: 0.187, width: 0.18, height: 0.028),
                block("第三段", x: 0.144, y: 0.102, width: 0.48, height: 0.034),
                block("第四段", x: 0.144, y: 0.028, width: 0.55, height: 0.028)
            ],
            session: group("示例群"), capturedAt: fixtureDate, messageImage: image
        )

        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?.sender.value, "群友")
        XCTAssertEqual(messages.first?.content,
                       "第一段第一行\n第一段第二行\n第二段第一行\n第二段第二行\n第三段\n第四段")
        XCTAssertEqual(messages.first?.sourceBlockIndexes, [1, 2, 3, 4, 5, 6])
    }

    func testTwoGroupBubblesStaySeparateDespiteSimilarTextGap() throws {
        let image = try XCTUnwrap(messageImage(bubbles: [
            CGRect(x: 120, y: 320, width: 680, height: 90),
            CGRect(x: 120, y: 200, width: 680, height: 80)
        ]))
        let messages = ChatMessageParser.parse(
            blocks: [
                block("群友", x: 0.12, y: 0.43, width: 0.10, height: 0.025),
                block("第一条", x: 0.14, y: 0.35, width: 0.30, height: 0.04),
                block("第二条", x: 0.14, y: 0.24, width: 0.30, height: 0.04)
            ],
            session: group("示例群"), capturedAt: fixtureDate, messageImage: image
        )

        XCTAssertEqual(messages.map(\.content), ["第一条", "第二条"])
    }

    func testTimeShapedFragmentInBodyRowRemainsContent() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("时间是", x: 0.08, y: 0.80, width: 0.30),
                block("14:28", x: 0.43, y: 0.80, width: 0.10),
                block("收到", x: 0.64, y: 0.66, width: 0.20)
            ],
            session: direct("张总"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["时间是", "14:28", "收到"])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1, 2])
        XCTAssertTrue(messages.allSatisfy { $0.time.source == .captureTime })
        XCTAssertEqual(messages.last?.time.confidence, .inferred)
    }

    func testTimeShapedFragmentBeforeSameRowBodyRemainsContent() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("14:28", x: 0.43, y: 0.80, width: 0.10),
                block("开始", x: 0.58, y: 0.80, width: 0.20),
                block("收到", x: 0.08, y: 0.66, width: 0.30)
            ],
            session: direct("张总"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["14:28", "开始", "收到"])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1, 2])
        XCTAssertTrue(messages.allSatisfy { $0.time.source == .captureTime })
    }

    func testTimeShapedFragmentContinuingBodyRunRemainsContent() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("这段正文下一行是时间", x: 0.08, y: 0.86, width: 0.44),
                block("14:28", x: 0.43, y: 0.80, width: 0.10),
                block("收到", x: 0.64, y: 0.66, width: 0.20)
            ],
            session: direct("张总"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["这段正文下一行是时间", "14:28", "收到"])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1, 2])
        XCTAssertTrue(messages.allSatisfy { $0.time.source == .captureTime })
    }

    func testGroupNicknameIsConfirmedAndCloseContinuationInheritsSender() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("方案我看过了", x: 0.08, y: 0.84, width: 0.32),
                block("周五前可以", x: 0.08, y: 0.74, width: 0.28)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["方案我看过了", "周五前可以"])
        XCTAssertEqual(messages[0].sender,
                       MessageField(value: "张总", confidence: .confirmed, source: .ocr))
        XCTAssertEqual(messages[1].sender,
                       MessageField(value: "张总", confidence: .inferred, source: .inherited))
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [1, 2])
    }

    func testConsecutiveNicknameCandidatesPreserveShortMessageContent() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("收到", x: 0.08, y: 0.84, width: 0.12),
                block("我下午发完整版本", x: 0.08, y: 0.78, width: 0.32)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["收到\n我下午发完整版本"])
        XCTAssertEqual(messages[0].sender,
                       MessageField(value: "张总", confidence: .confirmed, source: .ocr))
        XCTAssertNotEqual(messages[0].sender.value, "收到")
        XCTAssertEqual(messages[0].sourceBlockIndexes, [1, 2])
    }

    func testEstablishedShortContentRunCannotBecomeNickname() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("收到", x: 0.08, y: 0.84, width: 0.12),
                block("明天", x: 0.08, y: 0.78, width: 0.12),
                block("我下午发完整版本", x: 0.08, y: 0.72, width: 0.32)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["收到\n明天\n我下午发完整版本"])
        XCTAssertEqual(messages[0].sender,
                       MessageField(value: "张总", confidence: .confirmed, source: .ocr))
        XCTAssertEqual(messages[0].sourceBlockIndexes, [1, 2, 3])
    }

    func testSeparatedNicknameStartsNewSenderAfterContentRun() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("收到", x: 0.08, y: 0.84, width: 0.12),
                block("李总", x: 0.07, y: 0.70, width: 0.12, height: 0.025),
                block("好的", x: 0.08, y: 0.64, width: 0.12)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["收到", "好的"])
        XCTAssertEqual(messages.map(\.sender), [
            MessageField(value: "张总", confidence: .confirmed, source: .ocr),
            MessageField(value: "李总", confidence: .confirmed, source: .ocr)
        ])
        XCTAssertEqual(messages.map(\.sourceBlockIndexes), [[1], [3]])
    }

    func testGroupScreenshotStartingMidMessagePreservesShortBodyLine() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("第一段较长正文", x: 0.08, y: 0.90, width: 0.32),
                block("明天", x: 0.08, y: 0.84, width: 0.12),
                block("第三段较长正文", x: 0.08, y: 0.78, width: 0.32)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["第一段较长正文\n明天\n第三段较长正文"])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1, 2])
        XCTAssertFalse(messages.contains { $0.sender.value == "明天" && $0.sender.confidence == .confirmed })
    }

    func testTimeLabelBreaksGroupSenderInheritance() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("先按方案做", x: 0.08, y: 0.84, width: 0.30),
                block("昨天 16:20", x: 0.44, y: 0.74, width: 0.12),
                block("这条没有昵称", x: 0.08, y: 0.66, width: 0.32)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["先按方案做", "这条没有昵称"])
        XCTAssertEqual(messages[0].sender.value, "张总")
        XCTAssertEqual(messages[1].sender,
                       MessageField(value: "未确定人物", confidence: .inferred, source: .layout))
        XCTAssertEqual(messages[1].time,
                       MessageField(value: "昨天 16:20", confidence: .confirmed, source: .ocr))
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [1, 3])
    }

    func testLargeVerticalGapBreaksGroupSenderInheritance() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("先按方案做", x: 0.08, y: 0.84, width: 0.30),
                block("这条距离很远", x: 0.08, y: 0.40, width: 0.32)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["先按方案做", "这条距离很远"])
        XCTAssertEqual(messages[0].sender.value, "张总")
        XCTAssertEqual(messages[1].sender,
                       MessageField(value: "未确定人物", confidence: .inferred, source: .layout))
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [1, 2])
    }

    func testOutgoingMessageBreaksGroupSenderInheritance() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("张总", x: 0.07, y: 0.90, width: 0.12, height: 0.025),
                block("先按方案做", x: 0.08, y: 0.84, width: 0.30),
                block("好的", x: 0.68, y: 0.70, width: 0.24),
                block("这条没有新昵称", x: 0.08, y: 0.58, width: 0.34)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.direction), [.incoming, .outgoing, .incoming])
        XCTAssertEqual(messages[0].sender.value, "张总")
        XCTAssertEqual(messages[1].sender,
                       MessageField(value: "我", confidence: .confirmed, source: .layout))
        XCTAssertEqual(messages[2].sender,
                       MessageField(value: "未确定人物", confidence: .inferred, source: .layout))
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [1, 2, 3])
    }

    func testNearbySameSideLinesMergeButSeparateBubblesDoNot() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("这是第一行", x: 0.08, y: 0.90, width: 0.32),
                block("这是第二行", x: 0.09, y: 0.836, width: 0.30),
                block("另一个气泡", x: 0.08, y: 0.73, width: 0.30)
            ],
            session: direct("张总"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["这是第一行\n这是第二行", "另一个气泡"])
        XCTAssertEqual(messages.map(\.sourceBlockIndexes), [[0, 1], [2]])
    }

    func testUnclassifiedBlocksArePreservedAsUnknownMessages() {
        let messages = ChatMessageParser.parse(
            blocks: [
                block("中间文本", x: 0.46, y: 0.90, width: 0.06),
                block("另一条中间文本", x: 0.47, y: 0.76, width: 0.06)
            ],
            session: group("项目群"),
            capturedAt: fixtureDate
        )

        XCTAssertEqual(messages.map(\.content), ["中间文本", "另一条中间文本"])
        XCTAssertEqual(messages.map(\.direction), [.unknown, .unknown])
        XCTAssertEqual(messages.flatMap(\.sourceBlockIndexes), [0, 1])
    }

    private func block(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                       height: CGFloat = 0.04) -> RecognizedBlock {
        RecognizedBlock(text: text, confidence: 0.95,
                        bounds: CGRect(x: x, y: y, width: width, height: height))
    }

    private func messageImage(bubbles: [CGRect]) -> CGImage? {
        guard let context = CGContext(data: nil, width: 1000, height: 1000, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
        context.setFillColor(CGColor(gray: 0.93, alpha: 1))
        for bubble in bubbles { context.fill(bubble) }
        return context.makeImage()
    }

    private func direct(_ name: String) -> SessionDescriptor {
        SessionDescriptor(
            type: .direct,
            displayName: name,
            localSessionID: UUID(uuidString: "00000000-0000-0000-0000-000000000042")!,
            externalID: nil,
            identitySource: .screenHeader,
            confidence: 0.95
        )
    }

    private func group(_ name: String) -> SessionDescriptor {
        SessionDescriptor(
            type: .group,
            displayName: name,
            localSessionID: UUID(uuidString: "00000000-0000-0000-0000-000000000043")!,
            externalID: nil,
            identitySource: .screenHeader,
            confidence: 0.95
        )
    }
}
