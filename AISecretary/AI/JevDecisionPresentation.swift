import Foundation

enum JevDecisionPresentation {
    static func lines(for decision: JevDecision) -> [String] {
        if let conversation = decision.conversation { return conversationLines(conversation) }
        let intent = decision.typedAnswers.intent
        let alternate = intent.probabilities
            .filter { $0.key != intent.choice && $0.value > 0 }
            .max { $0.value < $1.value }
        let alternateText = alternate.map { "（\(intentLabel($0.key)) \(percent($0.value))）" } ?? ""
        let action = decision.typedAnswers.actionCategory
        return [
            "沟通目的：\(intentLabel(intent.choice)) \(percent(intent.probabilities[intent.choice] ?? 0))\(alternateText)",
            String(format: "业务重要度：%.2f/2；关键事项 %@", decision.importance.score,
                   percent(decision.importance.probabilities["2"] ?? 0)),
            String(format: "业务风险：%.2f/2；明确风险 %@", decision.risk.score,
                   percent(decision.risk.probabilities["2"] ?? 0)),
            "明确时间紧迫：\(percent(decision.typedAnswers.urgent.noul))",
            "\(actionLabel(action.choice))：\(percent(action.probabilities[action.choice] ?? 0))"
        ]
    }

    static func conversationLines(_ judgment: JevConversationJudgment) -> [String] {
        let intent = judgment.intent
        let top = intent.probabilities[intent.choice] ?? 0
        let alternate = intent.probabilities.filter { $0.key != intent.choice && $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first
        let uncertain = intent.choice == "unclear" || intent.confidence < 0.6 || top < 0.6
        var lines = ["可能意图：\(socialIntentLabel(intent.choice))",
                     "模型把握：\(percent(intent.confidence))\(uncertain ? " · 判断不确定" : "")"]
        if let alternate { lines.append("另一种解释：\(socialIntentLabel(alternate.key))（模型权重 \(percent(alternate.value))）") }
        lines.append("对方可能需要：\(needLabel(judgment.needs.choice))")
        lines.append(String(format: "关系风险：%.1f/9 · 模型估计", judgment.risk.score))
        lines.append("建议动作：\(nextActionLabel(judgment.nextAction.choice))")
        lines.append(judgment.substantiveReply.noul >= 0.7
                     ? "可考虑回应已知事实；承诺仍需你确认"
                     : "先确认事实；不要猜测或急于承诺")
        if judgment.literal.noul < 0.4 { lines.append("可能存在话外之意，需结合原消息核对") }
        if judgment.tensionResolved.noul >= 0.7 { lines.append("模型认为紧张已缓解或不存在") }
        return lines
    }

    private static func socialIntentLabel(_ key: String) -> String {
        ["confirm_care": "确认你是否在乎或记得", "vent_anger": "表达不满或受伤",
         "request_action": "希望你采取具体行动", "seek_explanation": "希望得到解释",
         "casual_chat": "轻松交流", "close_topic": "接受结果并结束话题",
         "unclear": "信息不足，暂不能确定"][key] ?? "信息不足，暂不能确定"
    }
    private static func needLabel(_ key: String) -> String {
        ["apology": "对已确认的问题道歉", "action": "具体行动或落实",
         "explanation": "事实解释", "care": "倾听、关心或确认记得",
         "nothing": "无需进一步回应", "unclear": "暂不能确定"][key] ?? "暂不能确定"
    }
    private static func nextActionLabel(_ key: String) -> String {
        ["check_history": "先查记录、核实缺失事实", "apologize": "就已确认的问题道歉",
         "give_commitment": "确认可履行条件后再承诺", "explain": "解释已知事实",
         "acknowledge": "表达已听到并理解", "say_less": "简短回应或尊重结束话题",
         "make_plan": "澄清并安排下一步", "unclear": "先人工判断"][key] ?? "先人工判断"
    }

    private static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }

    private static func intentLabel(_ value: String) -> String {
        switch JevIntent(rawValue: value) {
        case .request: "提出问题或请求"
        case .inform: "告知信息"
        case .complaint: "表达不满"
        case .unclear, nil: "意图待确认"
        }
    }

    private static func actionLabel(_ value: String) -> String {
        switch JevActionCategory(rawValue: value) {
        case .clarify: "建议先澄清需求"
        case .verify: "建议先核实事实"
        case .acknowledge: "建议确认收到"
        case .some(.none): "建议暂无动作"
        case .unclear, nil: "建议人工判断"
        }
    }
}
