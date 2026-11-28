import Foundation

protocol AIAnalysisArchiving {
    func messages(sessionID: UUID) throws -> [ArchivedMessage]
    func analyses(sessionID: UUID) throws -> [AIResult]
    func saveAnalysis(_ result: AIResult) throws
}

extension ArchiveRepository: AIAnalysisArchiving {}

enum AIUpdateStatus: Equatable {
    case unsupportedSource, notProcessed, processed, superseded
}

struct AIUpdate {
    let sessionID: UUID
    let syncID: UUID
    let generation: UInt64
    let syncStatus: SyncRunStatus
    let coverage: SyncCoverage
    var status: AIUpdateStatus
    var reason: String?
    var decisions: [UUID: JevDecision] = [:]
    var decisionTargetMessageIDs: [UUID: UUID] = [:]
    var latestDecision: JevDecision?
    var reply: ReplySuggestion?
    var replyTargetMessageID: UUID?
    var errors: [AIProviderKind: String] = [:]
    var archiveMessageCount = 0
    var contextWasTruncated = false
    var contextScope: String {
        (archiveMessageCount > 0 ? "含 \(archiveMessageCount) 条历史归档 · 较新优先" : "本次未纳入历史归档")
            + (contextWasTruncated ? " · 上下文已截断" : "")
    }
}

/// Accepts only reports from the authorized visible-window history collector in production.
@MainActor
final class AIOrchestrator {
    private let archive: AIAnalysisArchiving
    private let decisionProvider: DecisionProvider
    private let llmProvider: LLMProvider
    private let credentials: ProviderCredentialStoring
    private let acceptsInjectedReports: Bool
    private var generation: UInt64 = 0
    private var jevRevision: UInt64 = 0
    private var gptRevision: UInt64 = 0
    private var jevTask: Task<JevDecision, Error>?
    private var gptTask: Task<ReplySuggestion, Error>?
    private var rankingTask: Task<ReplySuggestion, Error>?

    init(archive: AIAnalysisArchiving, decisionProvider: DecisionProvider,
         llmProvider: LLMProvider, credentials: ProviderCredentialStoring) {
        self.archive = archive
        self.decisionProvider = decisionProvider
        self.llmProvider = llmProvider
        self.credentials = credentials
        self.acceptsInjectedReports = false
    }

    #if DEBUG
    /// Fake-provider tests only. Release builds cannot opt injected page reports into model requests.
    static func testing(archive: AIAnalysisArchiving, decisionProvider: DecisionProvider,
                        llmProvider: LLMProvider, credentials: ProviderCredentialStoring) -> AIOrchestrator {
        AIOrchestrator(archive: archive, decisionProvider: decisionProvider,
                       llmProvider: llmProvider, credentials: credentials, acceptsInjectedReports: true)
    }

    private init(archive: AIAnalysisArchiving, decisionProvider: DecisionProvider,
                 llmProvider: LLMProvider, credentials: ProviderCredentialStoring, acceptsInjectedReports: Bool) {
        self.archive = archive
        self.decisionProvider = decisionProvider
        self.llmProvider = llmProvider
        self.credentials = credentials
        self.acceptsInjectedReports = acceptsInjectedReports
    }
    #endif

    func cancel(provider: AIProviderKind) {
        rankingTask?.cancel(); rankingTask = nil
        if provider == .jev { jevRevision &+= 1; jevTask?.cancel(); jevTask = nil }
        else { gptRevision &+= 1; gptTask?.cancel(); gptTask = nil }
    }

    func cancelAll() {
        generation &+= 1
        cancel(provider: .jev)
        cancel(provider: .gpt)
    }

