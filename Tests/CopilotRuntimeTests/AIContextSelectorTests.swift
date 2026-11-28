import XCTest
@testable import CopilotRuntime

final class AIContextSelectorTests: XCTestCase {
    func testMixedDatesUseOneRecencyPolicySoOlderNeverOutranksNewer() throws {
        let old = try syncPageWithEvidence(syncPage(["旧要求"], sender: "甲"), fields: [
            "timeResolvedAt": 1000.0]).messages
        let recent = syncPage(["较新但没有解析日期"], sender: "乙").messages
        let target = try syncPageWithEvidence(syncPage(["本轮"], sender: "丙"), fields: [
            "timeResolvedAt": 1000.0 + 86400]).messages
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(target)[0],
            history: [], messages: target, maxCharacters: 6000, archiveHistory: old + recent)
        XCTAssertLessThan(try XCTUnwrap(context.recencyWeights[old[0].id]),
                          try XCTUnwrap(context.recencyWeights[recent[0].id]))
    }

    func testArchiveHistoryUsesSavedAnchorAndExcludesFutureAndOtherSessions() {
        let old = syncPage(["先发预算"], sender: "甲").messages
        let anchor = syncPage(["预算改成分项"], sender: "乙").messages
        let future = syncPage(["后来的取消要求"], sender: "丙").messages
        let foreign = syncPage(["其他会话"], session: UUID()).messages
        let current = syncPage(["预算改成分项"], sender: "乙").messages
        let history = AIArchiveHistory.prior(stored: old + foreign + anchor + future,
            current: current, archiveIDs: [current[0].id: anchor[0].id], sessionID: syncSession)
        XCTAssertEqual(history.map(\.id), old.map(\.id))
        XCTAssertTrue(AIArchiveHistory.prior(stored: old + anchor, current: current,
            archiveIDs: [:], sessionID: syncSession).isEmpty, "Unanchored observations must not invent chronology")
    }

    func testNewerArchiveHasMoreWeightAndCaptureTimeDoesNotMakeOldTextNew() throws {
        let old = try syncPageWithEvidence(syncPage(["旧要求"], sender: "甲"), fields: [
            "timeResolvedAt": 1000.0, "capturedAt": 9_999_999.0]).messages
        let recent = try syncPageWithEvidence(syncPage(["较近要求"], sender: "乙"), fields: [
            "timeResolvedAt": 1000.0 + 86400 * 6, "capturedAt": 100.0]).messages
        let target = try syncPageWithEvidence(syncPage(["本轮要求"], sender: "丙"), fields: [
            "timeResolvedAt": 1000.0 + 86400 * 7]).messages
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(target)[0],
            history: [], messages: target, maxCharacters: 6000, archiveHistory: old + recent)
        XCTAssertEqual(context.sourceMessageIDs, (old + recent + target).map(\.id))
        XCTAssertLessThan(try XCTUnwrap(context.recencyWeights[old[0].id]),
                          try XCTUnwrap(context.recencyWeights[recent[0].id]))
        XCTAssertEqual(context.recencyWeights[target[0].id], 1)
        XCTAssertEqual(context.archiveMessageCount, 2)
        XCTAssertNotNil(context.requestState["recencyPolicy"])
        XCTAssertTrue(context.text.contains("同会话归档"))
    }

    func testUserBackgroundIsExplicitBoundedAndSeparateFromObservedMessages() throws {
        let messages = syncPage(["这件事还记得吗？"]).messages
        let background = ConversationBackground(relationship: " 同事 ", facts: "约好了周五确认", goal: "先澄清再承诺")
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(messages)[0],
            history: [], messages: messages, maxCharacters: 6000, background: background)
        let state = context.requestState
        let supplied = try XCTUnwrap(state["background"] as? [String: String])
        XCTAssertEqual(supplied["relationship"], "同事")
        XCTAssertEqual(supplied["facts"], "约好了周五确认")
        XCTAssertEqual(supplied["goal"], "先澄清再承诺")
        XCTAssertFalse(context.text.contains("约好了周五确认"))
        XCTAssertEqual(context.sourceMessageIDs, messages.map(\.id))
        let empty = AIContextSelector.select(target: SpeakingRoundBuilder.build(messages)[0],
            history: [], messages: messages, maxCharacters: 6000)
        XCTAssertNil(empty.requestState["background"])
        let oversized = ConversationBackground(relationship: String(repeating: "关", count: 100),
            facts: String(repeating: "事", count: 3000), goal: String(repeating: "目", count: 1000))
        XCTAssertLessThanOrEqual(oversized.relationship.count, 40)
        XCTAssertLessThanOrEqual(oversized.facts.count, 2000)
        XCTAssertLessThanOrEqual(oversized.goal.count, 300)
    }

    func testWhitespaceOCRTimeRemainsUnconfirmed() throws {
        let page = try syncPageWithEvidence(syncPage(["消息"]), fields: [
            "timeRaw": " \t\n ", "timeOCRConfirmed": true, "timeSource": "ocr"
        ])
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(page.messages)[0],
                                               history: [], messages: page.messages, maxCharacters: 6000)
        XCTAssertTrue(context.text.contains("时间未确认"))
        XCTAssertFalse(context.text.contains("时间已确认"))
    }

    func testOnlyPriorSameSessionRoundsAreSelectedInArchiveOrder() {
        let old = syncPage(["旧消息"], sender: "甲").messages
        let recent = syncPage(["近消息"], sender: "乙").messages
        let current = syncPage(["目标一", "目标二"], sender: "丙").messages
        let future = syncPage(["后续消息"], sender: "丁").messages
        let other = syncPage(["路演大会"], session: UUID()).messages
        let messages = old + recent + current + future + other
        let rounds = SpeakingRoundBuilder.build(messages)
        let context = AIContextSelector.select(target: rounds[2], history: rounds.reversed(), messages: messages, maxCharacters: 6000)
        XCTAssertEqual(context.sourceMessageIDs, (old + recent + current).map(\.id))
        XCTAssertEqual(context.sourceFingerprints, [rounds[0].id: rounds[0].fingerprint, rounds[1].id: rounds[1].fingerprint, rounds[2].id: rounds[2].fingerprint])
        XCTAssertFalse(context.text.contains("路演大会"))
        XCTAssertFalse(context.text.contains("后续消息"))
        XCTAssertTrue(context.canRequest)
        XCTAssertEqual(context.coverage, .partial)
        XCTAssertTrue(context.text.contains("上下文可能不完整"))
    }

    func testDropsOldestWholeRoundsAndKeepsTargetWithin6000Characters() {
        let oldest = syncPage([String(repeating: "旧", count: 4000)], sender: "甲").messages
        let recent = syncPage([String(repeating: "近", count: 1000)], sender: "乙").messages
        let target = syncPage([String(repeating: "本", count: 1000), "目标末尾"], sender: "丙").messages
        let messages = oldest + recent + target
        let rounds = SpeakingRoundBuilder.build(messages)
        let context = AIContextSelector.select(target: rounds[2], history: rounds, messages: messages, maxCharacters: 6000, coverage: .complete)
        XCTAssertEqual(context.sourceMessageIDs, (recent + target).map(\.id))
        XCTAssertTrue(context.wasTruncated)
        XCTAssertTrue(context.canRequest)
        XCTAssertTrue(context.text.contains("目标末尾"))
        XCTAssertLessThanOrEqual(context.text.count, 6000)
    }

    func testOversizedTargetAndMissingTargetBlockRequests() {
        let messages = syncPage([String(repeating: "本", count: 6001), "末尾"]).messages
        let target = SpeakingRoundBuilder.build(messages)[0]
        for limit in [6000, 0, -1] {
            let context = AIContextSelector.select(target: target, history: [], messages: messages, maxCharacters: limit)
            XCTAssertFalse(context.canRequest)
            XCTAssertEqual(context.blockedReason, "本轮过长，需人工缩小范围")
            XCTAssertTrue(context.text.isEmpty)
        }
        let missing = AIContextSelector.select(target: target, history: [], messages: Array(messages.prefix(1)), maxCharacters: 10000)
        XCTAssertFalse(missing.canRequest)
        XCTAssertTrue(missing.text.isEmpty)
    }

    func testMediaIsOnlyTypeLabelAndUncertaintyRemainsVisible() throws {
        for (kind, label) in [
            ("image", "[图片]"), ("video", "[视频]"), ("file", "[文件]"),
            ("link_card", "[链接卡片]"), ("mini_program", "[小程序]"),
            ("sticker", "[表情]"), ("voice", "[语音]"),
            ("system_message", "[系统消息]"),
            ("merged_chat_record", "[合并聊天记录]"),
            ("quoted_message", "[引用消息]"), ("unknown", "[未知]")
        ] {
            let page = try syncPageWithEvidence(syncPage(["不应传送的媒体路径及识别猜测"]), fields: [
                "kind": kind, "senderConfidence": "inferred", "senderSource": "session",
                "timeSource": "captureTime", "timeOCRConfirmed": false
            ])
            let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(page.messages)[0], history: [], messages: page.messages, maxCharacters: 6000)
            XCTAssertTrue(context.text.contains(label))
            XCTAssertFalse(context.text.contains("不应传送"))
            XCTAssertTrue(context.text.contains("人物未确认"))
            XCTAssertTrue(context.text.contains("时间未确认"))
            XCTAssertTrue(context.text.contains(page.messages[0].id.uuidString))
        }
    }

    func testUncertainRelativeTimeBoundaryRemainsVisibleEvenWithConfirmedFields() throws {
        let first = syncPage(["昨天观察"], time: "今天 10:00").messages
        let later = try syncPageWithEvidence(syncPage(["今天观察"], time: "今天 10:00"), fields: [
            "capturedAt": first[0].capturedAt.timeIntervalSinceReferenceDate + 86400
        ]).messages
        let messages = first + later
        let rounds = SpeakingRoundBuilder.build(messages)
        let context = AIContextSelector.select(target: rounds[1], history: [], messages: messages, maxCharacters: 6000, coverage: .complete)
        XCTAssertTrue(context.text.contains("轮次需核对"))
    }
}
