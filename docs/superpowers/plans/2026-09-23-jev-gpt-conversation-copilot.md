# Jev 与 GPT 按发言轮次生成回复参考 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 两个独立开关控制 Jev 逐轮判断与 GPT 回复参考；每次当前会话同步完成后自动运行已启用的能力，但绝不自动发送微信消息。

**Architecture:** 前置计划的加密归档是唯一聊天历史源。纯函数 `SpeakingRoundBuilder` 由逐条消息构建可重算轮次，`AIContextSelector` 选当前轮次和必要历史，`AIOrchestrator` 依据开关与同步代次调用 `DecisionProvider`（Jev）和 `LLMProvider`（GPT）；两个网络 Provider 仅接受经过选择的文本上下文。界面呈现可折叠判断卡及可复制草稿，不插入微信 UI。

**Tech Stack:** SwiftUI、Foundation `URLSession`、Security/Keychain、前置计划的 SQLCipher 归档、XCTest。Jev 官方 System One HTTP API 与 OpenAI Responses API；不引入 Python/Node 后台或收费 SDK。

## Global Constraints

- 依赖 `docs/superpowers/plans/2026-09-23-visible-chat-sync-archive.md` 的归档完成和验收；本计划不重写截图/OCR/滚动。
- 设置标题“启用 AI”不是开关；仅有“启用 Jev”“启用 GPT”两个独立、持久、默认关闭的开关，去掉“云端”字样。
- 原始消息逐条保存；同一确定人物连续发出的多条消息仅成一轮；Jev 只评估新建或变化的收到轮次，GPT 每次同步成功或部分完成后生成当前参考。
- Jev 是 typed judgment，不写自由文本回复；概率是模型估计，不是假定准确率。GPT-only 或 Jev 失败时必须显示“未经过 Jev 分析”。
- 只按明确披露后已启用的 Provider 发请求；未配置凭据、关闭开关、会话切换、取消时不得继续发送或展示陈旧结果。
- 仅发送所选消息文字、必要结构化元数据及媒体类型标签；不发送截图、媒体文件、整库或其他会话。不自动发给微信。
- Keychain 保存凭据；不把凭据、聊天正文或响应全文写日志。供应商数据处理与费用在启用前可查看。

---

## 文件结构

`AISecretary/AI/` 放轮次构造、上下文选择、Provider 协议、编排与模型记录；`AISecretary/AI/Providers/` 放 Jev/OpenAI HTTP 客户端；`AISecretary/App/AISettingsView.swift` 与 `RoundAnalysisView.swift` 放 UI。仅在接线时修改 `CopilotModel.swift`、`SecretaryView.swift` 和归档仓库接口；不把 HTTP 放在 View 或 `ChatMessageParser`。各文件同名测试放 `Tests/CopilotRuntimeTests/`。

### Task 1: 可重算的发言轮次与版本指纹

**Files:** Create `AISecretary/AI/SpeakingRound.swift`, `AISecretary/AI/SpeakingRoundBuilder.swift`, `Tests/CopilotRuntimeTests/SpeakingRoundBuilderTests.swift`。

**Interfaces:** `SpeakingRound(id: UUID, sessionID: UUID, messageIDs: [UUID], direction: MessageDirection, speaker: String?, needsReview: Bool, fingerprint: String)`；`SpeakingRoundBuilder.build(_ messages: [ArchivedMessage]) -> [SpeakingRound]`。指纹取有序消息 ID、正文/媒体类型、人工修正人物/时间与时间确认状态的 SHA-256；不含 `lastSeenAt`，重复观察不触发重分析。

- [ ] **Step 1: 写 RED 测试：同人连续三条是一轮；换人/我方插话/可靠时间断点则分轮；未知人物保守拆开；跨次追加一条会改变末轮指纹而不改变原始消息 ID。**

```swift
let rounds = SpeakingRoundBuilder.build([firstFromZhang, secondFromZhang, myReply])
XCTAssertEqual(rounds.map(\.messageIDs), [[firstFromZhang.id, secondFromZhang.id], [myReply.id]])
XCTAssertNotEqual(SpeakingRoundBuilder.build([firstFromZhang]).last?.fingerprint,
                  SpeakingRoundBuilder.build([firstFromZhang, secondFromZhang]).first?.fingerprint)
```