    func process(report: SyncReport, settings: AISettings, visibleMessageIDs: Set<UUID>? = nil,
                 visibleMessages: [ArchivedMessage]? = nil, archiveIDs: [UUID: UUID] = [:],
                 isVisiblePageCurrent: (() -> Bool)? = nil,
                 runJev: Bool? = nil, runGPT: Bool? = nil,
                 background: ConversationBackground? = nil) async -> AIUpdate {
        cancelAll()
        let run = generation
        return await withTaskCancellationHandler {
            await processRun(report: report, settings: settings, run: run,
                             visibleMessageIDs: visibleMessageIDs, visibleMessages: visibleMessages, archiveIDs: archiveIDs,
                             isVisiblePageCurrent: isVisiblePageCurrent, runJev: runJev, runGPT: runGPT, background: background)
        } onCancel: {
            Task { @MainActor in
                if self.generation == run { self.cancelAll() }
            }
        }
    }

    private func processRun(report: SyncReport, settings: AISettings, run: UInt64,
                            visibleMessageIDs: Set<UUID>?, visibleMessages: [ArchivedMessage]?, archiveIDs: [UUID: UUID],
                            isVisiblePageCurrent: (() -> Bool)?, runJev: Bool?, runGPT: Bool?,
                            background: ConversationBackground?) async -> AIUpdate {
        var update = AIUpdate(sessionID: report.sessionID, syncID: report.syncID, generation: run,
                              syncStatus: report.status, coverage: report.coverage,
                              status: .notProcessed, reason: report.coverage == .partial ? report.reason : nil)
        guard acceptsInjectedReports || report.source == .visibleWindow || report.source == .visiblePage else {
            update.status = .unsupportedSource
            update.reason = "只处理真实可见窗口同步"
            return update
        }
        guard report.status == .complete || report.status == .partial else {
            update.reason = report.reason
            return update
        }
        guard report.source != .visiblePage || !(visibleMessageIDs?.isEmpty ?? true) else {
            update.reason = "当前屏没有可验证的文字消息"
            return update
        }
        if let visibleMessages {
            guard report.source == .visiblePage, isVisiblePageCurrent != nil,
                  Set(visibleMessages.map(\.id)) == visibleMessageIDs,
                  visibleMessages.allSatisfy({ $0.sessionID == report.sessionID }) else {
                update.status = .unsupportedSource
                update.reason = "当前屏文字来源不匹配"
                return update
            }
        }
        let useJev = settings.jevEnabled && (runJev ?? true)
        let useGPT = settings.gptEnabled && (runGPT ?? true)
        guard useJev || useGPT else {
            update.status = .processed
            return update
        }
        let messages: [ArchivedMessage]
        let archiveHistory: [ArchivedMessage]
        let existing: [AIResult]
        do {
            let stored = try archive.messages(sessionID: report.sessionID)
            messages = visibleMessages ?? (report.source == .visiblePage
                ? stored.filter { visibleMessageIDs?.contains($0.id) == true } : stored)
            archiveHistory = report.source == .visiblePage
                ? AIArchiveHistory.prior(stored: stored, current: messages, archiveIDs: archiveIDs, sessionID: report.sessionID) : []
            existing = visibleMessages == nil ? try archive.analyses(sessionID: report.sessionID) : []
        } catch {
            update.reason = "无法读取加密归档，未请求 AI"
            return update
        }
        let rounds = SpeakingRoundBuilder.build(messages)
        let incoming = rounds.filter { $0.direction == .incoming }
        guard let latest = incoming.last else {
            update.reason = "暂无待回复的收到消息"
            update.status = .processed
            return update
        }
        update.status = .processed

        let latestContext = AIContextSelector.select(target: latest, history: rounds, messages: messages,
            maxCharacters: 6000, coverage: report.coverage, background: background, archiveHistory: archiveHistory)
        update.archiveMessageCount = latestContext.archiveMessageCount
        update.contextWasTruncated = latestContext.wasTruncated

        if useJev {
            for round in incoming {
                guard current(run) else { return superseded(update) }
                guard settings.jevEnabled else { break }
                let context = AIContextSelector.select(target: round, history: rounds, messages: messages,
                                                       maxCharacters: 6000, coverage: report.coverage, background: background, archiveHistory: archiveHistory)
                guard context.canRequest else {
                    update.errors[.jev] = context.blockedReason
                    continue
                }
                guard fresh(context, visibleMessageIDs: visibleMessageIDs,
                            visibleMessages: visibleMessages, archiveIDs: archiveIDs, isVisiblePageCurrent: isVisiblePageCurrent) else {
                    return superseded(update)
                }
                if context.archiveMessageCount == 0, background?.isEmpty != false, let saved = existing.last(where: { !$0.isStale && $0.modelID == JevProvider.modelID
                    && $0.targetRoundID == round.id && $0.fingerprint == round.fingerprint
                    && $0.sourceFingerprints == context.sourceFingerprints }),
                    let decision = try? JSONDecoder().decode(JevDecision.self, from: Data(saved.result.utf8)),
                    decision.modelID == JevProvider.modelID,
                    decision.questionVersion == 2,
                    decision.sourceMessageIDs == context.sourceMessageIDs {
                    update.decisions[round.id] = decision
                    update.decisionTargetMessageIDs[round.id] = round.messageIDs.last
                    continue
                }
                guard let key = credential(.jev, update: &update) else { break }
                let requestRevision = jevRevision
                let request = Task { try await decisionProvider.evaluate(context: context, apiKey: key) }
                jevTask = request
                do {
                    let decision = try await request.value
                    if generation == run { jevTask = nil }
                    guard current(run), jevRevision == requestRevision else { return superseded(update) }
                    guard settings.jevEnabled else { break }
                    guard decision.modelID == JevProvider.modelID,
                          decision.sourceMessageIDs == context.sourceMessageIDs else {
                        update.errors[.jev] = "Jev 返回的模型或来源不匹配，已忽略判断。"
                        continue
                    }
                    guard fresh(context, visibleMessageIDs: visibleMessageIDs,
                                visibleMessages: visibleMessages, archiveIDs: archiveIDs, isVisiblePageCurrent: isVisiblePageCurrent) else {
                        return superseded(update)
                    }
                    if report.source == .visiblePage || background?.isEmpty == false {
                        update.decisions[round.id] = decision
                        update.decisionTargetMessageIDs[round.id] = round.messageIDs.last
                        continue
                    }
                    let analysis = AIResult(id: UUID(), sessionID: report.sessionID,
                        targetRoundID: round.id, fingerprint: round.fingerprint,
                        sourceMessageIDs: context.sourceMessageIDs, sourceFingerprints: context.sourceFingerprints,
                        modelID: decision.modelID, result: String(decoding: try JSONEncoder().encode(decision), as: UTF8.self),
                        createdAt: Date(), isStale: false)
                    try archive.saveAnalysis(analysis)
                    guard current(run), jevRevision == requestRevision, settings.jevEnabled,
                          fresh(context, visibleMessageIDs: visibleMessageIDs,
                                visibleMessages: visibleMessages, archiveIDs: archiveIDs, isVisiblePageCurrent: isVisiblePageCurrent),
                          try archive.analyses(sessionID: report.sessionID).contains(where: { $0.id == analysis.id && !$0.isStale }) else {
                        return superseded(update)
                    }
                    update.decisions[round.id] = decision
                    update.decisionTargetMessageIDs[round.id] = round.messageIDs.last
                } catch {
                    if generation == run { jevTask = nil }
                    guard current(run), jevRevision == requestRevision else { return superseded(update) }
                    if settings.jevEnabled {
                        update.errors[.jev] = providerFailure(error, provider: .jev)
                            + "GPT 将不使用 Jev 结果。"
                    }
                }
            }
        }

        guard current(run) else { return superseded(update) }
        update.latestDecision = update.decisions[latest.id]
        if useGPT {
            let context = latestContext
            guard context.canRequest else {
                update.reason = context.blockedReason
                return update
            }
            guard fresh(context, requireLatestIncoming: true,
                        visibleMessageIDs: visibleMessageIDs, visibleMessages: visibleMessages, archiveIDs: archiveIDs,
                        isVisiblePageCurrent: isVisiblePageCurrent) else { return superseded(update) }
            let decision = update.decisions[latest.id].flatMap {
                $0.sourceMessageIDs == context.sourceMessageIDs ? $0 : nil
            }
            if report.source == .visiblePage, context.archiveMessageCount == 0, background?.isEmpty != false,
               let saved = existing.last(where: { !$0.isStale && $0.modelID == "codex-cli"
                   && $0.targetRoundID == latest.id && $0.fingerprint == latest.fingerprint
                   && $0.sourceFingerprints == context.sourceFingerprints }),
               let suggestion = try? JSONDecoder().decode(ReplySuggestion.self,
                   from: Data(saved.result.utf8)),
               suggestion.candidates?.count == 3,
               suggestion.concreteRequest?.isGrounded(in: context) == true,
               suggestion.sourceMessageIDs == context.sourceMessageIDs,
               suggestion.usedJev == (decision != nil) {
                update.reply = suggestion
                update.replyTargetMessageID = latest.messageIDs.last
                return update
            }
            let requestRevision = gptRevision
            let decisionRevision = decision == nil ? nil : jevRevision
            let request = Task { try await llmProvider.suggest(context: context, decision: decision) }
            gptTask = request
            do {
                var suggestion = try await request.value
                if generation == run { gptTask = nil }
                guard current(run), gptRevision == requestRevision,
                      decisionRevision == nil || (settings.jevEnabled && jevRevision == decisionRevision) else {
                    return superseded(update)
                }
                guard settings.gptEnabled else { return update }
                guard suggestion.sourceMessageIDs == context.sourceMessageIDs,
                      !suggestion.usedJev || decision != nil,
                      fresh(context, requireLatestIncoming: true,
                            visibleMessageIDs: visibleMessageIDs, visibleMessages: visibleMessages, archiveIDs: archiveIDs,
                            isVisiblePageCurrent: isVisiblePageCurrent) else { return superseded(update) }
                if useJev, decision != nil, suggestion.candidates?.count == 3,
                   let key = credential(.jev, update: &update) {
                    let revision = jevRevision
                    let unranked = suggestion
                    let rank = Task { try await decisionProvider.rank(context: context, suggestion: unranked, apiKey: key) }
                    rankingTask = rank
                    do {
                        let ranked = try await rank.value
                        guard ranked.sourceMessageIDs == suggestion.sourceMessageIDs,
                              ranked.modelID == suggestion.modelID,
                              ranked.concreteRequest == suggestion.concreteRequest,
                              let items = ranked.candidates, items.count == 3,
                              Set(items.map(\.id)) == Set(unranked.displayedCandidates.map(\.id)),
                              items.allSatisfy({ item in
                                  unranked.displayedCandidates.contains { $0.id == item.id && $0.text == item.text && $0.strategy == item.strategy }
                              }) else { throw JevProviderError.malformedResponse }
                        suggestion = ranked
                    } catch {
                        update.errors[.jev] = "候选排序失败，保留未排序回复。" + providerFailure(error, provider: .jev)
                    }
                    if generation == run { rankingTask = nil }
                    guard current(run), jevRevision == revision, settings.jevEnabled,
                          gptRevision == requestRevision, settings.gptEnabled,
                          fresh(context, requireLatestIncoming: true, visibleMessageIDs: visibleMessageIDs,
                                visibleMessages: visibleMessages, archiveIDs: archiveIDs, isVisiblePageCurrent: isVisiblePageCurrent) else {
                        return superseded(update)
                    }
                }
                if report.source == .visiblePage || background?.isEmpty == false {
                    update.reply = suggestion
                    update.replyTargetMessageID = latest.messageIDs.last
                    return update
                }
                let analysis = AIResult(id: UUID(), sessionID: report.sessionID,
                    targetRoundID: latest.id, fingerprint: latest.fingerprint,
                    sourceMessageIDs: context.sourceMessageIDs, sourceFingerprints: context.sourceFingerprints,
                    modelID: suggestion.modelID, result: String(decoding: try JSONEncoder().encode(suggestion), as: UTF8.self),
                    createdAt: suggestion.createdAt, isStale: false)
                try archive.saveAnalysis(analysis)
                guard current(run), gptRevision == requestRevision, settings.gptEnabled,
                      decisionRevision == nil || (settings.jevEnabled && jevRevision == decisionRevision),
                      fresh(context, requireLatestIncoming: true,
                            visibleMessageIDs: visibleMessageIDs, visibleMessages: visibleMessages, archiveIDs: archiveIDs,
                            isVisiblePageCurrent: isVisiblePageCurrent),
                      try archive.analyses(sessionID: report.sessionID).contains(where: { $0.id == analysis.id && !$0.isStale }) else {
                    return superseded(update)
                }
                update.reply = suggestion
                update.replyTargetMessageID = latest.messageIDs.last
            } catch {
                if generation == run { gptTask = nil }
                guard current(run), gptRevision == requestRevision else { return superseded(update) }
                if settings.gptEnabled { update.errors[.gpt] = providerFailure(error, provider: .gpt) }
            }
        }
        return update
    }

