import XCTest
@testable import CopilotRuntime

final class AIOrchestratorTests: XCTestCase {
    @MainActor
    func testMappedVisiblePageUsesHistoryAndRejectsInFlightArchiveEdit() async throws {
        for mutate in [false, true] {
            let fixture = try archive(["旧版预算说明", "这版要分项", "之后才发送的取消消息"])
            let stored = try fixture.repository.messages(sessionID: syncSession)
            let visibleMessages = syncPage(["这版要分项"]).messages
            let jev = FakeDecisionProvider(), gpt = FakeLLMProvider()
            if mutate {
                jev.onEvaluate = {
                    try? fixture.repository.updateRecognizedMessage(id: stored[0].id, sessionID: syncSession,
                        field: .content, value: "人工纠正后的预算说明")
                }
            }
            let credentials = FakeAICredentials(); credentials.values[.jev] = "fixture"
            let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                llmProvider: gpt, credentials: credentials)
            let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 0,
                scannedPages: 1, coverage: .partial, status: .partial, reason: "当前屏", source: .visiblePage)
            let update = await engine.process(report: visible,
                settings: enabledSettings(credentials: credentials, jev: true, gpt: true),
                visibleMessageIDs: Set(visibleMessages.map(\.id)), visibleMessages: visibleMessages,
                archiveIDs: [visibleMessages[0].id: stored[1].id], isVisiblePageCurrent: { true })
            XCTAssertEqual(jev.calls.first?.sourceMessageIDs, [stored[0].id, visibleMessages[0].id])
            XCTAssertFalse(jev.calls[0].text.contains("之后才发送"))
            if mutate {
                XCTAssertEqual(update.status, .superseded)
                XCTAssertNil(update.reply)
                XCTAssertTrue(gpt.calls.isEmpty)
            } else {
                XCTAssertEqual(update.archiveMessageCount, 1)
                XCTAssertNotNil(update.reply)
                XCTAssertEqual(gpt.calls.first?.sourceMessageIDs, [stored[0].id, visibleMessages[0].id])
            }
        }
    }

    @MainActor
    func testUnarchivedVisiblePageUsesOnlyCurrentOCRMessages() async throws {
        let fixture = try archive(["历史归档消息"])
        let pageMessages = syncPage(["现在看到的第一条", "现在看到的第二条"]).messages
        let pageIDs = Set(pageMessages.map(\.id))
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                    llmProvider: gpt, credentials: credentials)
        let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 0,
                                 scannedPages: 1, coverage: .partial, status: .partial,
                                 reason: "当前屏", source: .visiblePage)

        let update = await engine.process(report: visible,
            settings: enabledSettings(credentials: credentials, jev: true, gpt: true),
            visibleMessageIDs: pageIDs, visibleMessages: pageMessages,
            isVisiblePageCurrent: { true })

        XCTAssertEqual(jev.calls.count, 1, "\(update.status) \(update.reason ?? "") \(update.errors)")
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertEqual(Set(jev.calls[0].sourceMessageIDs), pageIDs)
        XCTAssertEqual(Set(gpt.calls[0].sourceMessageIDs), pageIDs)
        XCTAssertNotNil(update.reply)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testVisiblePageChangeDiscardsProviderResult() async throws {
        let fixture = try archive([])
        let pageMessages = syncPage(["当前消息"]).messages
        let jev = FakeDecisionProvider()
        var stillVisible = true
        jev.onEvaluate = { stillVisible = false }
        let credentials = FakeAICredentials()
        credentials.values[.jev] = "fixture"
        let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                    llmProvider: FakeLLMProvider(), credentials: credentials)
        let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 0,
                                 scannedPages: 1, coverage: .partial, status: .partial,
                                 reason: "当前屏", source: .visiblePage)

        let update = await engine.process(report: visible,
            settings: enabledSettings(credentials: credentials, jev: true, gpt: false),
            visibleMessageIDs: Set(pageMessages.map(\.id)), visibleMessages: pageMessages,
            isVisiblePageCurrent: { stillVisible })

        XCTAssertEqual(update.status, .superseded)
        XCTAssertTrue(update.decisions.isEmpty)
    }

    @MainActor
    func testVisiblePageIncludesPriorArchiveAndKeepsIndependentProviderSwitches() async throws {
        let fixture = try archive(["旧消息", "当前第一条", "当前第二条"])
        let messages = try fixture.repository.messages(sessionID: syncSession)
        let visibleIDs = Set(messages.suffix(2).map(\.id))
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                    llmProvider: gpt, credentials: credentials)
        let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 0,
                                 scannedPages: 1, coverage: .partial, status: .partial,
                                 reason: "当前屏", source: .visiblePage)

        let jevOnly = await engine.process(report: visible, settings: settings,
                                           visibleMessageIDs: visibleIDs, runJev: true, runGPT: false)
        XCTAssertEqual(jev.calls.count, 1, "\(jevOnly.status) \(jevOnly.reason ?? "") \(jevOnly.errors)")
        XCTAssertEqual(jev.calls[0].sourceMessageIDs, messages.map(\.id))
        XCTAssertTrue(gpt.calls.isEmpty)
        XCTAssertEqual(jevOnly.decisions.count, 1, "\(jevOnly.status) \(jevOnly.reason ?? "") \(jevOnly.errors)")
        XCTAssertEqual(jevOnly.decisionTargetMessageIDs[messages[1].id], messages[2].id)

        let gptOnly = await engine.process(report: visible, settings: settings,
                                           visibleMessageIDs: visibleIDs, runJev: false, runGPT: true)
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertEqual(gpt.calls[0].sourceMessageIDs, messages.map(\.id))
        XCTAssertEqual(gptOnly.replyTargetMessageID, messages[2].id)
        XCTAssertNotNil(gptOnly.reply)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testProductionEntryRejectsInjectedReportBeforeReadingCredentialsOrCallingProviders() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                    llmProvider: gpt, credentials: credentials)
        let readsBeforeProcess = credentials.readCount

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertEqual(update.status, .unsupportedSource)
        XCTAssertNil(update.reply)
        XCTAssertTrue(update.decisions.isEmpty)
        XCTAssertEqual(credentials.readCount, readsBeforeProcess)
        XCTAssertEqual(jev.calls.count, 0)
        XCTAssertEqual(gpt.calls.count, 0)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testIndependentSwitchesAndZeroNewStillGenerateGPTReference() async throws {
        for (useJev, useGPT) in [(false, false), (true, false), (false, true), (true, true)] {
            let fixture = try archive(["需要报价"])
            let jev = FakeDecisionProvider()
            let gpt = FakeLLMProvider()
            let credentials = FakeAICredentials()
            credentials.values = [.jev: "fixture", .gpt: "fixture"]
            let settings = enabledSettings(credentials: credentials, jev: useJev, gpt: useGPT)
            let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                                llmProvider: gpt, credentials: credentials)

            let update = await engine.process(report: report(inserted: 0), settings: settings)

            XCTAssertEqual(jev.calls.count, useJev ? 1 : 0)
            XCTAssertEqual(gpt.calls.count, useGPT ? 1 : 0)
            XCTAssertEqual(update.reply != nil, useGPT)
            if useGPT { XCTAssertEqual(update.reply?.usedJev, useJev) }
            XCTAssertEqual(update.sessionID, syncSession)
            XCTAssertEqual(update.syncID, report().syncID)
            XCTAssertEqual(update.coverage, .partial)
            XCTAssertEqual(update.reason, "fixture")
            XCTAssertEqual(update.status, .processed)
        }
    }

    @MainActor
    func testOnePersonMultiMessageIsOneDecisionAndExtensionReevaluates() async throws {
        let fixture = try archive(["第一条", "第二条"])
        let jev = FakeDecisionProvider()
        let credentials = FakeAICredentials()
        credentials.values[.jev] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: false)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: FakeLLMProvider(), credentials: credentials)
        let first = await engine.process(report: report(), settings: settings)
        let second = await engine.process(report: report(), settings: settings)
        XCTAssertEqual(jev.calls.count, 1)
        XCTAssertEqual(first.decisions.count, 1)
        XCTAssertEqual(second.decisions.count, 1)
        XCTAssertEqual(jev.calls[0].sourceMessageIDs.count, 2)

        _ = try fixture.repository.insertPage(syncPage(["第三条"]).messages, sessionID: syncSession, syncID: UUID())
        let extended = await engine.process(report: report(inserted: 1), settings: settings)
        XCTAssertEqual(jev.calls.count, 2)
        XCTAssertEqual(jev.calls[1].sourceMessageIDs.count, 3)
        XCTAssertEqual(extended.decisions.count, 1)
        let stored = try fixture.repository.analyses(sessionID: syncSession)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored[0].isStale)
        XCTAssertFalse(stored[1].isStale)
    }

    @MainActor
    func testJevFailureStillGeneratesExplicitGPTOnlySuggestion() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        jev.error = JevProviderError.http(529)
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertEqual(jev.calls.count, 1)
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertNil(gpt.decisions[0])
        XCTAssertFalse(try XCTUnwrap(update.reply).usedJev)
        XCTAssertEqual(update.errors[.jev], "Jev 请求失败（HTTP 529），请检查配置或稍后重试。GPT 将不使用 Jev 结果。")
        XCTAssertEqual(try fixture.repository.analyses(sessionID: syncSession).count, 1)
    }

    @MainActor
    func testCodexFailureShowsActionableCauseWithoutSavingDraft() async throws {
        let fixture = try archive(["需要报价"])
        let gpt = FakeLLMProvider()
        gpt.error = CodexAppServerError.turnFailed
        let settings = enabledSettings(credentials: FakeAICredentials(), jev: false, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository,
            decisionProvider: FakeDecisionProvider(), llmProvider: gpt, credentials: FakeAICredentials())
        let update = await engine.process(report: report(), settings: settings)
        XCTAssertNil(update.reply)
        XCTAssertEqual(update.errors[.gpt], "Codex 本次处理失败。请检查所选 Codex 账号的登录状态或额度。")
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testNoIncomingTargetOrOversizedTargetNeverSends() async throws {
        for messages in [[], [String(repeating: "字", count: 6001)]] {
            let fixture = try archive(messages)
            let jev = FakeDecisionProvider()
            let gpt = FakeLLMProvider()
            let credentials = FakeAICredentials()
            credentials.values = [.jev: "fixture", .gpt: "fixture"]
            let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
            let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                                llmProvider: gpt, credentials: credentials)
            let update = await engine.process(report: report(), settings: settings)
            XCTAssertEqual(jev.calls.count, 0)
            XCTAssertEqual(gpt.calls.count, 0)
            XCTAssertNotNil(update.reason)
        }
    }

    @MainActor
    func testCancelledOrFailedSyncNeverSends() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)
        for status in [SyncRunStatus.cancelled, .failed] {
            let update = await engine.process(report: report(status: status), settings: settings)
            XCTAssertEqual(update.status, .notProcessed)
        }
        XCTAssertEqual(jev.calls.count, 0)
        XCTAssertEqual(gpt.calls.count, 0)
    }

    @MainActor
    func testArchiveChangesDuringJevRequestDiscardOldResultAndDoNotCallGPT() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        jev.onEvaluate = {
            _ = try! fixture.repository.insertPage(syncPage(["补充规格"]).messages,
                                                  sessionID: syncSession, syncID: UUID())
        }
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertEqual(update.status, .superseded)
        XCTAssertNil(update.reply)
        XCTAssertEqual(gpt.calls.count, 0)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testArchiveMutationDuringSaveCannotPublishStaleJevOrGPT() async throws {
        for (useJev, useGPT) in [(true, false), (false, true)] {
            let fixture = try archive(["需要报价"])
            let mutating = MutatingAnalysisArchive(repository: fixture.repository)
            let jev = FakeDecisionProvider()
            let gpt = FakeLLMProvider()
            let credentials = FakeAICredentials()
            credentials.values = [.jev: "fixture", .gpt: "fixture"]
            let settings = enabledSettings(credentials: credentials, jev: useJev, gpt: useGPT)
            let engine = AIOrchestrator.testing(archive: mutating, decisionProvider: jev,
                                                llmProvider: gpt, credentials: credentials)

            let update = await engine.process(report: report(), settings: settings)

            XCTAssertEqual(update.status, .superseded)
            XCTAssertNil(update.reply)
            XCTAssertTrue(update.decisions.isEmpty)
            XCTAssertEqual(try fixture.repository.analyses(sessionID: syncSession).first?.isStale, true)
        }
    }

    @MainActor
    func testUnexpectedJevModelIDCannotBeSavedOrForwardedToGPT() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        jev.modelID = "unverified-model"
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertTrue(update.decisions.isEmpty)
        XCTAssertNil(gpt.decisions.first!)
        XCTAssertEqual(update.reply?.usedJev, false)
        XCTAssertEqual(try fixture.repository.analyses(sessionID: syncSession).count, 1)
    }

    @MainActor
    func testArchiveChangeAfterInitialReadBlocksRequestsBeforeSendingText() async throws {
        let fixture = try archive(["需要报价"])
        let mutating = MutatingAnalysisArchive(repository: fixture.repository)
        mutating.mutateAfterFirstAnalysisRead = true
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: mutating, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertEqual(update.status, .superseded)
        XCTAssertTrue(jev.calls.isEmpty)
        XCTAssertTrue(gpt.calls.isEmpty)
    }

    @MainActor
    func testDisablingGPTCancelsInFlightRequestWithoutSavingSuggestion() async throws {
        let fixture = try archive(["需要报价"])
        let gpt = FakeLLMProvider()
        gpt.delayNanoseconds = 5_000_000_000
        let credentials = FakeAICredentials()
        credentials.values[.gpt] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: false, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository,
                                            decisionProvider: FakeDecisionProvider(),
                                            llmProvider: gpt, credentials: credentials)
        settings.onDisable = { engine.cancel(provider: $0) }
        let pending = Task { await engine.process(report: report(), settings: settings) }
        for _ in 0..<100 where gpt.calls.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertTrue(settings.setEnabled(false, for: .gpt))
        let update = await pending.value
        XCTAssertNil(update.reply)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testNewSyncGenerationCancelsOldResultBeforePublication() async throws {
        let fixture = try archive(["需要报价"])
        let gpt = FakeLLMProvider()
        gpt.delayNanoseconds = 5_000_000_000
        let credentials = FakeAICredentials()
        credentials.values[.gpt] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: false, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository,
                                            decisionProvider: FakeDecisionProvider(),
                                            llmProvider: gpt, credentials: credentials)
        let previous = Task { await engine.process(report: report(), settings: settings) }
        for _ in 0..<100 where gpt.calls.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gpt.calls.count, 1)
        gpt.delayNanoseconds = 0
        let current = await engine.process(report: report(inserted: 0), settings: settings)
        let old = await previous.value
        XCTAssertEqual(old.status, .superseded)
        XCTAssertNil(old.reply)
        XCTAssertEqual(current.status, .processed)
        XCTAssertNotNil(current.reply)
        XCTAssertEqual(try fixture.repository.analyses(sessionID: syncSession).count, 1)
    }

    @MainActor
    func testCancellingProcessTaskCancelsProviderPromptly() async throws {
        let fixture = try archive(["需要报价"])
        let gpt = FakeLLMProvider()
        gpt.delayNanoseconds = 5_000_000_000
        let credentials = FakeAICredentials()
        credentials.values[.gpt] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: false, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository,
                                            decisionProvider: FakeDecisionProvider(),
                                            llmProvider: gpt, credentials: credentials)
        let pending = Task { await engine.process(report: report(), settings: settings) }
        for _ in 0..<100 where gpt.calls.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gpt.calls.count, 1)
        let cancelledAt = Date()
        pending.cancel()
        let update = await pending.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 2)
        XCTAssertEqual(update.status, .superseded)
        XCTAssertNil(update.reply)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testMissingJevCredentialStillAllowsCodexWithoutAppKey() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        credentials.values = [:]
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertTrue(jev.calls.isEmpty)
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertNotNil(update.errors[.jev])
        XCTAssertNil(update.errors[.gpt])
    }

    @MainActor
    func testProductionAcceptsVisibleWindowReportAndUsesCodexWithoutAppKey() async throws {
        let fixture = try archive(["请问什么时候能交付？"])
        let jev = FakeDecisionProvider()
        let codex = FakeLLMProvider()
        let credentials = FakeAICredentials()
        let settings = enabledSettings(credentials: credentials, jev: false, gpt: true)
        let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                    llmProvider: codex, credentials: credentials)
        let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 1,
            scannedPages: 1, coverage: .partial, status: .partial, reason: "visible fixture", source: .visibleWindow)

        let update = await engine.process(report: visible, settings: settings)

        XCTAssertEqual(update.status, .processed)
        XCTAssertEqual(codex.calls.count, 1)
        XCTAssertNotNil(update.reply)
        XCTAssertNil(update.errors[.gpt])
    }

    @MainActor
    func testDisableThenReenableCannotPublishCancellationIgnoringOldProviderResult() async throws {
        for provider in [AIProviderKind.jev, .gpt] {
            let fixture = try archive(["需要报价"])
            let jev = FakeDecisionProvider()
            let gpt = FakeLLMProvider()
            jev.delayNanoseconds = 5_000_000_000
            jev.ignoresCancellation = true
            gpt.delayNanoseconds = 5_000_000_000
            gpt.ignoresCancellation = true
            let credentials = FakeAICredentials()
            credentials.values = [.jev: "fixture", .gpt: "fixture"]
            let settings = enabledSettings(credentials: credentials, jev: provider == .jev, gpt: provider == .gpt)
            let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                                llmProvider: gpt, credentials: credentials)
            settings.onDisable = { engine.cancel(provider: $0) }
            let pending = Task { await engine.process(report: report(), settings: settings) }
            for _ in 0..<100 where (provider == .jev ? jev.calls.isEmpty : gpt.calls.isEmpty) {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(provider == .jev ? jev.calls.count : gpt.calls.count, 1)
            XCTAssertTrue(settings.setEnabled(false, for: provider))
            XCTAssertTrue(settings.setEnabled(true, for: provider, disclosureAccepted: true))

            let update = await pending.value

            XCTAssertEqual(update.status, .superseded)
            XCTAssertNil(update.reply)
            XCTAssertTrue(update.decisions.isEmpty)
            XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
        }
    }

    @MainActor
    func testNewerIncomingRoundDuringGPTRequestInvalidatesOldTarget() async throws {
        let fixture = try archive(["第一位的问题"])
        let gpt = FakeLLMProvider()
        gpt.onSuggest = {
            _ = try! fixture.repository.insertPage(syncPage(["第二位的新问题"], sender: "李四").messages,
                                                  sessionID: syncSession, syncID: UUID())
        }
        let credentials = FakeAICredentials()
        credentials.values[.gpt] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: false, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository,
                                            decisionProvider: FakeDecisionProvider(),
                                            llmProvider: gpt, credentials: credentials)

        let update = await engine.process(report: report(), settings: settings)

        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertEqual(update.status, .superseded)
        XCTAssertNil(update.reply)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testTurningJevOffWhileGPTUsesItsDecisionCannotPublishJevBasedDraft() async throws {
        let fixture = try archive(["需要报价"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        gpt.delayNanoseconds = 200_000_000
        let credentials = FakeAICredentials()
        credentials.values = [.jev: "fixture", .gpt: "fixture"]
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)
        settings.onDisable = { engine.cancel(provider: $0) }
        let pending = Task { await engine.process(report: report(), settings: settings) }
        for _ in 0..<100 where gpt.calls.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gpt.calls.count, 1)
        XCTAssertNotNil(gpt.decisions[0])
        XCTAssertTrue(settings.setEnabled(false, for: .jev))

        let update = await pending.value

        XCTAssertEqual(update.status, .superseded)
        XCTAssertNil(update.reply)
        XCTAssertTrue(update.reason?.contains("AI 开关") == true)
        XCTAssertFalse(try fixture.repository.analyses(sessionID: syncSession).contains { $0.modelID == "gpt-fixture" })
    }

    @MainActor
    func testRankingPublishesOrderFallsBackOnFailureAndRejectsChangedPage() async throws {
        for mode in ["ranked", "failure", "pageChanged", "disabled", "gptDisabled", "superseded"] {
            let fixture = try archive([])
            let messages = syncPage(["这件事你还记得吗？"]).messages
            let jev = FakeDecisionProvider()
            let gpt = FakeLLMProvider()
            gpt.candidates = [ReplyCandidate(id: "reply_a", text: "我确认下记录。", strategy: "核实"),
                              ReplyCandidate(id: "reply_b", text: "具体指哪一件？", strategy: "澄清"),
                              ReplyCandidate(id: "reply_c", text: "收到。", strategy: "承接")]
            let credentials = FakeAICredentials()
            credentials.values[.jev] = "fixture"
            let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
            let engine = AIOrchestrator(archive: fixture.repository, decisionProvider: jev,
                                        llmProvider: gpt, credentials: credentials)
            settings.onDisable = { engine.cancel(provider: $0) }
            var current = true
            jev.rankError = mode == "failure" ? JevProviderError.http(529) : nil
            jev.onRank = {
                if mode == "pageChanged" { current = false }
                if mode == "disabled" { _ = settings.setEnabled(false, for: .jev) }
                if mode == "gptDisabled" { _ = settings.setEnabled(false, for: .gpt) }
                if mode == "superseded" { engine.cancelAll() }
            }
            let visible = SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: 0,
                scannedPages: 1, coverage: .partial, status: .partial, reason: "当前屏", source: .visiblePage)
            let update = await engine.process(report: visible, settings: settings,
                visibleMessageIDs: Set(messages.map(\.id)), visibleMessages: messages,
                isVisiblePageCurrent: { current })
            if ["pageChanged", "disabled", "gptDisabled", "superseded"].contains(mode) {
                XCTAssertEqual(update.status, .superseded, mode)
                XCTAssertNil(update.reply, mode)
            } else if mode == "failure" {
                XCTAssertEqual(update.reply?.candidates?.map(\.id), ["reply_a", "reply_b", "reply_c"])
                XCTAssertTrue(update.reply?.candidates?.allSatisfy { $0.rankingProbability == nil } == true)
                XCTAssertTrue(update.errors[.jev]?.contains("排序") == true)
            } else {
                XCTAssertEqual(update.reply?.candidates?.first?.id, "reply_b")
                XCTAssertEqual(update.reply?.candidates?.first?.rankingProbability, 0.8)
            }
            XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
        }
    }

    @MainActor
    func testChangedBackgroundReachesBothProvidersWithoutPersistentAnalysisCache() async throws {
        let fixture = try archive(["那件事情怎么样了？"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        let credentials = FakeAICredentials()
        credentials.values[.jev] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)
        for goal in ["澄清", "设定边界"] {
            let background = ConversationBackground(relationship: "同事", facts: "尚未确认交期", goal: goal)
            let update = await engine.process(report: report(), settings: settings, background: background)
            XCTAssertEqual(update.status, .processed)
            XCTAssertEqual(jev.calls.last?.background, background)
            XCTAssertEqual(gpt.calls.last?.background, background)
        }
        XCTAssertEqual(jev.calls.count, 2)
        XCTAssertEqual(gpt.calls.count, 2)
        XCTAssertTrue(try fixture.repository.analyses(sessionID: syncSession).isEmpty)
    }

    @MainActor
    func testCancellingProcessDuringRankingStopsProviderPromptly() async throws {
        let fixture = try archive(["请确认一下"])
        let jev = FakeDecisionProvider()
        let gpt = FakeLLMProvider()
        gpt.candidates = [ReplyCandidate(id: "reply_a", text: "我先确认。", strategy: "核实"),
                          ReplyCandidate(id: "reply_b", text: "请补充信息。", strategy: "澄清"),
                          ReplyCandidate(id: "reply_c", text: "收到。", strategy: "承接")]
        var started = false
        jev.onRank = { started = true }
        jev.rankDelayNanoseconds = 5_000_000_000
        let credentials = FakeAICredentials()
        credentials.values[.jev] = "fixture"
        let settings = enabledSettings(credentials: credentials, jev: true, gpt: true)
        let engine = AIOrchestrator.testing(archive: fixture.repository, decisionProvider: jev,
                                            llmProvider: gpt, credentials: credentials)
        let pending = Task { await engine.process(report: report(), settings: settings) }
        for _ in 0..<100 where !started { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(started)
        let before = Date()
        pending.cancel()
        let update = await pending.value
        XCTAssertLessThan(Date().timeIntervalSince(before), 2)
        XCTAssertEqual(update.status, .superseded)
        XCTAssertNil(update.reply)
        XCTAssertFalse(try fixture.repository.analyses(sessionID: syncSession).contains { $0.modelID == "gpt-fixture" })
    }

    @MainActor
    private func enabledSettings(credentials: FakeAICredentials, jev: Bool, gpt: Bool) -> AISettings {
        let defaults = UserDefaults(suiteName: "AIOrchestratorTests.\(UUID())")!
        let settings = AISettings(defaults: defaults, credentials: credentials, codexAvailable: { true })
        if jev { XCTAssertTrue(settings.setEnabled(true, for: .jev, disclosureAccepted: true)) }
        if gpt { XCTAssertTrue(settings.setEnabled(true, for: .gpt, disclosureAccepted: true)) }
        return settings
    }

    private func report(inserted: Int = 0, status: SyncRunStatus = .partial) -> SyncReport {
        SyncReport(sessionID: syncSession, syncID: fixedSyncID, insertedCount: inserted, scannedPages: 1,
                   coverage: .partial, status: status, reason: "fixture")
    }

    private var fixedSyncID: UUID { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! }

    private func archive(_ texts: [String]) throws -> (repository: ArchiveRepository, store: ArchiveStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 42, count: 32))
        let repository = try ArchiveRepository(store: store)
        if !texts.isEmpty { _ = try repository.insertPage(syncPage(texts).messages, sessionID: syncSession, syncID: UUID()) }
        return (repository, store)
    }
}

