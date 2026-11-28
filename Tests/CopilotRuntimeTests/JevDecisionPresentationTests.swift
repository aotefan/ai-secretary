import XCTest
@testable import CopilotRuntime

final class JevDecisionPresentationTests: XCTestCase {
    func testShowsOnlyReturnedJudgmentsAndProbabilities() {
        let intent = JevChoiceAnswer(type: "choice", choice: "request",
                                     probabilities: ["request": 0.98, "inform": 0.02,
                                                     "complaint": 0, "unclear": 0], confidence: 0.9)
        let action = JevChoiceAnswer(type: "choice", choice: "clarify",
                                     probabilities: ["clarify": 0.87, "verify": 0.13,
                                                     "acknowledge": 0, "none": 0, "unclear": 0], confidence: 0.8)
        let importance = JevScoreAnswer(type: "score", score: 1.25,
                                        legend: ["0": "无事项", "1": "常规", "2": "关键"],
                                        probabilities: ["0": 0, "1": 0.75, "2": 0.25], confidence: 0.6)
        let risk = JevScoreAnswer(type: "score", score: 0.4,
                                  legend: ["0": "无风险", "1": "可能", "2": "明确"],
                                  probabilities: ["0": 0.6, "1": 0.4, "2": 0], confidence: 0.7)
        let decision = JevDecision(intent: .request, importance: importance, risk: risk,
                                   actionCategory: .clarify, estimate: true,
                                   modelID: JevProvider.modelID, sourceMessageIDs: [UUID()],
                                   typedAnswers: JevTypedAnswers(intent: intent, importance: importance,
                                                                 risk: risk, actionCategory: action,
                                                                 urgent: JevNoulAnswer(type: "noul", noul: 0.12)))

        var legacy = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(decision)) as! [String: Any]
        legacy.removeValue(forKey: "questionVersion")
        legacy.removeValue(forKey: "conversation")
        let decoded = try! JSONDecoder().decode(JevDecision.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.questionVersion)
        XCTAssertNil(decoded.conversation)
        XCTAssertEqual(JevDecisionPresentation.lines(for: decoded), [
            "沟通目的：提出问题或请求 98%（告知信息 2%）",
            "业务重要度：1.25/2；关键事项 25%",
            "业务风险：0.40/2；明确风险 0%",
            "明确时间紧迫：12%",
            "建议先澄清需求：87%"
        ])
    }
}


extension JevDecisionPresentationTests {
    func testLowConfidenceShowsAlternativeWithoutClaimingToKnowTrueIntent() {
        let choice = JevChoiceAnswer(type: "choice", choice: "confirm_care",
            probabilities: ["confirm_care": 0.38, "request_action": 0.35, "unclear": 0.27], confidence: 0.38)
        let judgment = JevConversationJudgment(literal: .init(type: "noul", noul: 0.2),
            intent: choice, risk: .init(type: "score", score: 4, legend: [:], probabilities: [:], confidence: 0.5),
            substantiveReply: .init(type: "noul", noul: 0.2), nextAction: .init(type: "choice", choice: "check_history", probabilities: [:], confidence: 0.8),
            needs: choice, tensionResolved: .init(type: "noul", noul: 0.1))
        let text = JevDecisionPresentation.conversationLines(judgment).joined(separator: "\n")
        XCTAssertTrue(text.contains("判断不确定"))
        XCTAssertTrue(text.contains("另一种解释：希望你采取具体行动"))
        XCTAssertTrue(text.contains("38%"))
        XCTAssertFalse(text.contains("真实意图"))
    }
}
