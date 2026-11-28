import XCTest
@testable import CopilotRuntime

final class LongMessageTextMergerTests: XCTestCase {
    func testOverlappingVisiblePagesBecomeOneMessage() {
        let first = "开头说明。各位家长请注意今晚的排练时间和准备事项，孩子们已经取得很大进步。"
        let second = "今晚的排练时间和准备事项，孩子们已经取得很大进步。明天请带齐衣服和鞋子。"
        XCTAssertEqual(LongMessageTextMerger.append(first, next: second),
                       "开头说明。各位家长请注意今晚的排练时间和准备事项，孩子们已经取得很大进步。明天请带齐衣服和鞋子。")
    }

    func testPagesWithoutReliableOverlapAreNotGuessedTogether() {
        XCTAssertNil(LongMessageTextMerger.append("第一条独立消息。", next: "第二条独立消息。"))
    }
}
