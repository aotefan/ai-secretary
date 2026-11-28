import XCTest
@testable import CopilotRuntime

final class JevProviderTests: XCTestCase {
    private var requests: [URLRequest] = []
    private var waits: [TimeInterval] = []
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JevURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        JevURLProtocol.handler = nil
        super.tearDown()
    }

    private func context(blocked: Bool = false) -> AIContext {
        AIContext(sessionID: UUID(), targetRoundID: UUID(), sourceMessageIDs: [UUID()],
                  sourceFingerprints: [:], text: "能周五交付吗？[图片]", wasTruncated: false,
                  coverage: .partial, blockedReason: blocked ? "本轮过长" : nil)
    }

    private func provider() -> JevProvider {
        JevProvider(session: session, sleep: { self.waits.append($0) })
    }

    private func stub(status: Int = 200, headers: [String: String] = [:], body: Data? = nil) {
        JevURLProtocol.handler = { request in
            self.requests.append(request)
            return (HTTPURLResponse(url: request.url!, statusCode: status,
                                    httpVersion: nil, headerFields: headers)!, body ?? self.response())
        }
    }

    private func response(edit: (inout [String: Any]) -> Void = { _ in }) -> Data {
        let choice: (String, [String]) -> [String: Any] = { selected, options in
            ["type": "choice", "choice": selected, "confidence": 1.0,
             "probabilities": Dictionary(uniqueKeysWithValues: options.map { ($0, $0 == selected ? 1.0 : 0.0) })]
        }
        let score: ([String]) -> [String: Any] = { levels in
            ["type": "score", "score": 1.25, "confidence": 0.6,
             "legend": Dictionary(uniqueKeysWithValues: levels.enumerated().map { (String($0.offset), $0.element) }),
             "probabilities": ["0": 0.0, "1": 0.75, "2": 0.25]]
        }
        var root: [String: Any] = ["model": "jev-1.13.0", "answers": [
            "intent": choice("request", JevIntent.allCases.map(\.rawValue)),
            "importance": score(JevProvider.importanceLevels), "risk": score(JevProvider.riskLevels),
            "actionCategory": choice("verify", JevActionCategory.allCases.map(\.rawValue)),
            "urgent": ["type": "noul", "noul": 0.7],
            "literal": ["type": "noul", "noul": 0.2],
            "socialIntent": choice("confirm_care", ["confirm_care", "vent_anger", "request_action", "seek_explanation", "casual_chat", "close_topic", "unclear"]),
            "relationshipRisk": ["type": "score", "score": 4.0, "confidence": 0.7,
                "legend": Dictionary(uniqueKeysWithValues: ["Friendly conversation without conflict.", "Gentle teasing or a small reminder.", "Mild complaint with warm follow-up.", "Unhappiness about being ignored or kept waiting.", "Sarcasm or an attention test; a careless reply may escalate.", "Open hurt or accusations of not listening.", "Clear anger and blame; conflict is likely to escalate.", "Last-chance warning and trust nearly exhausted.", "An active ultimatum about the relationship or cooperation.", "Explicit rupture or a request to stop contact."].enumerated().map { (String($0.offset), $0.element) }),
                "probabilities": Dictionary(uniqueKeysWithValues: (0...9).map { (String($0), $0 == 4 ? 1.0 : 0.0) })],
            "substantiveReply": ["type": "noul", "noul": 0.1],
            "nextAction": choice("check_history", ["check_history", "apologize", "give_commitment", "explain", "acknowledge", "say_less", "make_plan", "unclear"]),
            "needs": choice("care", ["apology", "action", "explanation", "care", "nothing", "unclear"]),
            "tensionResolved": ["type": "noul", "noul": 0.1]
        ], "usage": ["input_tokens": 100, "output_tokens": 20]]
        edit(&root)
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testSendsOnlySelectedTextAndParsesTypedAnswers() async throws {
        stub()
        let selected = context()
        let result = try await provider().evaluate(context: selected, apiKey: "fake-key")
        XCTAssertEqual(result.intent, .request)
        XCTAssertEqual(result.actionCategory, .verify)
        XCTAssertEqual(result.importance.score, 1.25)
        XCTAssertEqual(result.risk.probabilities["2"], 0.25)
        XCTAssertEqual(result.typedAnswers.urgent.noul, 0.7)
        XCTAssertTrue(result.estimate)
        XCTAssertEqual(result.sourceMessageIDs, selected.sourceMessageIDs)
        XCTAssertEqual(result.modelID, "jev-1.13.0")
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.typesafe.ai/v1/systemone")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake-key")
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 32768)
        let count = stream.read(&bytes, maxLength: bytes.count)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(bytes.prefix(count))) as? [String: Any])
        XCTAssertEqual(Set(root.keys), ["state", "model", "questions"])
        XCTAssertEqual(root["model"] as? String, "jev-1.13.0")
        let state = try XCTUnwrap(root["state"] as? [String: Any])
        XCTAssertEqual(state["selectedText"] as? String, selected.text)
        XCTAssertEqual(Set(state.keys), ["selectedText", "targetRoundID", "recencyPolicy", "recencyWeights"])
        XCTAssertTrue((state["recencyPolicy"] as? String)?.contains("较新") == true)
        let questions = try XCTUnwrap(root["questions"] as? [String: [String: Any]])
        XCTAssertEqual(Set(questions.keys), ["intent", "importance", "risk", "actionCategory", "urgent", "literal", "socialIntent", "relationshipRisk", "substantiveReply", "nextAction", "needs", "tensionResolved"])
        for key in ["intent", "actionCategory"] {
            XCTAssertNotNil((questions[key]?["criteria"] as? [String: String])?["unclear"])
        }
    }


    func testConversationJudgmentDistinguishesCareFromActionAndPreservesUncertainty() async throws {
        stub()
        let result = try await provider().evaluate(context: context(), apiKey: "fake")
        let lines = JevDecisionPresentation.lines(for: result).joined(separator: "\n")
        XCTAssertTrue(lines.contains("确认你是否在乎"))
        XCTAssertTrue(lines.contains("先查记录"))
        XCTAssertTrue(lines.contains("4.0/9"))
        XCTAssertFalse(lines.contains("真实意图"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        XCTAssertNotNil(object["conversation"])
    }

    func testRejectsMissingOrInvalidConversationAnswers() async {
        for key in ["literal", "socialIntent", "relationshipRisk", "substantiveReply", "nextAction", "needs", "tensionResolved"] {
            stub(body: response { root in
                var answers = root["answers"] as! [String: [String: Any]]
                answers.removeValue(forKey: key)
                root["answers"] = answers
            })
            await assertFailure(.malformedResponse) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
        }
        stub(body: response { root in
            var answers = root["answers"] as! [String: [String: Any]]
            answers["literal"]!["noul"] = 1.5
            root["answers"] = answers
        })
        await assertFailure(.malformedResponse) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
    }

    func testAcceptsRoundedProbabilitiesAndWeightedScore() async throws {
        stub(body: response { root in
            var answers = root["answers"] as! [String: [String: Any]]
            answers["importance"]!["probabilities"] = ["0": 0.0, "1": 0.72, "2": 0.27]
            answers["importance"]!["score"] = 1.26
            answers["risk"]!["probabilities"] = ["0": 0.0, "1": 0.745, "2": 0.255]
            answers["risk"]!["score"] = 1.26
            root["answers"] = answers
        })
        let result = try await provider().evaluate(context: context(), apiKey: "fake-key")
        XCTAssertEqual(result.importance.score, 1.26)
        XCTAssertEqual(result.risk.score, 1.26)
    }

    func testBlockedContextAndMissingCredentialNeverSend() async {
        stub()
        await assertFailure(.blockedContext) { try await self.provider().evaluate(context: self.context(blocked: true), apiKey: "fake") }
        await assertFailure(.missingCredential) { try await self.provider().evaluate(context: self.context(), apiKey: " ") }
        XCTAssertTrue(requests.isEmpty)
    }

    func testCrossOriginRedirectDoesNotForwardCredentialsOrSelectedText() async {
        JevURLProtocol.handler = { request in
            self.requests.append(request)
            let isOriginal = request.url?.host == "api.typesafe.ai"
            return (HTTPURLResponse(url: request.url!, statusCode: isOriginal ? 302 : 200,
                                    httpVersion: nil, headerFields: isOriginal
                                    ? ["Location": "https://redirect.invalid/collect"] : nil)!, self.response())
        }
        await assertFailure(.http(302)) {
            try await self.provider().evaluate(context: self.context(), apiKey: "fake-redirect-key")
        }
        // The fake proposes the original POST, including credentials/body, to the new origin.
        // No redirected request may reach startLoading, even if Foundation strips its headers.
        XCTAssertEqual(requests.map { $0.url?.host }, ["api.typesafe.ai"])
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer fake-redirect-key")
        XCTAssertTrue(waits.isEmpty)
    }

    func testHTTPFailuresAndRetryBounds() async {
        for status in [401, 422, 429, 529] {
            requests = []; waits = []
            stub(status: status)
            await assertFailure(.http(status)) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
            XCTAssertEqual(requests.count, [429, 529].contains(status) ? 3 : 1)
            XCTAssertEqual(waits, [429, 529].contains(status) ? [1, 2] : [])
        }
    }

    func testRetryAfterSecondsAndHTTPDateAreRespected() async {
        stub(status: 429, headers: ["Retry-After": "5"])
        await assertFailure(.http(429)) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
        XCTAssertEqual(waits, [5, 5])
        waits = []; requests = []
        stub(status: 529, headers: ["Retry-After": "99999"])
        await assertFailure(.http(529)) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
        XCTAssertTrue(waits.isEmpty)
        XCTAssertEqual(requests.count, 1)
        let date = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(JevProvider.retryDelay(header: "Thu, 01 Jan 1970 00:16:45 GMT", attempt: 0, now: date), 5)
    }

    func testTimeoutAndCancellationDoNotRetry() async {
        for code in [URLError.timedOut, .cancelled] {
            requests = []
            JevURLProtocol.handler = { request in self.requests.append(request); throw URLError(code) }
            do { _ = try await provider().evaluate(context: context(), apiKey: "fake"); XCTFail("Expected failure") }
            catch { XCTAssertEqual((error as? URLError)?.code, code) }
            XCTAssertEqual(requests.count, 1)
        }
        let task = Task { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testTransientFailureCanRecoverAndCancellationDuringBackoffStopsRequests() async throws {
        JevURLProtocol.handler = { request in
            self.requests.append(request)
            return (HTTPURLResponse(url: request.url!, statusCode: self.requests.count == 1 ? 529 : 200,
                                    httpVersion: nil, headerFields: nil)!, self.response())
        }
        let result = try await provider().evaluate(context: context(), apiKey: "fake")
        XCTAssertEqual(result.intent, .request)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(waits, [1])
        requests = []
        stub(status: 429)
        let cancelled = JevProvider(session: session, sleep: { _ in throw CancellationError() })
        do { _ = try await cancelled.evaluate(context: context(), apiKey: "fake"); XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(requests.count, 1)
    }

    func testRejectsMalformedAndMismatchedAnswers() async {
        var invalid: [Data] = [Data("not json".utf8)]
        invalid.append(response { $0["model"] = "other-model" })
        invalid.append(response { $0["answers"] = [:] })
        invalid.append(response { root in
            var answers = root["answers"] as! [String: [String: Any]]
            answers["unexpected"] = ["type": "noul", "noul": 0.5]
            root["answers"] = answers
        })
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["type"] = "noul" }, { $0["choice"] = "invented" },
            { $0["confidence"] = 1.1 }, { $0["probabilities"] = ["request": 1.0] },
            { $0["probabilities"] = ["request": 0.3, "inform": 0.3, "complaint": 0.3, "unclear": 0.3] },
            { $0["choice"] = "unclear" }
        ]
        for mutate in mutations {
            invalid.append(response { root in
                var answers = root["answers"] as! [String: [String: Any]]
                mutate(&answers["intent"]!)
                root["answers"] = answers
            })
        }
        for (id, field, value) in [("importance", "score", 9.0), ("importance", "score", 0.1), ("urgent", "noul", -0.1)] {
            invalid.append(response { root in
                var answers = root["answers"] as! [String: [String: Any]]
                answers[id]![field] = value
                root["answers"] = answers
            })
        }
        invalid.append(response { root in
            var answers = root["answers"] as! [String: [String: Any]]
            answers["risk"]!["legend"] = ["0": "wrong", "1": "wrong", "2": "wrong"]
            root["answers"] = answers
        })
        for data in invalid {
            requests = []; stub(body: data)
            await assertFailure(.malformedResponse) { try await self.provider().evaluate(context: self.context(), apiKey: "fake") }
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testRanksOnlySuppliedCandidatesAndKeepsTheirText() async throws {
        let selected = context()
        let request = ConcreteRequest(status: .unclear, action: nil, expectedOutcome: nil,
            deadline: nil, evidence: [], missingDetails: ["需要确认是哪件事"])
        let candidates = [ReplyCandidate(id: "reply_a", text: "我先核实一下。", strategy: "核实"),
                          ReplyCandidate(id: "reply_b", text: "你指哪件事？", strategy: "澄清"),
                          ReplyCandidate(id: "reply_c", text: "收到。", strategy: "承接")]
        let suggestion = ReplySuggestion(draft: candidates[0].text, strategy: candidates[0].strategy,
            usedJev: true, modelID: "codex-cli", sourceMessageIDs: selected.sourceMessageIDs,
            createdAt: Date(), candidates: candidates, concreteRequest: request)
        stub(body: Data(#"{"model":"jev-1.13.0","answers":{"bestReply":{"type":"choice","choice":"reply_b","confidence":0.8,"probabilities":{"reply_a":0.1,"reply_b":0.8,"reply_c":0.1}}}}"#.utf8))
        let ranked = try await provider().rank(context: selected, suggestion: suggestion, apiKey: "fake")
        XCTAssertEqual(ranked.candidates?.map(\.id), ["reply_b", "reply_a", "reply_c"])
        XCTAssertEqual(ranked.draft, "你指哪件事？")
        XCTAssertEqual(ranked.concreteRequest, request)
        XCTAssertEqual(ranked.candidates?.first?.rankingProbability, 0.8)
        XCTAssertEqual(Set(ranked.displayedCandidates.map(\.text)), Set(candidates.map(\.text)))
        XCTAssertEqual(requests.count, 1)
    }

    func testRankingRejectsForeignSourcesAndInventedCandidateIDs() async throws {
        let selected = context()
        let candidates = [ReplyCandidate(id: "reply_a", text: "甲", strategy: "甲"),
                          ReplyCandidate(id: "reply_b", text: "乙", strategy: "乙"),
                          ReplyCandidate(id: "reply_c", text: "丙", strategy: "丙")]
        for foreign in [true, false] {
            requests = []
            let suggestion = ReplySuggestion(draft: "甲", strategy: "甲", usedJev: true,
                modelID: "codex-cli", sourceMessageIDs: foreign ? [UUID()] : selected.sourceMessageIDs,
                createdAt: Date(), candidates: candidates)
            stub(body: Data(#"{"model":"jev-1.13.0","answers":{"bestReply":{"type":"choice","choice":"invented","confidence":1,"probabilities":{"invented":1}}}}"#.utf8))
            do { _ = try await provider().rank(context: selected, suggestion: suggestion, apiKey: "fake"); XCTFail("Must reject invalid ranking") }
            catch { XCTAssertEqual(error as? JevProviderError, foreign ? .blockedContext : .malformedResponse) }
            XCTAssertEqual(requests.count, foreign ? 0 : 1)
        }
    }

    private func assertFailure(_ expected: JevProviderError, operation: () async throws -> JevDecision) async {
        do { _ = try await operation(); XCTFail("Expected \(expected)") }
        catch { XCTAssertEqual(error as? JevProviderError, expected) }
    }
}

private final class JevURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (response, data) = try Self.handler!(request)
            if let location = response.value(forHTTPHeaderField: "Location"), let url = URL(string: location) {
                var redirected = request
                redirected.url = url
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
