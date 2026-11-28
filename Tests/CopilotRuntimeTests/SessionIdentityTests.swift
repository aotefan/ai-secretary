import XCTest
@testable import CopilotRuntime

final class SessionIdentityTests: XCTestCase {
    func testLoadingWeekdayIsNotAConversationTitle() {
        XCTAssertNil(SessionTitleParser.parse(blocks: [block("星期三", confidence: 0.95)]))
    }

    func testHeaderBodyTextCannotReplaceLeadingChatTitle() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("林跃宗 @腾讯云高级客户经理", confidence: 0.9,
                  bounds: CGRect(x: 0.012, y: 0.62, width: 0.34, height: 0.20)),
            block("日灯花僧心，可以八如何以心不了代百以", confidence: 0.8,
                  bounds: CGRect(x: 0.12, y: 0.1, width: 0.65, height: 0.28))
        ]))
        XCTAssertEqual(parsed.displayName, "林跃宗")
        XCTAssertEqual(parsed.type, .direct)
    }

    func testPinnedBannerInSameColumnCannotReplaceGroupTitle() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("2026级一年4班家长交流群 (106)", confidence: 0.9,
                  bounds: CGRect(x: 0.04, y: 0.62, width: 0.42, height: 0.18)),
            block("刘老师 数学：【小程序】合唱打卡", confidence: 0.95,
                  bounds: CGRect(x: 0.04, y: 0.19, width: 0.5, height: 0.28))
        ]))
        XCTAssertEqual(parsed.displayName, "2026级一年4班家长交流群")
        XCTAssertEqual(parsed.type, .group)
    }
    func testParsesGroupCountSuffixWithoutTreatingItAsPartOfName() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("供应商合作群（23）", confidence: 0.94)
        ]))

        XCTAssertEqual(parsed.rawTitle, "供应商合作群（23）")
        XCTAssertEqual(parsed.displayName, "供应商合作群")
        XCTAssertEqual(parsed.type, .group)
        XCTAssertEqual(parsed.confidence, 0.94, accuracy: 0.001)
    }

    func testClippedGroupCountStillIdentifiesGroupWithoutUsingTitleAsSpeaker() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("【中】帧境 AI 创收（", confidence: 0.88)
        ]))
        XCTAssertEqual(parsed.displayName, "【中】帧境 AI 创收")
        XCTAssertEqual(parsed.type, .group)
    }

    func testDoesNotGuessDirectChatFromPlainTitle() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [block("张总", confidence: 0.91)]))
        XCTAssertEqual(parsed.displayName, "张总")
        XCTAssertEqual(parsed.type, .unknown)
    }

    func testUsesLeadingLargeGroupTitleAndCombinesSeparateMemberCount() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("供应商合作群", confidence: 0.82,
                  bounds: CGRect(x: 0.04, y: 0.38, width: 0.30, height: 0.22)),
            block("（23）", confidence: 0.97,
                  bounds: CGRect(x: 0.35, y: 0.39, width: 0.10, height: 0.20)),
            block("聊天信息", confidence: 0.99,
                  bounds: CGRect(x: 0.74, y: 0.42, width: 0.18, height: 0.13))
        ]))

        XCTAssertEqual(parsed.rawTitle, "供应商合作群（23）")
        XCTAssertEqual(parsed.displayName, "供应商合作群")
        XCTAssertEqual(parsed.type, .group)
    }

    func testUsesLeadingLargePersonalNameInsteadOfHigherConfidenceToolbarText() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("张总", confidence: 0.83,
                  bounds: CGRect(x: 0.04, y: 0.38, width: 0.14, height: 0.22)),
            block("聊天信息", confidence: 0.99,
                  bounds: CGRect(x: 0.74, y: 0.42, width: 0.18, height: 0.13))
        ]))

        XCTAssertEqual(parsed.displayName, "张总")
        XCTAssertEqual(parsed.type, .unknown)
    }

    func testUsesLeadingLargeFileTransferAssistantTitle() throws {
        let parsed = try XCTUnwrap(SessionTitleParser.parse(blocks: [
            block("文件传输助手", confidence: 0.80,
                  bounds: CGRect(x: 0.04, y: 0.38, width: 0.31, height: 0.22)),
            block("聊天信息", confidence: 0.99,
                  bounds: CGRect(x: 0.74, y: 0.42, width: 0.18, height: 0.13))
        ]))

        XCTAssertEqual(parsed.displayName, "文件传输助手")
        XCTAssertEqual(parsed.type, .unknown)
    }

    func testRegistryCreatesMatchesAndKeepsSameNameConflictsVisible() throws {
        let fixture = try RegistryFixture()
        let first = try fixture.registry.create(displayName: "张总", type: .direct,
                                                externalID: nil, now: Date(timeIntervalSince1970: 1))
        let second = try fixture.registry.create(displayName: "张总", type: .direct,
                                                 externalID: "客户编号-2", now: Date(timeIntervalSince1970: 2))

        let matches = try fixture.registry.matches(displayName: "张总", type: .direct)
        XCTAssertEqual(Set(matches.map(\.localSessionID)), Set([first.localSessionID, second.localSessionID]))
        XCTAssertEqual(matches.first { $0.localSessionID == second.localSessionID }?.externalID, "客户编号-2")
    }

    func testRegistryBindsNewAliasToExistingIdentity() throws {
        let fixture = try RegistryFixture()
        let original = try fixture.registry.create(displayName: "供应商项目群", type: .group,
                                                   externalID: nil, now: Date(timeIntervalSince1970: 1))
        let updated = try fixture.registry.bindAlias(recordID: original.localSessionID,
                                                     displayName: "供应商交付群", externalID: "CRM-18",
                                                     now: Date(timeIntervalSince1970: 3))

        XCTAssertEqual(updated.displayName, "供应商交付群")
        XCTAssertEqual(updated.aliases, ["供应商项目群"])
        XCTAssertEqual(updated.externalID, "CRM-18")
        XCTAssertEqual(try fixture.registry.matches(displayName: "供应商项目群", type: .group).first?.localSessionID,
                       original.localSessionID)
    }

    func testClippedGroupReusesPreviouslyUnknownLocalSession() throws {
        let fixture = try RegistryFixture()
        let old = try fixture.registry.create(displayName: "【中】帧境 AI 创收（", type: .unknown,
                                              externalID: nil)
        let promoted = try fixture.registry.promoteClippedGroup(recordID: old.localSessionID,
            rawTitle: "【中】帧境 AI 创收（", displayName: "【中】帧境 AI 创收")
        XCTAssertEqual(promoted.localSessionID, old.localSessionID)
        XCTAssertEqual(promoted.type, .group)
        XCTAssertEqual(promoted.displayName, "【中】帧境 AI 创收")
        XCTAssertEqual(try fixture.registry.matches(displayName: "【中】帧境 AI 创收", type: .group)
            .first?.localSessionID, old.localSessionID)
    }

    func testCorruptRegistryIsPreservedAndNeverSilentlyReplaced() throws {
        let fixture = try RegistryFixture(contents: Data("not-json".utf8))

        XCTAssertThrowsError(try fixture.registry.create(displayName: "张总", type: .direct,
                                                         externalID: nil, now: Date())) {
            XCTAssertEqual($0 as? SessionRegistryError, .corrupted)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.url), Data("not-json".utf8))
    }

    private func block(_ text: String, confidence: Float,
                       bounds: CGRect = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.2)) -> RecognizedBlock {
        RecognizedBlock(text: text, confidence: confidence, bounds: bounds)
    }
}

private struct RegistryFixture {
    let directory: URL
    let url: URL
    let registry: SessionRegistry

    init(contents: Data? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("sessions.json")
        if let contents { try contents.write(to: url) }
        registry = SessionRegistry(fileURL: url)
    }
}
