import XCTest
@testable import CopilotRuntime

final class SpeakingRoundBuilderTests: XCTestCase {
    func testEmptyHistoryHasNoRounds() {
        XCTAssertEqual(SpeakingRoundBuilder.build([]), [])
    }

    func testConfirmedConsecutiveMessagesFormOneStableRound() {
        let messages = syncPage(["第一条", "第二条", "第三条"]).messages
        let rounds = SpeakingRoundBuilder.build(messages)
        XCTAssertEqual(rounds.count, 1)
        XCTAssertEqual(rounds.first?.messageIDs, messages.map(\.id))
        XCTAssertEqual(rounds.first?.id, messages[0].id)
        XCTAssertEqual(rounds.first?.sessionID, messages[0].sessionID)
        XCTAssertEqual(rounds.first?.speaker, "张三")
        XCTAssertEqual(rounds.first?.needsReview, false)
        XCTAssertEqual(rounds, SpeakingRoundBuilder.build(messages))
    }

    func testSpeakerDirectionAndSessionChangesSplitWithoutReordering() throws {
        let first = syncPage(["A"]).messages[0]
        let second = try changed(first, ["id": UUID().uuidString, "senderRaw": "李四"])
        let mine = try changed(first, ["id": UUID().uuidString, "direction": "outgoing", "senderRaw": "我", "senderSource": "layout"])
        let other = try changed(first, ["id": UUID().uuidString, "sessionID": UUID().uuidString])
        let messages = [first, second, mine, first, other]
        XCTAssertEqual(SpeakingRoundBuilder.build(messages).map(\.messageIDs), messages.map { [$0.id] })
    }

    func testUnknownAndInferredIdentityNeverMergeEvenWithEqualText() throws {
        for fields: [String: Any] in [
            ["senderRaw": "未确定人物"], ["senderRaw": "   "],
            ["senderConfidence": "inferred"], ["senderSource": "session"],
            ["senderSource": "inherited"], ["direction": "unknown"]
        ] {
            let messages = try syncPage(["A", "B"]).messages.map { try changed($0, fields) }
            let rounds = SpeakingRoundBuilder.build(messages)
            XCTAssertEqual(rounds.count, 2, "\(fields)")
            XCTAssertTrue(rounds.allSatisfy(\.needsReview))
        }
    }

    func testManualSenderCorrectionConfirmsIdentityAndCanRebuildRounds() throws {
        var messages = try syncPage(["A", "B"]).messages.map { try changed($0, ["senderConfidence": "inferred"]) }
        XCTAssertEqual(SpeakingRoundBuilder.build(messages).count, 2)
        for index in messages.indices { messages[index].senderCorrection = "张总" }
        let rounds = SpeakingRoundBuilder.build(messages)
        XCTAssertEqual(rounds.count, 1)
        XCTAssertEqual(rounds.first?.speaker, "张总")
        XCTAssertEqual(rounds.first?.messageIDs, messages.map(\.id))
        XCTAssertEqual(rounds.first?.needsReview, false)
    }

    func testReliableTimeChangeSplitsAcrossMessagesWithoutTimeEvidence() throws {
        let first = syncPage(["A"]).messages[0]
        let middle = try changed(first, ["id": UUID().uuidString, "timeRaw": "", "timeOCRConfirmed": false, "timeSource": "inherited"])
        let last = try changed(first, ["id": UUID().uuidString, "timeRaw": "2026-09-23 10:01"])
        let rounds = SpeakingRoundBuilder.build([first, middle, last])
        XCTAssertEqual(rounds.map(\.messageIDs), [[first.id, middle.id], [last.id]])
        XCTAssertTrue(rounds[0].needsReview)
    }

    func testInferredAndCaptureTimeDoNotCreateBreaks() throws {
        let first = syncPage(["A"]).messages[0]
        for source in ["inherited", "captureTime"] {
            let next = try changed(first, ["id": UUID().uuidString, "timeRaw": "2026-09-24 18:00", "timeOCRConfirmed": false, "timeSource": source])
            XCTAssertEqual(SpeakingRoundBuilder.build([first, next]).count, 1)
        }
    }

    func testManualTimeCorrectionOverridesStaleResolvedTime() throws {
        let first = syncPage(["A"]).messages[0]
        var next = try changed(first, ["id": UUID().uuidString])
        next.timeCorrection = "2026-09-23 11:00"
        XCTAssertEqual(SpeakingRoundBuilder.build([first, next]).count, 2)
        var resolvedFirst = first
        resolvedFirst.timeResolvedAt = Date(timeIntervalSince1970: 1000)
        next.timeResolvedAt = resolvedFirst.timeResolvedAt
        XCTAssertEqual(SpeakingRoundBuilder.build([resolvedFirst, next]).count, 2)
        let correctedFingerprint = SpeakingRoundBuilder.build([next])[0].fingerprint
        next.timeCorrection = nil
        XCTAssertNotEqual(correctedFingerprint, SpeakingRoundBuilder.build([next])[0].fingerprint)
    }