    private func providerFailure(_ error: Error, provider: AIProviderKind) -> String {
        if let error = error as? CodexAppServerError, case .turnFailed = error {
            return "Codex 本次处理失败。请检查所选 Codex 账号的登录状态或额度。"
        }
        if let error = error as? JevProviderError { return error.errorDescription ?? "Jev 判断失败。" }
        if let error = error as? CodexProviderError { return error.errorDescription ?? "Codex 回复参考失败。" }
        if let error = error as? CodexAppServerError { return error.errorDescription ?? "Codex 处理失败。" }
        if let error = error as? URLError {
            return "\(provider.title) 网络请求失败（\(error.code.rawValue)），请检查网络后重试。"
        }
        return "\(provider.title) 分析失败，请稍后重试。"
    }

    private func credential(_ provider: AIProviderKind, update: inout AIUpdate) -> String? {
        do {
            guard let key = try credentials.read(provider), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                update.errors[provider] = "缺少 \(provider.title) API Key，未请求 AI。"
                return nil
            }
            return key
        } catch {
            update.errors[provider] = "无法读取 \(provider.title) API Key，未请求 AI。"
            return nil
        }
    }

    private func current(_ run: UInt64) -> Bool { generation == run && !Task.isCancelled }

    private func fresh(_ context: AIContext, requireLatestIncoming: Bool = false,
                       visibleMessageIDs: Set<UUID>? = nil, visibleMessages: [ArchivedMessage]? = nil, archiveIDs: [UUID: UUID] = [:],
                       isVisiblePageCurrent: (() -> Bool)? = nil) -> Bool {
        if visibleMessages != nil, isVisiblePageCurrent?() != true { return false }
        guard let stored = try? archive.messages(sessionID: context.sessionID) else { return false }
        let latest = visibleMessages ?? (visibleMessageIDs.map { ids in stored.filter { ids.contains($0.id) } } ?? stored)
        let rounds = SpeakingRoundBuilder.build(latest)
        guard let target = rounds.first(where: { $0.id == context.targetRoundID }) else { return false }
        if requireLatestIncoming {
            guard let last = rounds.last(where: { $0.direction == .incoming }),
                  last.id == target.id, last.fingerprint == target.fingerprint else { return false }
        }
        let selected = AIContextSelector.select(target: target, history: rounds, messages: latest,
                                                maxCharacters: 6000, coverage: context.coverage, background: context.background,
                                                archiveHistory: visibleMessageIDs == nil ? [] : AIArchiveHistory.prior(
                                                    stored: stored, current: latest, archiveIDs: archiveIDs, sessionID: context.sessionID))
        return selected.canRequest && selected.sourceMessageIDs == context.sourceMessageIDs
            && selected.sourceFingerprints == context.sourceFingerprints && selected.text == context.text
            && selected.recencyWeights == context.recencyWeights
    }

    private func superseded(_ update: AIUpdate) -> AIUpdate {
        var update = update
        update.status = .superseded
        update.decisions = [:]
        update.decisionTargetMessageIDs = [:]
        update.latestDecision = nil
        update.reply = nil
        update.replyTargetMessageID = nil
        update.reason = "同步代次、AI 开关或归档内容已变化，旧结果不会展示"
        return update
    }
}