private final class FakeAICredentials: ProviderCredentialStoring {
    var values: [AIProviderKind: String] = [:]
    var readCount = 0
    func read(_ provider: AIProviderKind) throws -> String? { readCount += 1; return values[provider] }
    func save(_ key: String, for provider: AIProviderKind) throws { values[provider] = key }
    func delete(_ provider: AIProviderKind) throws { values[provider] = nil }
}

private final class FakeDecisionProvider: DecisionProvider {
    var calls: [AIContext] = []
    var error: Error?
    var onEvaluate: (() -> Void)?
    var modelID = JevProvider.modelID
    var delayNanoseconds: UInt64 = 0
    var ignoresCancellation = false
    var rankDelayNanoseconds: UInt64 = 0
    var rankError: Error?
    var onRank: (() -> Void)?
    func rank(context: AIContext, suggestion: ReplySuggestion, apiKey: String) async throws -> ReplySuggestion {
        onRank?()
        if rankDelayNanoseconds > 0 { try await Task.sleep(nanoseconds: rankDelayNanoseconds) }
        if let rankError { throw rankError }
        var result = suggestion
        result.candidates = suggestion.candidates?.sorted { $0.id == "reply_b" && $1.id != "reply_b" }.map {
            var candidate = $0
            candidate.rankingProbability = candidate.id == "reply_b" ? 0.8 : 0.1
            return candidate
        }
        return result
    }
    func evaluate(context: AIContext, apiKey: String) async throws -> JevDecision {
        calls.append(context)
        onEvaluate?()
        if delayNanoseconds > 0 {
            if ignoresCancellation { try? await Task.sleep(nanoseconds: delayNanoseconds) }
            else { try await Task.sleep(nanoseconds: delayNanoseconds) }
        }
        if let error { throw error }
        let choice = JevChoiceAnswer(type: "choice", choice: "request", probabilities: ["request": 1], confidence: 1)
        let score = JevScoreAnswer(type: "score", score: 1, legend: ["1": "fixture"], probabilities: ["1": 1], confidence: 1)
        return JevDecision(intent: .request, importance: score, risk: score, actionCategory: .verify,
                           estimate: true, modelID: modelID, sourceMessageIDs: context.sourceMessageIDs,
                           typedAnswers: JevTypedAnswers(intent: choice, importance: score, risk: score,
                                                        actionCategory: choice, urgent: JevNoulAnswer(type: "noul", noul: 0.5)))
    }
}

