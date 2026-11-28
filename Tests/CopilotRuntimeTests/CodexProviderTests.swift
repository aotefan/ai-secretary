import XCTest
@testable import CopilotRuntime

final class CodexProviderTests: XCTestCase {
    func testConfiguredCodexHomeOverridesGuiEnvironmentWithoutPassingSecrets() {
        let environment = CodexAppServerClient.processEnvironment(
            codexHome: URL(fileURLWithPath: "/tmp/selected-codex-profile"),
            inherited: ["OPENAI_API_KEY": "must-not-pass", "CODEX_HOME": "/tmp/other"])
        XCTAssertEqual(environment["CODEX_HOME"], "/tmp/selected-codex-profile")
        XCTAssertNil(environment["OPENAI_API_KEY"])
    }

    private func context(blocked: Bool = false) -> AIContext {
        AIContext(sessionID: UUID(), targetRoundID: UUID(), sourceMessageIDs: [UUID()],
            sourceFingerprints: [:], text: "能周五交付吗？[图片]", wasTruncated: false,
            coverage: .partial, blockedReason: blocked ? "本轮过长" : nil)
    }

    func testReplyUsesSelectedTextAndReturnsReviewableDraft() async throws {
        let client = FakeCodexClient(#"{"candidates":[{"id":"reply_a","text":"收到，我先核实交付时间。","strategy":"先核实交期。"},{"id":"reply_b","text":"具体需要哪天交付？","strategy":"澄清需求"},{"id":"reply_c","text":"收到，确认后答复。","strategy":"简短承接"}],"request":{"status":"unclear","action":null,"expectedOutcome":null,"deadline":null,"evidence":[],"missingDetails":["需要定位当前消息"]}}"#)
        var selected = context()
        selected.background = ConversationBackground(relationship: "同事", facts: "交期尚未确定", goal: "先核实")
        let result = try await CodexReplyProvider(client: client).suggest(context: selected, decision: nil)
        XCTAssertEqual(result.draft, "收到，我先核实交付时间。")
        XCTAssertEqual(result.strategy, "先核实交期。")
        XCTAssertEqual(result.sourceMessageIDs, selected.sourceMessageIDs)
        XCTAssertFalse(result.usedJev)
        let payload = try XCTUnwrap(client.input)
        XCTAssertTrue(payload.contains(selected.text))
        XCTAssertFalse(payload.contains("apiKey"))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        XCTAssertEqual((state["background"] as? [String: String])?["goal"], "先核实")
        XCTAssertEqual(result.displayedCandidates.count, 3)
        XCTAssertTrue(result.displayedCandidates.allSatisfy { $0.rankingProbability == nil })
        XCTAssertNil(client.imageURL)
    }

    func testReplyRejectsMalformedAndBlockedContext() async {
        let malformed = FakeCodexClient("{\"draft\":\"\",\"strategy\":\"abc\"}")
        do { _ = try await CodexReplyProvider(client: malformed).suggest(context: context(), decision: nil); XCTFail() }
        catch { XCTAssertEqual(error as? CodexProviderError, .malformedResponse) }
        let blocked = FakeCodexClient("{}")
        do { _ = try await CodexReplyProvider(client: blocked).suggest(context: context(blocked: true), decision: nil); XCTFail() }
        catch { XCTAssertEqual(error as? CodexProviderError, .blockedContext) }
        XCTAssertNil(blocked.input)
    }


    func testRejectsDuplicateMissingAndUnboundedReplyCandidates() async {
        let invalid = [
            #"{"candidates":[]}"#,
            #"{"candidates":[{"id":"reply_a","text":"收到","strategy":"承接"}]}"#,
            #"{"candidates":[{"id":"reply_a","text":"收到","strategy":"承接"},{"id":"reply_a","text":"核实后回复","strategy":"核实"},{"id":"reply_c","text":"请补充","strategy":"澄清"}]}"#,
            #"{"candidates":[{"id":"reply_a","text":"收到","strategy":"承接"},{"id":"reply_b","text":"收到","strategy":"核实"},{"id":"reply_c","text":"请补充","strategy":"澄清"}]}"#,
            #"{"draft":"旧单草稿协议不能作为新版在线回复","strategy":"应重试"}"#
        ]
        for answer in invalid {
            do { _ = try await CodexReplyProvider(client: FakeCodexClient(answer)).suggest(context: context(), decision: nil); XCTFail("Should reject malformed candidates") }
            catch { XCTAssertEqual(error as? CodexProviderError, .malformedResponse) }
        }
    }

    func testLegacyArchivedDraftStillDecodesForDisplay() throws {
        let value = ReplySuggestion(draft: "旧草稿", strategy: "旧策略", usedJev: false,
                                    modelID: "codex-cli", sourceMessageIDs: [UUID()], createdAt: Date())
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(ReplySuggestion.self, from: data)
        XCTAssertEqual(decoded.draft, "旧草稿")
    }

    func testConcreteRequestExtractsTaskWithVerbatimEvidence() async throws {
        let messages = syncPage(["把方案里的预算改成分项的，明天发我。"]).messages
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(messages)[0],
            history: [], messages: messages, maxCharacters: 6000)
        let root: [String: Any] = ["candidates": requestCandidates,
            "request": ["status": "explicit", "action": "将方案预算改为分项明细，并发给对方",
                        "expectedOutcome": "分项预算方案", "deadline": "明天",
                        "evidence": [["messageID": messages[0].id.uuidString, "quote": "把方案里的预算改成分项的，明天发我。"]],
                        "missingDetails": ["是哪份方案"]]]
        let answer = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let result = try await CodexReplyProvider(client: FakeCodexClient(answer)).suggest(context: context, decision: nil)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        let request = try XCTUnwrap(output["concreteRequest"] as? [String: Any])
        XCTAssertEqual(request["action"] as? String, "将方案预算改为分项明细，并发给对方")
        XCTAssertEqual(request["deadline"] as? String, "明天")
    }