- [ ] **Step 2: 运行 `swift test --filter SpeakingRoundBuilderTests`，确认 RED。**
- [ ] **Step 3: 用稳定顺序遍历 `ArchivedMessage`，仅当方向和确认人物相同且中间无可靠时间断点时追加到当前轮次。** 不确定说话人即便 OCR 字面相同也不自动合并；`CryptoKit.SHA256` 只算指纹，ID 可由首条原始消息 ID 稳定导出；人工修正后重算相关轮次。媒体类型保留在轮次消息序列，不虚构正文。
- [ ] **Step 4: 运行聚焦测试和 `swift test`，提交 `feat: derive stable speaking rounds from archived messages`。**

### Task 2: 最小必要上下文与历史分析记录

**Files:** Create `AISecretary/AI/AIContextSelector.swift`, `AISecretary/AI/AIResult.swift`, `Tests/CopilotRuntimeTests/AIContextSelectorTests.swift`; modify `AISecretary/Archive/ArchiveRepository.swift`。

**Interfaces:** `AIContextSelector.select(target: SpeakingRound, history: [SpeakingRound], messages: [ArchivedMessage], maxCharacters: Int) -> AIContext`；`AIContext` 含 `sessionID`, `targetRoundID`, `sourceMessageIDs`, `text`, `wasTruncated`, `coverage`。`ArchiveRepository.saveAnalysis(_:)` 与 `analyses(sessionID:)` 存模型标识、结果、引用 ID、时间、指纹及是否过期；原始消息不可被分析覆盖。

- [ ] **Step 1: 写 RED 测试：只取同一会话目标轮次及最近相关历史，保持原始次序；超过 6000 字时优先保留目标轮次并标记截断；媒体只输出 `[图片]` 等标签；不确定人物/时间与部分同步状态在上下文可见；别的会话永不混入。**

```swift
let context = AIContextSelector.select(target: current, history: prior,
                                       messages: archived, maxCharacters: 6000)
XCTAssertTrue(context.sourceMessageIDs.contains(current.messageIDs[0]))
XCTAssertFalse(context.sourceMessageIDs.contains(otherSessionMessage.id))
XCTAssertFalse(context.text.contains("路演大会"))
```

- [ ] **Step 2: 运行 `swift test --filter AIContextSelectorTests`，确认 RED。**
- [ ] **Step 3: 按归档顺序格式化消息 ID、人物/时间的确认标记及类型标签；截断只从最旧历史开始，不切断目标轮次。** 若单个目标轮次仍超过上限，则不发请求并显示“本轮过长，需人工缩小范围”，而不是静默截断它。用归档事务保存分析记录；人物/时间人工更正或轮次指纹变化时把受影响分析标为 `stale`，仍可看历史但不当作当前建议。
- [ ] **Step 4: 运行聚焦测试、`ArchiveRepositoryTests`、全量 `swift test`，提交 `feat: select bounded AI context and record provenance`。**

### Task 3: 两个独立开关、凭据与启用前披露

**Files:** Create `AISecretary/AI/AISettings.swift`, `AISecretary/AI/ProviderCredentialStore.swift`, `AISecretary/App/AISettingsView.swift`, `Tests/CopilotRuntimeTests/AISettingsTests.swift`; modify `AISecretary/App/SecretaryView.swift`。

**Interfaces:** `AISettings(jevEnabled: Bool = false, gptEnabled: Bool = false)` 经 `UserDefaults` 持久化；`ProviderCredentialStore.read(_ provider: AIProviderKind) throws -> String?`, `save(_:for:) throws`, `delete(_:) throws` 用 Keychain；`AIProviderKind = jev|gpt`。没有凭据时不能呈现已启用且正在工作的状态。

- [ ] **Step 1: 写 RED 测试：首次运行两开关关闭；两开关互不影响且重启后保持；缺失凭据时开启请求被拒绝并显示配置提示；关闭后取消对应 Provider 请求但不删归档。**
- [ ] **Step 2: 运行 `swift test --filter AISettingsTests`，确认 RED。**
- [ ] **Step 3: 设置区标题只写“启用 AI”，控件分别写“启用 Jev”“启用 GPT”；在开关旁提供启用前必读说明，列出 Jev `api.typesafe.ai`、GPT `api.openai.com`、发送的文字类型、可能费用及供应商数据处理文档链接。** API Key 用 `NSSecureTextField` 输入，Keychain 存储，不经 `UserDefaults`/日志/剪贴板；关闭开关不删除已保存凭据。无凭据不得悄悄切换到其他收费模型。
- [ ] **Step 4: 运行聚焦测试和全量 `swift test`，用 VoiceOver/键盘人工检查文案与默认状态，提交 `feat: add opt-in Jev and GPT settings`。**