private final class MutatingAnalysisArchive: AIAnalysisArchiving {
    let repository: ArchiveRepository
    var mutateAfterFirstAnalysisRead = false
    init(repository: ArchiveRepository) { self.repository = repository }
    func messages(sessionID: UUID) throws -> [ArchivedMessage] { try repository.messages(sessionID: sessionID) }
    func analyses(sessionID: UUID) throws -> [AIResult] {
        let saved = try repository.analyses(sessionID: sessionID)
        if mutateAfterFirstAnalysisRead {
            mutateAfterFirstAnalysisRead = false
            _ = try repository.insertPage(syncPage(["已变更"]).messages, sessionID: sessionID, syncID: UUID())
        }
        return saved
    }
    func saveAnalysis(_ result: AIResult) throws {
        try repository.saveAnalysis(result)
        _ = try repository.insertPage(syncPage(["后续补充"]).messages, sessionID: result.sessionID, syncID: UUID())
    }
}

private final class FakeLLMProvider: LLMProvider {
    var calls: [AIContext] = []
    var decisions: [JevDecision?] = []
    var delayNanoseconds: UInt64 = 0
    var ignoresCancellation = false
    var onSuggest: (() -> Void)?
    var error: Error?
    var candidates: [ReplyCandidate]?
    func suggest(context: AIContext, decision: JevDecision?) async throws -> ReplySuggestion {
        calls.append(context)
        decisions.append(decision)
        onSuggest?()
        if let error { throw error }
        if delayNanoseconds > 0 {
            if ignoresCancellation { try? await Task.sleep(nanoseconds: delayNanoseconds) }
            else { try await Task.sleep(nanoseconds: delayNanoseconds) }
        }
        return ReplySuggestion(draft: "收到，我先核实。", strategy: "不做承诺。", usedJev: decision != nil,
                               modelID: "gpt-fixture", sourceMessageIDs: context.sourceMessageIDs, createdAt: Date(), candidates: candidates)
    }
}
