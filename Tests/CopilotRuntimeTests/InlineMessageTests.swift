import AppKit
import XCTest
@testable import CopilotRuntime

final class InlineMessageTests: XCTestCase {
    @MainActor func testProjectionCacheReusesSnapshotAndRefreshesCorrectionsAndSession() {
        let cache = ArchiveConversationProjectionCache()
        let sessionID = UUID()
        var input = archivedMessage(sessionID: sessionID, text: "测试消息")
        let first = cache.snapshot(for: [input], session: nil)
        XCTAssertTrue(first === cache.snapshot(for: [input], session: nil))
        input.senderCorrection = "修正姓名"
        let edited = cache.snapshot(for: [input], session: nil)
        XCTAssertFalse(first === edited)
        XCTAssertEqual(edited.messages.first?.sender.value, "修正姓名")
        let session = SessionDescriptor(type: .group, displayName: "测试群",
            localSessionID: sessionID, externalID: nil, identitySource: .screenHeader, confidence: 0.8)
        XCTAssertFalse(edited === cache.snapshot(for: [input], session: session))
        XCTAssertTrue(cache.snapshot(for: [], session: nil).messages.isEmpty)
    }

    func testLargeDistinctArchiveProjectionDoesNotBlockInteraction() {
        let sessionID = UUID(), now = Date()
        let messages = (0..<300).map { index in
            archivedMessage(sessionID: sessionID,
                text: "第\(index)条消息：" + String(repeating: "这是独立的合成消息用于检查长会话响应速度。", count: 6),
                capturedAt: now.addingTimeInterval(Double(index)))
        }
        let start = Date()
        let projected = ArchiveConversationProjection.messages(messages)
        let elapsed = Date().timeIntervalSince(start)
        // Broad ceiling: one projection must not freeze the main thread for seconds.
        XCTAssertLessThan(elapsed, 1.0, "Archive projection stalled for \(elapsed) seconds")
        XCTAssertFalse(projected.isEmpty)
    }

    func testUnifiedTimelinePlacesCurrentMediaBetweenArchivedMessagesWithoutRepeatingText() {
        let old = UUID(), first = UUID(), second = UUID(), new = UUID()
        let visibleFirst = UUID(), visibleSecond = UUID(), media = UUID()
        let entries = UnifiedConversationOrder.entries(
            archived: [old, first, second, new],
            current: [(visibleFirst, true), (media, false), (visibleSecond, true)],
            archiveID: [visibleFirst: first, visibleSecond: second])

        XCTAssertEqual(entries, [.archived(old), .archived(first), .current(media),
                                 .archived(second), .archived(new)])
    }

    func testUnifiedTimelineKeepsUnsavedCurrentTextAndCurrentViewportAnchor() {
        let old = UUID(), saved = UUID(), visibleSaved = UUID(), unsaved = UUID()
        let entries = UnifiedConversationOrder.entries(
            archived: [old, saved], current: [(visibleSaved, true), (unsaved, true)],
            archiveID: [visibleSaved: saved])

        XCTAssertEqual(entries, [.archived(old), .archived(saved), .current(unsaved)])
        XCTAssertEqual(UnifiedConversationOrder.focusID(entries: entries,
            current: [visibleSaved, unsaved], archiveID: [visibleSaved: saved]), unsaved)
    }

    func testCurrentMediaStaysNextToFollowingSavedTextAfterOldArchive() {
        let old = UUID(), middle = UUID(), visibleText = UUID()
        let video1 = UUID(), video2 = UUID()
        let entries = UnifiedConversationOrder.entries(
            archived: [old, middle],
            current: [(video1, false), (video2, false), (visibleText, true)],
            archiveID: [visibleText: middle])

        XCTAssertEqual(entries, [.archived(old), .current(video1),
                                 .current(video2), .archived(middle)])
        XCTAssertEqual(UnifiedConversationOrder.focusID(entries: entries,
            current: [video1, video2, visibleText], archiveID: [visibleText: middle]), middle)
    }

