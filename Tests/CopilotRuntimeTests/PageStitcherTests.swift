import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class PageStitcherTests: XCTestCase {
    func testVisibleOverlapRejectsConflictingCorrectionsAndResolvedDates() throws {
        let newer = syncPage(["B", "C", "D"])
        let older = syncPage(["A", "B", "C"])
        for fields: [String: Any] in [
            ["senderCorrection": "另一人"], ["timeCorrection": "2026-09-23 11:00"]
        ] {
            let corrected = try syncPageWithEvidence(older, fields: fields)
            XCTAssertNil(MessageAnchor.adjacentVisible(older: corrected.messages, newer: newer.messages))
            XCTAssertNil(MessageAnchor.adjacentVisible(older: older.messages,
                newer: try syncPageWithEvidence(newer, fields: fields).messages))
        }
        let oldResolved = try syncPageWithEvidence(older, fields: ["timeResolvedAt": 1000])
        let newResolved = try syncPageWithEvidence(newer, fields: ["timeResolvedAt": 2000])
        XCTAssertNil(MessageAnchor.adjacentVisible(older: oldResolved.messages, newer: newResolved.messages))
        XCTAssertEqual(MessageAnchor.adjacentVisible(older: oldResolved.messages, newer: newer.messages), 2)
    }

    func testVisibleOverlapRejectsConflictingIdentityAndVisibleTime() throws {
        let newer = syncPage(["B", "C", "D"])
        let older = syncPage(["A", "B", "C"])
        XCTAssertEqual(MessageAnchor.adjacentVisible(older: older.messages, newer: newer.messages), 2)
        for fields: [String: Any] in [
            ["senderRaw": "另一人"], ["senderRaw": "未确定人物"],
            ["direction": "unknown"], ["direction": "outgoing"],
            ["sessionID": UUID().uuidString], ["timeRaw": "2026-09-23 11:00"]
        ] {
            let conflicting = try syncPageWithEvidence(older, fields: fields)
            XCTAssertNil(MessageAnchor.adjacentVisible(older: conflicting.messages, newer: newer.messages))
        }
    }

    func testVisibleOverlapRejectsSingleRepeatedAndAmbiguousRuns() {
        for (older, newer) in [
            (["旧消息", "收到"], ["收到", "新消息"]),
            (["旧消息", "收到", "收到"], ["收到", "收到", "新消息"]),
            (["A", "B", "A", "B"], ["A", "B", "新消息"])
        ] {
            XCTAssertNil(MessageAnchor.adjacentVisible(older: syncPage(older).messages,
                newer: syncPage(newer).messages))
        }
    }

    func testParserConfirmedThenInheritedTimeCanAnchorWithoutPromotingEvidence() throws {
        let newer = try parsedSyncPage(["B", "C", "D"])
        let older = try parsedSyncPage(["A", "B", "C"])
        XCTAssertEqual(newer.messages.map(\.timeOCRConfirmed), [true, false, false])
        XCTAssertEqual(newer.messages.map(\.timeSource), [.ocr, .inherited, .inherited])
        var stitcher = PageStitcher()
        _ = stitcher.append(newer)
        let result = stitcher.append(older)
        XCTAssertEqual(result.newMessages.map(\.contentRaw), ["A"])
        XCTAssertEqual(result.overlaps.count, 2)
        XCTAssertFalse(stitcher.messages.last!.timeOCRConfirmed)
    }

    func testConcreteButInferredSenderNeverAnchors() throws {
        for source in ["session", "inherited"] {
            let newer = try syncPageWithEvidence(syncPage(["B", "C", "D"]), fields: ["senderConfidence": "inferred", "senderSource": source])
            let older = try syncPageWithEvidence(syncPage(["A", "B", "C"]), fields: ["senderConfidence": "inferred", "senderSource": source])
            var stitcher = PageStitcher(archived: newer.messages)
            _ = stitcher.append(newer)
            let result = stitcher.append(older)
            XCTAssertEqual(result.newMessages.count, 3)
            XCTAssertEqual(result.overlaps.count, 0)
            XCTAssertEqual(result.possibleDuplicate.intersection(Set(older.messages.map(\.id))).count, 2)
        }
    }

    func testInheritedTimeWithoutConfirmedRootAndCaptureTimeCannotAnchor() throws {
        for source in ["inherited", "captureTime"] {
            let newer = try syncPageWithEvidence(syncPage(["B", "C", "D"]), fields: ["timeOCRConfirmed": false, "timeSource": source])
            let older = try syncPageWithEvidence(syncPage(["A", "B", "C"]), fields: ["timeOCRConfirmed": false, "timeSource": source])
            var stitcher = PageStitcher()
            _ = stitcher.append(newer)
            XCTAssertEqual(stitcher.append(older).newMessages.count, 3)
        }
    }

    func testInheritedTimeCannotBorrowRootFromAnotherCapture() throws {
        let page = try parsedSyncPage(["A", "B", "C"])
        let root = try syncPageWithEvidence(page, fields: ["capturedAt": page.capturedAt.timeIntervalSinceReferenceDate - 60]).messages[0]
        let separated = ObservedPage(id: page.id, capturedAt: page.capturedAt,
                                     messages: [root] + page.messages.dropFirst(),
                                     confirmedTimeLabels: page.confirmedTimeLabels, imageSignature: Data())
        var stitcher = PageStitcher()
        _ = stitcher.append(separated)
        XCTAssertEqual(stitcher.append(separated).newMessages.count, 3)
    }

    func testAmbiguousRunCannotBecomeUniqueByDiscardingMissingTimeEvidence() throws {
        let valid = syncPage(["A", "B"])
        let invalid = try syncPageWithEvidence(syncPage(["A", "B"]), fields: ["timeSource": "captureTime", "timeOCRConfirmed": false])
        let older = ObservedPage(id: UUID(), capturedAt: valid.capturedAt,
                                 messages: valid.messages + invalid.messages, confirmedTimeLabels: [], imageSignature: Data())
        var stitcher = PageStitcher()
        _ = stitcher.append(valid)
        XCTAssertEqual(stitcher.append(older).newMessages.count, 4)
    }

    func testOverlapOnlyAddsOlderMessageAndPreservesOriginal() {
        var stitcher = PageStitcher()
        let first = syncPage(["B", "C", "D"])
        _ = stitcher.append(first)
        let result = stitcher.append(syncPage(["A", "B", "C"]))
        XCTAssertEqual(result.newMessages.map(\.contentRaw), ["A"])
        XCTAssertEqual(stitcher.messages.map(\.contentRaw), ["A", "B", "C", "D"])
        XCTAssertEqual(stitcher.messages[1].id, first.messages[0].id)
        XCTAssertEqual(result.overlaps.count, 2)
    }

    func testRepeatedTextAndSingleAnchorAreRetained() {
        var stitcher = PageStitcher()
        _ = stitcher.append(syncPage(["收到", "新消息"]))
        let result = stitcher.append(syncPage(["旧消息", "收到"]))
        XCTAssertEqual(stitcher.messages.filter { $0.contentRaw == "收到" }.count, 2)
        XCTAssertEqual(result.newMessages.count, 2)
        XCTAssertFalse(result.possibleDuplicate.isEmpty)
    }

    func testAmbiguousRepeatedSequenceCannotCollapse() {
        var stitcher = PageStitcher()
        _ = stitcher.append(syncPage(["A", "B", "A", "B"]))
        XCTAssertEqual(stitcher.append(syncPage(["旧", "A", "B"])).newMessages.count, 3)
    }

    func testUnknownSenderTimeOrDifferentSessionCannotAnchor() {
        for variant in 0..<3 {
            var stitcher = PageStitcher()
            _ = stitcher.append(syncPage(["A", "B", "C"]))
            let page = syncPage(["旧", "A", "B"], session: variant == 2 ? UUID() : syncSession,
                                sender: variant == 0 ? "未确定人物" : "张三", time: variant == 1 ? "" : "2026-09-23 10:00")
            XCTAssertEqual(stitcher.append(page).newMessages.count, 3)
        }
    }

    func testArchiveOverlapSeparatesObservationUpdatesFromNewMessages() {
        var archived = syncPage(["A", "B"]).messages
        archived[0].senderCorrection = "人工修正"
        var stitcher = PageStitcher(archived: archived)
        let result = stitcher.append(syncPage(["A", "B", "C"]))
        XCTAssertEqual(result.newMessages.map(\.contentRaw), ["C"])
        XCTAssertEqual(Set(result.archivedObservationIDs), Set(archived.map(\.id)))
        XCTAssertEqual(archived[0].senderCorrection, "人工修正")
    }

    func testLaterArchiveAnchorRetractsEarlierProvisionalCandidate() {
        let archive = syncPage(["A", "B", "C"]).messages
        var stitcher = PageStitcher(archived: archive)
        _ = stitcher.append(syncPage(["E", "F", "G"]))
        _ = stitcher.append(syncPage(["C", "D", "E", "F"]))
        let result = stitcher.append(syncPage(["A", "B", "C", "D"]))
        XCTAssertEqual(result.orderedCandidates.map(\.contentRaw), ["D", "E", "F", "G"])
        XCTAssertEqual(Set(result.archivedObservationIDs), Set(archive.map(\.id)))
    }

    func testRelativeRawLabelAloneCannotMatchAcrossSyncs() {
        let archive = syncPage(["A", "B"], time: "今天 10:00").messages
        var stitcher = PageStitcher(archived: archive)
        XCTAssertEqual(stitcher.append(syncPage(["A", "B", "C"], time: "今天 10:00")).newMessages.count, 3)
    }

    func testPossibleDuplicateFlagsSurviveLaterPages() {
        var stitcher = PageStitcher()
        _ = stitcher.append(syncPage(["收到", "新消息"]))
        let uncertain = stitcher.append(syncPage(["旧消息", "收到"]))
        let result = stitcher.append(syncPage(["更旧", "旧消息", "收到"]))
        XCTAssertTrue(result.possibleDuplicate.isSuperset(of: uncertain.possibleDuplicate))
    }
}