### Task 4: Jev typed decision Provider

**Files:** Create `AISecretary/AI/Providers/DecisionProvider.swift`, `AISecretary/AI/Providers/JevProvider.swift`, `Tests/CopilotRuntimeTests/JevProviderTests.swift`。

**Interfaces:** `DecisionProvider.evaluate(context: AIContext, apiKey: String) async throws -> JevDecision`；`JevDecision` 含 `intent`, `importance`, `risk`, `actionCategory`, `estimate`, `modelID`, `sourceMessageIDs`，并保留原始 typed answer 的受控结构。Jev 客户端只 POST `https://api.typesafe.ai/v1/systemone`，`Authorization: Bearer`，状态为所选文字/JSON，问题分别用 `choice`、`score`、`noul`。

- [ ] **Step 1: 用 `URLProtocol` 假服务写 RED 测试：请求只含当前选中消息、模型 ID 和窄问题；`choice` 带 `unclear`；响应正确解析 `answers`；401、422、429、529、超时和格式错误均成为可见失败，不产生伪造判断。**

```json
{"state":{"target":"能周五交付吗？"},"model":"jev-1.13.0","questions":{"intent":{"type":"choice","instructions":"判断当前客户轮次的沟通目的","criteria":{"request":"明确请求","unclear":"无法可靠判断"}},"urgent":{"type":"noul","instructions":"是否明确表达时间紧迫？"}}}
```

