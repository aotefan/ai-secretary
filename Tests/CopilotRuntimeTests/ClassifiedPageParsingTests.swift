import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class ClassifiedPageParsingTests: XCTestCase {
    func testAllLinesInsideOneBubbleBecomeOneOutgoingMessage() {
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.2, y: 0.1, width: 0.65, height: 0.3),
                                                  kind: .textMessage, confidence: 0.8, source: .localLayout)
        let blocks = [
            RecognizedBlock(text: "众筹：纪主任·9月15号线下课", confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.31, width: 0.5, height: 0.025)),
            RecognizedBlock(text: "10小时录音+字幕+手册，后面会同步线下复盘课", confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.23, width: 0.58, height: 0.025)),
            RecognizedBlock(text: "88 红包 新玩法！速来现货", confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.14, width: 0.5, height: 0.025))]
        let messages = ChatMessageParser.parse(blocks: blocks, session: nil, capturedAt: Date(),
                                               regions: [region])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].sender.value, "我")
        XCTAssertEqual(messages[0].content, blocks.map(\.text).joined(separator: "\n"))
    }

    func testWrappedOCRLinesJoinWordsButKeepParagraphsAndListItems() {
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.2, y: 0.1, width: 0.65, height: 0.7),
                                                  kind: .textMessage, confidence: 0.8, source: .localLayout)
        let lines = ["你单位应按季报送财务会计报表（包括：资产负债", "表、利润表、现金流量表），且不可报空白或零申", "报。但你公司存在下列问题：", "未报送《资产负债表》，未报送《利润表》，未", "报送《现金流量表》"]
        let blocks = lines.enumerated().map { offset, text in
            RecognizedBlock(text: text, confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.70 - CGFloat(offset) * 0.04,
                                           width: 0.55, height: 0.03))
        }
        let message = ChatMessageParser.parse(blocks: blocks, session: nil,
                                              capturedAt: Date(), regions: [region]).first
        XCTAssertEqual(message?.content, "你单位应按季报送财务会计报表（包括：资产负债表、利润表、现金流量表），且不可报空白或零申报。但你公司存在下列问题：\n未报送《资产负债表》，未报送《利润表》，未报送《现金流量表》")
    }

    func testNoticeTitleRemainsSeparateFromFollowingCompanyName() {
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.2, y: 0.1, width: 0.65, height: 0.4),
                                                  kind: .textMessage, confidence: 0.8, source: .localLayout)
        let blocks = [
            RecognizedBlock(text: "【丰泽区税务局】<整改通知>", confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.40, width: 0.4, height: 0.03)),
            RecognizedBlock(text: "泉州严小选科技有限公司", confidence: 1,
                            bounds: CGRect(x: 0.23, y: 0.36, width: 0.4, height: 0.03))
        ]
        XCTAssertEqual(ChatMessageParser.parse(blocks: blocks, session: nil,
            capturedAt: Date(), regions: [region]).first?.content,
            "【丰泽区税务局】<整改通知>\n泉州严小选科技有限公司")
    }

    func testGroupNicknameAndVisibleTimeAttachToFollowingBubble() {
        let image = VisibleMessageClassification(bounds: CGRect(x: 0.12, y: 0.7, width: 0.3, height: 0.2),
                                                 kind: .image, confidence: 0.8, source: .localLayout)
        let text = VisibleMessageClassification(bounds: CGRect(x: 0.13, y: 0.3, width: 0.67, height: 0.2),
                                                kind: .textMessage, confidence: 0.8, source: .localLayout)
        let card = VisibleMessageClassification(bounds: CGRect(x: 0.13, y: 0.02, width: 0.5, height: 0.15),
                                                kind: .linkCard, confidence: 0.8, source: .localLayout)
        let metadata = [
            RecognizedBlock(text: "昨天 08:52", confidence: 1,
                            bounds: CGRect(x: 0.44, y: 0.62, width: 0.12, height: 0.02)),
            RecognizedBlock(text: "言爸", confidence: 1,
                            bounds: CGRect(x: 0.14, y: 0.52, width: 0.05, height: 0.02)),
            RecognizedBlock(text: "04:51", confidence: 1,
                            bounds: CGRect(x: 0.46, y: 0.24, width: 0.08, height: 0.02))]
        let session = SessionDescriptor(type: .group, displayName: "海沧千亿俱乐部",
                                        localSessionID: UUID(), externalID: nil,
                                        identitySource: .screenHeader, confidence: 1)
        let messages = ChatMessageParser.parse(blocks: [RecognizedBlock(text: "正文", confidence: 1,
            bounds: CGRect(x: 0.17, y: 0.40, width: 0.3, height: 0.03))],
            session: session, capturedAt: Date(), regions: [image, text, card], metadataBlocks: metadata)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].sender.value, "言爸")
        XCTAssertEqual(messages[0].time.value, "昨天 08:52")
        XCTAssertEqual(messages[0].time.confidence, .confirmed)
    }
}