func syncPageWithEvidence(_ page: ObservedPage, fields: [String: Any]) throws -> ObservedPage {
    let messages = try page.messages.map { message in
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
        value.merge(fields) { _, new in new }
        return try JSONDecoder().decode(ArchivedMessage.self, from: JSONSerialization.data(withJSONObject: value))
    }
    return ObservedPage(id: page.id, capturedAt: page.capturedAt, messages: messages,
                        confirmedTimeLabels: page.confirmedTimeLabels, imageSignature: page.imageSignature)
}

func parsedSyncPage(_ texts: [String]) throws -> ObservedPage {
    let base = syncPage(texts, labels: ["昨天 10:00"])
    let blocks = [RecognizedBlock(text: "昨天 10:00", confidence: 1, bounds: CGRect(x: 0.42, y: 0.90, width: 0.16, height: 0.03))]
        + texts.enumerated().map { index, text in
            RecognizedBlock(text: text, confidence: 1, bounds: CGRect(x: 0.65, y: 0.78 - Double(index) * 0.12, width: 0.25, height: 0.03))
        }
    let parsed = ChatMessageParser.parse(blocks: blocks, session: nil, capturedAt: base.capturedAt)
    XCTAssertEqual(parsed.map(\.content), texts)
    let messages = try zip(base.messages, parsed).map { archived, chat in
        let single = ObservedPage(id: UUID(), capturedAt: base.capturedAt, messages: [archived], confirmedTimeLabels: [], imageSignature: Data())
        return try syncPageWithEvidence(single, fields: [
            "direction": chat.direction.rawValue, "senderRaw": chat.sender.value,
            "senderConfidence": chat.sender.confidence.rawValue, "senderSource": chat.sender.source.rawValue,
            "timeRaw": chat.time.value, "timeOCRConfirmed": chat.time.confidence == .confirmed && chat.time.source == .ocr,
            "timeSource": chat.time.source.rawValue
        ]).messages[0]
    }
    return ObservedPage(id: base.id, capturedAt: base.capturedAt, messages: messages,
                        confirmedTimeLabels: base.confirmedTimeLabels, imageSignature: Data())
}

let syncSession = UUID()
func syncPage(_ texts: [String], session: UUID = syncSession, sender: String = "张三",
              time: String = "2026-09-23 10:00", labels: [String] = []) -> ObservedPage {
    let now = Date(timeIntervalSince1970: 1_790_164_800)
    return ObservedPage(id: UUID(), capturedAt: now, messages: texts.map {
        ArchivedMessage(id: UUID(), sessionID: session, direction: .incoming, senderRaw: sender,
                        senderCorrection: nil, timeRaw: time, timeOCRConfirmed: !time.isEmpty,
                        timeCorrection: nil, timeResolvedAt: nil, capturedAt: now, contentRaw: $0,
                        kind: .textMessage, sourcePage: 0, sourceBlockIndexes: [], dedupeState: .unresolved,
                        firstSeenAt: now, lastSeenAt: now,
                        senderConfidence: .confirmed, senderSource: .ocr, timeSource: .ocr)
    }, confirmedTimeLabels: labels, imageSignature: Data())
}