    func testViewportFocusFallsBackToVisibleRowWhenSavedRowIsMissing() {
        let saved = UUID(), visible = UUID()
        let entries = UnifiedConversationOrder.entries(
            archived: [], current: [(visible, true)], archiveID: [visible: saved])

        XCTAssertEqual(entries, [.current(visible)])
        XCTAssertEqual(UnifiedConversationOrder.focusID(entries: entries,
            current: [visible], archiveID: [visible: saved]), visible)
    }

    func testSuccessfulCopyReplacesPreviousClipboard() {
        let pasteboard = NSPasteboard(name: .init("InlineMessageTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        seedClipboard(pasteboard)

        XCTAssertTrue(MessageClipboardWriter.copy("新正文", to: pasteboard))

        XCTAssertEqual(pasteboard.string(forType: .string), "新正文")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        XCTAssertNil(pasteboard.data(forType: .html))
        XCTAssertNil(pasteboard.data(forType: .init("test.custom-data")))
    }

    func testFailedCopyRestoresAllPreviousClipboardItemsAndTypes() {
        let pasteboard = NSPasteboard(name: .init("InlineMessageTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        seedClipboard(pasteboard)
        let previous = clipboardContents(pasteboard)

        XCTAssertFalse(MessageClipboardWriter.copy("新正文", to: pasteboard, writeString: { _, _ in false }))

        XCTAssertEqual(clipboardContents(pasteboard), previous)
    }

    func testFailedCopyDoesNotOverwriteConcurrentExternalClipboardChange() {
        let pasteboard = NSPasteboard(name: .init("InlineMessageTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        seedClipboard(pasteboard)

        XCTAssertFalse(MessageClipboardWriter.copy("新正文", to: pasteboard, writeString: { board, _ in
            board.clearContents()
            XCTAssertTrue(board.setString("其他应用的新内容", forType: .string))
            return false
        }))

        XCTAssertEqual(pasteboard.string(forType: .string), "其他应用的新内容")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        XCTAssertNil(pasteboard.data(forType: .html))
    }

    private func seedClipboard(_ pasteboard: NSPasteboard) {
        let first = NSPasteboardItem()
        XCTAssertTrue(first.setString("旧正文", forType: .string))
        XCTAssertTrue(first.setData(Data("<b>旧正文</b>".utf8), forType: .html))
        let second = NSPasteboardItem()
        XCTAssertTrue(second.setData(Data([0x00, 0x01, 0xFE, 0xFF]), forType: .init("test.custom-data")))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([first, second]))
    }

    private func clipboardContents(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
    }

    func testBothInferredAndOCRConfirmedFieldsCanBeCorrected() {
        let inferred = message()
        let confirmed = message(confidence: .confirmed)
        for field: EditableMessageField in [.sender, .time] {
            XCTAssertTrue(InlineMessageEditState.canEdit(inferred, field: field))
            XCTAssertTrue(InlineMessageEditState.canEdit(confirmed, field: field))
        }
    }

    func testUncertaintyActionSelectsExactlyOneField() {
        var edit = InlineMessageEditState()
        let message = message()
        edit.begin(message: message, field: .sender)
        XCTAssertEqual(edit.selection?.messageID, message.id)
        XCTAssertEqual(edit.selection?.field, .sender)
        XCTAssertEqual(edit.draft, message.sender.value)
        edit.begin(message: message, field: .time)
        XCTAssertEqual(edit.selection?.field, .time)
        XCTAssertEqual(edit.draft, message.time.value)
    }

    func testConfirmedFieldCanStartEditing() {
        var edit = InlineMessageEditState()
        edit.begin(message: message(confidence: .confirmed), field: .sender)
        XCTAssertEqual(edit.selection?.field, .sender)
    }

    func testReturnCommitsTrimmedTextOnceDespiteSubsequentFocusLoss() {
        var edit = InlineMessageEditState()
        let message = message()
        var values: [String] = []
        edit.begin(message: message, field: .sender)
        edit.draft = "  小林\n"
        edit.submit { id, field, value in
            XCTAssertEqual(id, message.id)
            XCTAssertEqual(field, .sender)
            values.append(value)
        }
        edit.loseFocus { _, _, value in values.append(value) }
        XCTAssertEqual(values, ["小林"])
        XCTAssertNil(edit.selection)
    }

    func testFocusLossCommitsTrimmedNonemptyTextExactlyOnce() {
        var edit = InlineMessageEditState()
        var values: [String] = []
        edit.begin(message: message(), field: .time)
        edit.draft = "  10:30  "
        edit.loseFocus { _, field, value in
            XCTAssertEqual(field, .time)
            values.append(value)
        }
        edit.loseFocus { _, _, value in values.append(value) }
        XCTAssertEqual(values, ["10:30"])
    }

    func testEscapeCancelsBeforeFocusCleanupWithoutMutation() {
        var edit = InlineMessageEditState()
        edit.begin(message: message(), field: .sender)
        edit.draft = "不应保存"
        edit.cancel()
        edit.loseFocus { _, _, _ in XCTFail("Escape must not commit on focus loss") }
        edit.submit { _, _, _ in XCTFail("Cancelled edit must not submit") }
        XCTAssertNil(edit.selection)
    }

    func testEmptyEditsNeverMutateMessage() {
        var edit = InlineMessageEditState()
        edit.begin(message: message(), field: .sender)
        edit.draft = " \n "
        edit.submit { _, _, _ in XCTFail("Empty edit must not submit") }
        edit.begin(message: message(), field: .time)
        edit.draft = " \n "
        edit.loseFocus { _, _, _ in XCTFail("Empty edit must not commit") }
        XCTAssertNil(edit.selection)
    }

    func testNewResultClearsEditButSameResultKeepsDraft() {
        var edit = InlineMessageEditState()
        let first = Date(timeIntervalSince1970: 100)
        edit.reset(for: first)
        edit.begin(message: message(), field: .sender)
        edit.draft = "正在输入"
        edit.reset(for: first)
        XCTAssertNotNil(edit.selection)
        XCTAssertEqual(edit.draft, "正在输入")
        edit.reset(for: first.addingTimeInterval(1))
        XCTAssertNil(edit.selection)
        XCTAssertEqual(edit.draft, "")
        edit.loseFocus { _, _, _ in XCTFail("Old edit must not modify the new result") }
    }

    func testClearingResultClearsEditWithoutMutation() {
        var edit = InlineMessageEditState()
        edit.reset(for: Date())
        edit.begin(message: message(), field: .time)
        edit.reset(for: nil)
        XCTAssertNil(edit.selection)
        edit.loseFocus { _, _, _ in XCTFail("Cleared result must not receive an old edit") }
    }

    func testArchivedRowsUseStoredOrderAndHumanCorrections() {
        let sessionID = UUID()
        let first = archivedMessage(sessionID: sessionID, text: "旧消息")
        var second = archivedMessage(sessionID: sessionID, text: "新消息")
        second.senderCorrection = "言爸"
        second.timeCorrection = "昨天 08:52"

        let rows = ArchiveConversationProjection.messages([first, second])

        XCTAssertEqual(rows.map(\.content), ["旧消息", "新消息"])
        XCTAssertEqual(rows[1].sender.value, "言爸")
        XCTAssertEqual(rows[1].sender.source, .manual)
        XCTAssertEqual(rows[1].time.value, "昨天 08:52")
        XCTAssertEqual(rows[1].time.source, .manual)
    }

    func testLongNearDuplicateFromAdjacentCaptureAppearsOnceButShortReplyRemains() {
        let sessionID = UUID()
        let first = archivedMessage(sessionID: sessionID,
            text: "各位家长请注意今晚排练时间，衣服鞋子准备好后拍照上传小管家。")
        let duplicate = archivedMessage(sessionID: sessionID,
            text: "各位家长请注意今晚排练时间，衣服鞋子准备好后拍照上传小管家",
            capturedAt: first.capturedAt.addingTimeInterval(60))
        let shortOne = archivedMessage(sessionID: sessionID, text: "收到")
        let shortTwo = archivedMessage(sessionID: sessionID, text: "收到")

        let visible = ArchiveConversationProjection.messages([first, duplicate, shortOne, shortTwo])

        XCTAssertEqual(visible.map(\.content), [first.contentRaw, "收到", "收到"])
        XCTAssertEqual(ArchiveConversationProjection.canonicalIDs([first, duplicate])[duplicate.id], first.id)
    }

    func testLongIdenticalMessageRecapturedAfterAnHourAppearsOnce() {
        let sessionID = UUID()
        let text = "祝兄弟和家人中秋快乐，团圆美满，健康平安，一切如意"
        let first = archivedMessage(sessionID: sessionID, text: text)
        let repeated = archivedMessage(sessionID: sessionID, text: text,
            capturedAt: first.capturedAt.addingTimeInterval(2 * 60 * 60))
        XCTAssertEqual(ArchiveConversationProjection.messages([first, repeated]).map(\.content), [text])
    }

    func testMediumMessageWithOneCharacterOCRDriftAppearsOnceAcrossScrollCaptures() {
        let sessionID = UUID()
        let now = Date()
        let first = archivedMessage(sessionID: sessionID,
            text: "这ceo百分百是在百度吃过苦头的。。", capturedAt: now)
        let drift = archivedMessage(sessionID: sessionID,
            text: "这ceo百分百是在百度吃过苦头。。", capturedAt: now.addingTimeInterval(20))
        let repeated = archivedMessage(sessionID: sessionID,
            text: first.contentRaw, capturedAt: now.addingTimeInterval(40))

        XCTAssertEqual(ArchiveConversationProjection.messages([first, drift, repeated]).map(\.content),
                       [first.contentRaw])
        XCTAssertEqual(ArchiveConversationProjection.canonicalIDs([first, drift, repeated])[drift.id], first.id)
        XCTAssertTrue(VisibleMessageSimilarity.likelySameCapture(first, drift))
    }

    func testMediumOCRDriftDoesNotMergeDifferentSpeakersOrShortReplies() {
        let sessionID = UUID()
        let now = Date()
        let first = archivedMessage(sessionID: sessionID,
            text: "这ceo百分百是在百度吃过苦头的。。", capturedAt: now)
        let second = ArchivedMessage(id: UUID(), sessionID: sessionID, direction: .incoming,
            senderRaw: "另一个人", senderCorrection: nil, timeRaw: first.timeRaw,
            timeOCRConfirmed: false, timeCorrection: nil, timeResolvedAt: nil,
            capturedAt: now.addingTimeInterval(20), contentRaw: "这ceo百分百是在百度吃过苦头。。",
            kind: .textMessage, sourcePage: 0, sourceBlockIndexes: [], dedupeState: .unresolved,
            firstSeenAt: now, lastSeenAt: now, senderConfidence: .inferred,
            senderSource: .layout, timeSource: .captureTime)
        XCTAssertFalse(VisibleMessageSimilarity.likelySameCapture(first, second))
        let short = archivedMessage(sessionID: sessionID, text: "收到", capturedAt: now)
        let anotherShort = archivedMessage(sessionID: sessionID, text: "收到", capturedAt: now.addingTimeInterval(20))
        XCTAssertFalse(VisibleMessageSimilarity.likelySameCapture(short, anotherShort))
    }

    func testRepeatedShortSequenceAppearsOnceWithoutCollapsingStandaloneReply() {
        let sessionID = UUID()
        let now = Date()
        let first = archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now)
        let second = archivedMessage(sessionID: sessionID, text: "AI漫剧制作六部曲", capturedAt: now)
        let repeatedFirst = archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now.addingTimeInterval(60))
        let repeatedSecond = archivedMessage(sessionID: sessionID, text: "AI漫剧制作六部曲", capturedAt: now.addingTimeInterval(60))
        let separate = archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now.addingTimeInterval(120))

        let archived = [first, second, repeatedFirst, repeatedSecond, separate]
        XCTAssertEqual(ArchiveConversationProjection.messages(archived).map(\.content),
                       ["@所有人", "AI漫剧制作六部曲", "@所有人"])
        XCTAssertEqual(ArchiveConversationProjection.canonicalIDs(archived)[repeatedFirst.id], first.id)
    }

    func testOldGroupArchiveDoesNotPresentGroupTitleAsSpeaker() {
        let sessionID = UUID()
        let input = ArchivedMessage(id: UUID(), sessionID: sessionID, direction: .incoming,
            senderRaw: "【中】帧境 AI 创收（", senderCorrection: nil, timeRaw: "21:36",
            timeOCRConfirmed: false, timeCorrection: nil, timeResolvedAt: nil,
            capturedAt: Date(), contentRaw: "AI漫剧制作六部曲", kind: .textMessage,
            sourcePage: 0, sourceBlockIndexes: [], dedupeState: .unresolved,
            firstSeenAt: Date(), lastSeenAt: Date(), senderConfidence: .inferred,
            senderSource: .session, timeSource: .captureTime)
        let session = SessionDescriptor(type: .group, displayName: "【中】帧境 AI 创收",
            localSessionID: sessionID, externalID: nil, identitySource: .screenHeader, confidence: 0.8)
        XCTAssertEqual(ArchiveConversationProjection.messages([input], session: session).first?.sender.value,
                       "未确定人物")
    }

    func testShortPageOverlapRequiresTwoDistinctConsecutiveMessages() {
        let sessionID = UUID()
        let now = Date()
        let prior = [archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now),
                     archivedMessage(sessionID: sessionID, text: "AI漫剧制作六部曲", capturedAt: now)]
        let observed = [archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now.addingTimeInterval(30)),
                        archivedMessage(sessionID: sessionID, text: "AI漫剧制作六部曲", capturedAt: now.addingTimeInterval(30))]
        XCTAssertEqual(VisibleMessageSimilarity.repeatedSequences(reference: prior, observed: observed),
                       [observed[0].id: prior[0].id, observed[1].id: prior[1].id])
        XCTAssertTrue(VisibleMessageSimilarity.repeatedSequences(reference: prior,
            observed: [observed[0]]).isEmpty)
        let sameScreen = [archivedMessage(sessionID: sessionID, text: "@所有人", capturedAt: now),
                          archivedMessage(sessionID: sessionID, text: "AI漫剧制作六部曲", capturedAt: now)]
        XCTAssertTrue(VisibleMessageSimilarity.repeatedSequences(reference: prior,
            observed: sameScreen).isEmpty)
    }

    private func archivedMessage(sessionID: UUID, text: String, capturedAt now: Date = Date()) -> ArchivedMessage {
        return ArchivedMessage(id: UUID(), sessionID: sessionID, direction: .incoming,
            senderRaw: "未确定人物", senderCorrection: nil, timeRaw: "08:52",
            timeOCRConfirmed: false, timeCorrection: nil, timeResolvedAt: nil,
            capturedAt: now, contentRaw: text, kind: .textMessage, sourcePage: 0,
            sourceBlockIndexes: [], dedupeState: .unresolved,
            firstSeenAt: now, lastSeenAt: now, senderConfidence: .inferred,
            senderSource: .layout, timeSource: .captureTime)
    }

    private func message(confidence: MessageFieldConfidence = .inferred) -> ChatMessage {
        ChatMessage(id: UUID(), sender: MessageField(value: "未确定人物", confidence: confidence, source: .layout),
                    time: MessageField(value: "10:00", confidence: confidence, source: .captureTime),
                    content: "正文", direction: .unknown, sourceBlockIndexes: [0])
    }
}