    func testMatchingManualCorrectionsMergeDespiteDifferentStaleResolvedTimes() throws {
        var first = syncPage(["A"]).messages[0]
        first.timeResolvedAt = Date(timeIntervalSince1970: 1000)
        var next = try changed(first, ["id": UUID().uuidString])
        next.timeResolvedAt = Date(timeIntervalSince1970: 1001)
        first.timeCorrection = "2026-09-23 11:00"
        next.timeCorrection = first.timeCorrection
        XCTAssertEqual(SpeakingRoundBuilder.build([first, next]).map(\.messageIDs), [[first.id, next.id]])
    }

    func testUncorrectedTimesStillPreferResolvedDates() throws {
        var first = syncPage(["A"]).messages[0]
        first.timeResolvedAt = Date(timeIntervalSince1970: 1000)
        var next = try changed(first, ["id": UUID().uuidString, "timeRaw": "今天 10:00"])
        XCTAssertEqual(SpeakingRoundBuilder.build([first, next]).count, 1)
        next.timeResolvedAt = Date(timeIntervalSince1970: 1001)
        XCTAssertEqual(SpeakingRoundBuilder.build([first, next]).count, 2)
    }

    func testRelativeLabelsAcrossObservationsSplitAndRequireReview() throws {
        for label in ["今天 10:00", "昨天 10:00", "星期三 10:00", "10:00"] {
            let first = syncPage(["A"], time: label).messages[0]
            let next = try changed(first, ["id": UUID().uuidString, "capturedAt": first.capturedAt.timeIntervalSinceReferenceDate + 86400])
            let rounds = SpeakingRoundBuilder.build([first, next])
            XCTAssertEqual(rounds.count, 2)
            XCTAssertTrue(rounds.allSatisfy(\.needsReview))
            let sameObservation = try changed(next, ["capturedAt": first.capturedAt.timeIntervalSinceReferenceDate])
            XCTAssertEqual(SpeakingRoundBuilder.build([first, sameObservation]).count, 1)
        }
    }

    func testAppendingChangesFingerprintButPreservesOriginalMessageAndRoundIDs() {
        let messages = syncPage(["A", "B"]).messages
        let original = SpeakingRoundBuilder.build([messages[0]])[0]
        let appended = SpeakingRoundBuilder.build(messages)[0]
        XCTAssertNotEqual(original.fingerprint, appended.fingerprint)
        XCTAssertEqual(original.id, appended.id)
        XCTAssertEqual(appended.messageIDs, messages.map(\.id))
        XCTAssertEqual(appended.fingerprint.count, 64)
    }

    func testFingerprintIgnoresRepeatObservationAndPageLocation() throws {
        let first = syncPage(["A"]).messages[0]
        let observed = try changed(first, ["lastSeenAt": 99999, "firstSeenAt": 88888, "capturedAt": 77777, "sourcePage": 8, "sourceBlockIndexes": [9]])
        XCTAssertEqual(SpeakingRoundBuilder.build([first])[0].fingerprint,
                       SpeakingRoundBuilder.build([observed])[0].fingerprint)
    }

    func testFingerprintTracksSavedContentMediaCorrectionsAndEvidence() throws {
        let first = syncPage(["A"]).messages[0]
        let baseline = SpeakingRoundBuilder.build([first])[0].fingerprint
        for fields: [String: Any] in [
            ["contentRaw": "B"], ["kind": "link_card"], ["senderCorrection": "张总"],
            ["timeCorrection": "2026-09-23 11:00"], ["timeResolvedAt": 1000],
            ["timeOCRConfirmed": false], ["senderConfidence": "inferred"],
            ["senderSource": "manual"], ["timeSource": "manual"],
            ["dedupeState": "confirmed"], ["senderRaw": "李四"], ["timeRaw": "10:01"],
            ["direction": "outgoing"], ["sessionID": UUID().uuidString]
        ] {
            let modified = try changed(first, fields)
            XCTAssertNotEqual(baseline, SpeakingRoundBuilder.build([modified])[0].fingerprint, "\(fields)")
        }
    }

    func testFingerprintPreservesOrderAndMediaMessagesWithoutInventingContent() throws {
        let first = syncPage(["A"]).messages[0]
        let media = try changed(first, ["id": UUID().uuidString, "contentRaw": "", "kind": "video"])
        let round = SpeakingRoundBuilder.build([first, media])[0]
        XCTAssertEqual(round.messageIDs, [first.id, media.id])
        XCTAssertNotEqual(round.fingerprint, SpeakingRoundBuilder.build([media, first])[0].fingerprint)
        XCTAssertEqual(media.contentRaw, "")
    }

    private func changed(_ message: ArchivedMessage, _ fields: [String: Any]) throws -> ArchivedMessage {
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
        value.merge(fields) { _, new in new }
        return try JSONDecoder().decode(ArchivedMessage.self, from: JSONSerialization.data(withJSONObject: value))
    }
}