- [ ] **Step 2: 运行 `swift test --filter JevProviderTests`，确认 RED。**
- [ ] **Step 3: `URLSession` 发送官方 System One 请求，固定已核验的 `jev-1.13.0` 版本，严格解析 `Choice`/`Score`/`Noul` 及分布范围；仅将经过校验的结果转为 `JevDecision`。** 429/529 尊重 `Retry-After` 并做至多两次有界退避；取消时不重试。中文代表样本人工核对意图/风险，不把模型概率当正确率；显示规则由应用代码定义而非服务自由文本。实施时复核 [官方模型](https://docs.typesafe.ai/models)、[API](https://docs.typesafe.ai/api) 与 [置信度说明](https://docs.typesafe.ai/confidence)。
- [ ] **Step 4: 运行聚焦测试和全量 `swift test`，提交 `feat: add typed Jev judgment provider`。**

### Task 5: GPT 回复参考 Provider

**Files:** Create `AISecretary/AI/Providers/LLMProvider.swift`, `AISecretary/AI/Providers/OpenAIProvider.swift`, `Tests/CopilotRuntimeTests/OpenAIProviderTests.swift`。

**Interfaces:** `LLMProvider.suggest(context: AIContext, decision: JevDecision?, apiKey: String) async throws -> ReplySuggestion`；`ReplySuggestion(draft, strategy, usedJev, modelID, sourceMessageIDs, createdAt)`。默认模型必须选当前官方文本模型并在设置中可替换；不把模型 ID 写入解析器。

- [ ] **Step 1: 用 `URLProtocol` 写 RED 测试：POST `https://api.openai.com/v1/responses`，请求 `store:false`、只含所选文字、无截图/媒体 bytes/其他会话；无 Jev 结果时提示词仍可生成草稿，但 `usedJev=false`；401/429/5xx/空输出不保存草稿。**

```json
{"model":"gpt-5-mini","store":false,"input":[{"role":"user","content":"请依据以下已保存会话上下文给出可人工审核的回复参考，不要编造价格、交期或付款承诺。"}]}
```

- [ ] **Step 2: 运行 `swift test --filter OpenAIProviderTests`，确认 RED。**
- [ ] **Step 3: 用 `URLSession` 实现 Responses API，解析 `output` 内 `output_text`，不依赖 SDK 才有的 `output_text` 便捷属性；限制输出长度、拒绝空草稿，并将策略说明与草稿分离。** `store:false` 不等于零保留，UI 按官方 [数据控制](https://platform.openai.com/docs/models/default-usage-policies-by-endpoint) 如实披露；模型 ID、费用和 API 字段实施时再核验官方文档。
- [ ] **Step 4: 运行聚焦测试和全量 `swift test`，提交 `feat: add GPT reply suggestion provider`。**

### Task 6: 同步代次驱动的自动编排与失败隔离

**Files:** Create `AISecretary/AI/AIOrchestrator.swift`, `Tests/CopilotRuntimeTests/AIOrchestratorTests.swift`; modify `AISecretary/App/CopilotModel.swift`, `AISecretary/Archive/ArchiveRepository.swift`。

**Interfaces:** `AIOrchestrator.process(report: SyncReport, settings: AISettings) async -> AIUpdate`；`cancel(provider:)`。`AIUpdate` 含当前会话/同步 ID、逐轮 Jev 结果、GPT 参考、错误和上下文完整性；`CopilotModel` 只在代次和会话都仍匹配时发布 UI。

- [ ] **Step 1: 用假的 Provider 写 RED 测试，覆盖四种开关组合、零新增消息仍触发 GPT、Jev 只处理新增/变更的收到轮次、一人多条只一次判断、跨次延长重评、Jev 失败但 GPT-only 标记、部分完成标签、关闭时零请求、切会话后旧响应不覆盖。**

```swift
XCTAssertEqual(fakeDecision.calls.map(\.targetRoundID), [newIncomingRound.id])
XCTAssertEqual(fakeLLM.calls.count, 1)
XCTAssertFalse(update.reply?.usedJev ?? true)
XCTAssertEqual(update.sessionID, currentSessionID)
```

- [ ] **Step 2: 运行 `swift test --filter AIOrchestratorTests`，确认 RED。**
- [ ] **Step 3: 每次同步完成/部分完成先从归档重建轮次，按指纹查已存判断，只调用新/变化的收到轮次；Jev 成功后 GPT 参考最新有效判断，失败时 GPT 只用归档上下文。** GPT 开启时每次同步重新生成一次参考，含零新增情况，以最新已归档的收到轮次为目标；若该会话从未有收到消息，显示“暂无待回复的收到消息”且不发无目标请求。显式提示可能费用。关闭开关取消对应在途任务，切换会话或新代次时取消旧任务并拒绝旧结果发布；已提交原始聊天绝不回滚。
- [ ] **Step 4: 运行聚焦测试与全量 `swift test`，提交 `feat: orchestrate per-round Jev and GPT after sync`。**

### Task 7: 逐轮折叠卡、回复区与最终验收

**Files:** Create `AISecretary/App/RoundAnalysisView.swift`, `Tests/CopilotRuntimeTests/RoundAnalysisPresentationTests.swift`; modify `AISecretary/App/SecretaryView.swift`, `AISecretary/App/CopilotModel.swift`, `README.md`, `docs/verification.md`。

**Interfaces:** 每个新或变化的收到轮次一张默认折叠卡；折叠显示意图/重要性/风险及“模型估计”标记；展开显示问题、候选、概率/置信提示和原始消息引用。回复区显示 `draft`, `strategy`, `未经过 Jev 分析`/`上下文可能不完整`；仅复制、编辑和删除，无发送动作。

- [ ] **Step 1: 写 RED 测试：三条同人一轮只一张卡；低把握/OCR 不确定显示“需核对”；GPT-only/Jev 失败显示原样标签；人工修正后旧卡显示历史/过期，不能当当前建议；关闭两个开关不显示“正在分析”。**
- [ ] **Step 2: 运行 `swift test --filter RoundAnalysisPresentationTests`，确认 RED。**
- [ ] **Step 3: 在现有浅色磨砂浮窗内加可折叠卡与草稿，维持 `PanelSizePolicy` 的不超微信主窗高度、可调宽度和不抢焦点。** 概率展示为“模型估计”，不宣称业务事实；复制仍走现有 `MessageClipboardWriter`，失败不丢原剪贴板；草稿编辑只更新建议，不修改归档原文。
- [ ] **Step 4: 运行聚焦测试、全量 `swift test`、`bash scripts/build-app.sh`、`codesign --verify --strict build/AI秘书.app`。** 再以匿名中文业务样本手工评估 Jev/GPT 内容；真实调用必须由用户在应用内配置自己的凭据和同意数据传输，未实际请求不能说模型已运行。确认两个开关分别关闭时没有出站请求，且无自动微信发送。写明未验收项并提交 `feat: present Jev round cards and GPT reference`。

## 完成条件与交接

两开关组合和轮次合并必须有 RED→GREEN 自动测试；网络请求/失败、Keychain 与费用披露、陈旧结果隔离要独立检查。源代码测试和签名只证明本地构建，不证明真实模型内容质量或第三方数据处理结果。不要自动安装或替换 `/Applications/AI秘书.app`；旧安装版先备份，安装验收需用户明确同意。