    func testAmbiguousRequestDoesNotInventTaskOrDeadline() async throws {
        let messages = syncPage(["那个弄好了吗？"]).messages
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(messages)[0],
            history: [], messages: messages, maxCharacters: 6000)
        let root: [String: Any] = ["candidates": requestCandidates,
            "request": ["status": "unclear", "action": NSNull(), "expectedOutcome": NSNull(), "deadline": NSNull(),
                        "evidence": [["messageID": messages[0].id.uuidString, "quote": "那个弄好了吗？"]],
                        "missingDetails": ["“那个”具体指什么事项"]]]
        let answer = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let result = try await CodexReplyProvider(client: FakeCodexClient(answer)).suggest(context: context, decision: nil)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        let request = try XCTUnwrap(output["concreteRequest"] as? [String: Any])
        XCTAssertEqual(request["status"] as? String, "unclear")
        XCTAssertNil(request["action"])
        XCTAssertNil(request["deadline"])
    }

    func testConcreteRequestRejectsInventedEvidenceAndUnsupportedDeadline() async throws {
        let messages = syncPage(["把方案预算改成分项的。"]).messages
        let context = AIContextSelector.select(target: SpeakingRoundBuilder.build(messages)[0],
            history: [], messages: messages, maxCharacters: 6000)
        let valid: [String: Any] = ["status": "explicit", "action": "把方案预算拆成分项",
            "expectedOutcome": "分项预算", "deadline": NSNull(),
            "evidence": [["messageID": messages[0].id.uuidString, "quote": "把方案预算改成分项的。"]],
            "missingDetails": ["交付时间"]]
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["deadline"] = "明天下午三点" },
            { $0["evidence"] = [["messageID": UUID().uuidString, "quote": "把方案预算改成分项的。"]] },
            { $0["evidence"] = [["messageID": messages[0].id.uuidString, "quote": "保证明天下午三点交付"]] },
            { $0["evidence"] = [] },
            { $0["status"] = "unclear" },
            { $0["action"] = NSNull() },
            { $0["evidence"] = [["messageID": messages[0].id.uuidString, "quote": " "]] }
        ]
        for mutate in mutations {
            var request = valid; mutate(&request)
            let data = try JSONSerialization.data(withJSONObject: ["candidates": requestCandidates, "request": request])
            do {
                _ = try await CodexReplyProvider(client: FakeCodexClient(String(decoding: data, as: UTF8.self)))
                    .suggest(context: context, decision: nil)
                XCTFail("Ungrounded request must not be displayed")
            } catch { XCTAssertEqual(error as? CodexProviderError, .malformedResponse) }
        }
    }

    func testConcreteRequestCannotUseOnlyPastRoundEvidenceForCurrentTask() async throws {
        let prior = syncPage(["明天给我发方案。"], sender: "甲").messages
        let current = syncPage(["这件事不用做了。"], sender: "乙").messages
        let rounds = SpeakingRoundBuilder.build(prior + current)
        let context = AIContextSelector.select(target: rounds.last!, history: rounds,
            messages: prior + current, maxCharacters: 6000)
        let data = try JSONSerialization.data(withJSONObject: ["candidates": requestCandidates,
            "request": ["status": "explicit", "action": "明天发送方案", "deadline": "明天",
                "expectedOutcome": "方案", "missingDetails": [],
                "evidence": [["messageID": prior[0].id.uuidString, "quote": "明天给我发方案。"]]]])
        do {
            _ = try await CodexReplyProvider(client: FakeCodexClient(String(decoding: data, as: UTF8.self)))
                .suggest(context: context, decision: nil)
            XCTFail("Past request alone must not justify a current task")
        } catch { XCTAssertEqual(error as? CodexProviderError, .malformedResponse) }
    }

    private var requestCandidates: [[String: String]] {
        [["id": "reply_a", "text": "我先确认是哪份方案。", "strategy": "澄清"],
         ["id": "reply_b", "text": "收到，我核实一下。", "strategy": "核实"],
         ["id": "reply_c", "text": "请补充具体要求。", "strategy": "确认范围"]]
    }

    func testVisionUsesTemporarySingleCropAndDeletesIt() async throws {
        let client = FakeCodexClient("{\"kind\":\"image\",\"rationale\":\"独立图片区域\"}")
        let result = try await GPTVisionClassifier(client: client).classify(png: Data([1, 2, 3]))
        XCTAssertEqual(result.rationale, "独立图片区域")
        XCTAssertEqual(result.modelID, "codex-cli")
        let path = try XCTUnwrap(client.imageURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    func testLiveAppServerWithExistingCodexLogin() async throws {
        guard ProcessInfo.processInfo.environment["AISECRETARY_LIVE_CODEX_TEST"] == "1" else {
            throw XCTSkip("Set AISECRETARY_LIVE_CODEX_TEST=1 to verify the local Codex login and app-server")
        }
        let schema: [String: Any] = ["type": "object", "properties": ["answer": ["type": "string"]],
            "required": ["answer"], "additionalProperties": false]
        let answer = try await CodexAppServerClient().request(
            instructions: "只返回符合 schema 的 JSON，不使用工具。", input: "把 answer 设为 ok。",
            imageURL: nil, schema: schema)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: String])
        XCTAssertEqual(object["answer"], "ok")
    }

    func testLiveReplyWithSelectedCodexProfile() async throws {
        guard let path = ProcessInfo.processInfo.environment["AISECRETARY_LIVE_CODEX_HOME"] else {
            throw XCTSkip("Set AISECRETARY_LIVE_CODEX_HOME to verify a selected local Codex profile")
        }
        let selected = AIContext(sessionID: UUID(), targetRoundID: UUID(), sourceMessageIDs: [UUID()],
            sourceFingerprints: [:], text: "合成测试：能否确认收到？", wasTruncated: false,
            coverage: .partial, blockedReason: nil)
        let provider = CodexReplyProvider(client: CodexAppServerClient(
            codexHome: URL(fileURLWithPath: path, isDirectory: true)))
        let reply = try await provider.suggest(context: selected, decision: nil)
        XCTAssertFalse(reply.draft.isEmpty)
        XCTAssertEqual(reply.sourceMessageIDs, selected.sourceMessageIDs)
    }
}

private final class FakeCodexClient: CodexRequesting {
    let answer: String
    var input: String?
    var imageURL: URL?
    init(_ answer: String) { self.answer = answer }
    func request(instructions: String, input: String, imageURL: URL?, schema: [String: Any]) async throws -> String {
        self.input = input
        self.imageURL = imageURL
        XCTAssertFalse(instructions.isEmpty)
        XCTAssertNotNil(schema["properties"])
        if let imageURL {
            XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))
            let fileMode = try FileManager.default.attributesOfItem(atPath: imageURL.path)[.posixPermissions] as? Int
            let directoryMode = try FileManager.default.attributesOfItem(
                atPath: imageURL.deletingLastPathComponent().path)[.posixPermissions] as? Int
            XCTAssertEqual(fileMode, 0o600)
            XCTAssertEqual(directoryMode, 0o700)
        }
        return answer
    }
}
