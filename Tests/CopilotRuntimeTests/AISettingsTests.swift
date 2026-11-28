import XCTest
import AppKit
@testable import CopilotRuntime

final class AISettingsTests: XCTestCase {
    @MainActor
    func testRestartDoesNotReadJevKeychainBeforeUserStartsAnalysis() {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: "ai.jev.enabled")
        let credentials = MemoryCredentials()
        credentials.unavailable = true

        let settings = AISettings(defaults: defaults, credentials: credentials)

        XCTAssertTrue(settings.jevEnabled)
        XCTAssertEqual(credentials.readCount, 0)
    }

    @MainActor
    func testCodexProfileDirectoryPersistsWithoutReadingCredentials() throws {
        let defaults = isolatedDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = AISettings(defaults: defaults, credentials: MemoryCredentials(), codexAvailable: { true })
        XCTAssertTrue(settings.setCodexHomePath(directory.path))
        XCTAssertEqual(settings.codexHomeURL?.path, directory.path)
        XCTAssertEqual(AISettings(defaults: defaults, credentials: MemoryCredentials(),
                                  codexAvailable: { true }).codexHomeURL?.path, directory.path)
        XCTAssertFalse(settings.setCodexHomePath(directory.appendingPathComponent("missing").path))
        XCTAssertEqual(settings.codexHomeURL?.path, directory.path)
    }

    @MainActor
    func testCodexDoesNotUseAppAPIKeyOrModelPreference() {
        let defaults = isolatedDefaults()
        let credentials = MemoryCredentials()
        let settings = AISettings(defaults: defaults, credentials: credentials, codexAvailable: { true })
        XCTAssertFalse(settings.saveCredential("secret", for: .gpt))
        XCTAssertNil(credentials.values[.gpt])
        XCTAssertTrue(settings.setEnabled(true, for: .gpt, disclosureAccepted: true))
        XCTAssertTrue(settings.gptEnabled)
    }

    @MainActor
    func testCodexUnavailableFailsClosedWithoutLookingForGPTKey() {
        let credentials = MemoryCredentials()
        let settings = AISettings(defaults: isolatedDefaults(), credentials: credentials,
                                  codexAvailable: { false })
        XCTAssertFalse(settings.setEnabled(true, for: .gpt, disclosureAccepted: true))
        XCTAssertFalse(settings.gptEnabled)
        XCTAssertTrue(settings.status(for: .gpt).contains("Codex CLI"))
        XCTAssertNil(credentials.values[.gpt])
    }

    @MainActor
    func testGPTVisionLabelsRequireSeparateConsentAndPersistIndependently() {
        let defaults = isolatedDefaults()
        let settings = AISettings(defaults: defaults, credentials: MemoryCredentials())
        XCTAssertFalse(settings.gptVisionLabelsEnabled)
        XCTAssertFalse(settings.setGPTVisionLabelsEnabled(true))
        XCTAssertTrue(settings.setGPTVisionLabelsEnabled(true, disclosureAccepted: true))
        XCTAssertTrue(AISettings(defaults: defaults, credentials: MemoryCredentials()).gptVisionLabelsEnabled)
        XCTAssertTrue(settings.setGPTVisionLabelsEnabled(false))
    }

    @MainActor
    func testFirstRunIsOffAndProvidersPersistIndependently() throws {
        let defaults = isolatedDefaults()
        let credentials = MemoryCredentials()
        try credentials.save("fixture", for: .jev)
        let settings = AISettings(defaults: defaults, credentials: credentials, codexAvailable: { true })
        XCTAssertFalse(settings.jevEnabled)
        XCTAssertFalse(settings.gptEnabled)
        XCTAssertTrue(settings.setEnabled(true, for: .jev, disclosureAccepted: true))
        XCTAssertFalse(settings.gptEnabled)
        let reopened = AISettings(defaults: defaults, credentials: credentials, codexAvailable: { true })
        XCTAssertTrue(reopened.jevEnabled)
        XCTAssertFalse(reopened.gptEnabled)
        XCTAssertTrue(reopened.setEnabled(true, for: .gpt, disclosureAccepted: true))
        XCTAssertTrue(reopened.setEnabled(false, for: .jev))
        let final = AISettings(defaults: defaults, credentials: credentials, codexAvailable: { true })
        XCTAssertFalse(final.jevEnabled)
        XCTAssertTrue(final.gptEnabled)
    }

    @MainActor
    func testEnableRequiresDisclosureAndCredentialWithoutFallback() throws {
        let credentials = MemoryCredentials()
        let settings = AISettings(defaults: isolatedDefaults(), credentials: credentials)
        XCTAssertFalse(settings.setEnabled(true, for: .jev, disclosureAccepted: true))
        XCTAssertTrue(settings.status(for: .jev).contains("API Key"))
        XCTAssertFalse(settings.jevEnabled)
        XCTAssertFalse(settings.gptEnabled)
        try credentials.save("fixture", for: .jev)
        XCTAssertFalse(settings.setEnabled(true, for: .jev))
        XCTAssertTrue(settings.status(for: .jev).contains("说明"))
    }

    @MainActor
    func testJevMissingOrUnreadableCredentialFailsClosedOnEnable() throws {
        let defaults = isolatedDefaults()
        let credentials = MemoryCredentials()
        try credentials.save("fixture", for: .jev)
        let settings = AISettings(defaults: defaults, credentials: credentials)
        XCTAssertTrue(settings.setEnabled(true, for: .jev, disclosureAccepted: true))
        credentials.unavailable = true
        let restarted = AISettings(defaults: defaults, credentials: credentials)
        XCTAssertTrue(restarted.jevEnabled)
        XCTAssertEqual(credentials.readCount, 1, "重启不应再次读取密钥")
        credentials.unavailable = false
        try credentials.delete(.jev)
        XCTAssertFalse(settings.setEnabled(true, for: .jev, disclosureAccepted: true))
        XCTAssertFalse(settings.jevEnabled)
    }

    @MainActor
    func testDisableCancelsOnlyCorrespondingProviderAndPreservesCredentialAndArchive() throws {
        let credentials = MemoryCredentials()
        try credentials.save("jev-fixture", for: .jev)
        try credentials.save("gpt-fixture", for: .gpt)
        var cancelled: [AIProviderKind] = []
        let jevTask = Task { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        let gptTask = Task { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        defer { jevTask.cancel(); gptTask.cancel() }
        let settings = AISettings(defaults: isolatedDefaults(), credentials: credentials, codexAvailable: { true },
                                  onDisable: { provider in
                                      cancelled.append(provider)
                                      if provider == .jev { jevTask.cancel() } else { gptTask.cancel() }
                                  })
        XCTAssertTrue(settings.setEnabled(true, for: .jev, disclosureAccepted: true))
        XCTAssertTrue(settings.setEnabled(true, for: .gpt, disclosureAccepted: true))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = try ArchiveStore(url: url, key: Data(repeating: 42, count: 32))
        defer { archive.close(); try? FileManager.default.removeItem(at: url) }
        try archive.execute("CREATE TABLE task3_probe (value TEXT)")
        try archive.execute("INSERT INTO task3_probe VALUES ('keep')")
        let before = try Data(contentsOf: url)
        XCTAssertTrue(settings.setEnabled(false, for: .jev))
        XCTAssertEqual(cancelled, [.jev])
        XCTAssertTrue(jevTask.isCancelled)
        XCTAssertFalse(gptTask.isCancelled)
        XCTAssertTrue(settings.gptEnabled)
        XCTAssertEqual(try credentials.read(.jev), "jev-fixture")
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertFalse(settings.status(for: .jev).contains("已取消"))
    }

    func testKeychainSeparatesProvidersUpdatesAndDeletes() throws {
        let store = ProviderCredentialStore(service: "AISecretary.AISettingsTests.\(UUID().uuidString)")
        defer { try? store.delete(.jev); try? store.delete(.gpt) }
        XCTAssertNil(try store.read(.jev))
        try store.save("jev-fixture", for: .jev)
        try store.save("gpt-fixture", for: .gpt)
        try store.save("replacement-fixture", for: .jev)
        XCTAssertEqual(try store.read(.jev), "replacement-fixture")
        XCTAssertEqual(try store.read(.gpt), "gpt-fixture")
        XCTAssertThrowsError(try store.save("  \n", for: .jev))
        XCTAssertEqual(try store.read(.jev), "replacement-fixture")
        try store.delete(.jev)
        try store.delete(.jev)
        XCTAssertNil(try store.read(.jev))
        XCTAssertEqual(try store.read(.gpt), "gpt-fixture")
    }

    @MainActor
    func testSavingCredentialDoesNotEnableOrPersistSecretInPreferences() {
        let defaults = isolatedDefaults()
        let credentials = MemoryCredentials()
        let settings = AISettings(defaults: defaults, credentials: credentials)
        XCTAssertTrue(settings.saveCredential("fixture-only", for: .jev))
        XCTAssertFalse(settings.jevEnabled)
        XCTAssertEqual(credentials.values[.jev], "fixture-only")
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { ($0 as? String) == "fixture-only" })
        XCTAssertTrue(settings.status(for: .jev).contains("尚未验证"))
    }

    @MainActor
    func testSettingsWindowHasIndependentKeyboardFocusAndClearsContentOnClose() {
        let settings = AISettings(defaults: isolatedDefaults(), credentials: MemoryCredentials())
        let samples = MediaSampleCollector(defaults: isolatedDefaults())
        let controller = AISettingsWindowController(settings: settings, samples: samples)
        controller.loadSettingsContent()
        XCTAssertEqual(controller.window?.title, "启用 AI")
        XCTAssertEqual(controller.window?.canBecomeKey, true)
        XCTAssertNotNil(controller.window?.contentView)
        settings.requestEnable(.gpt)
        controller.window?.close()
        XCTAssertNil(settings.pendingEnable)
        XCTAssertNil(controller.window?.contentView)
        XCTAssertNil(samples.messageImage)
        XCTAssertFalse(samples.isEnabled)
        XCTAssertFalse(settings.gptEnabled)
        XCTAssertFalse(settings.jevEnabled)
    }

    @MainActor
    func testProviderEnableRequiresExplicitConfirmationAndCanCancel() {
        let settings = AISettings(defaults: isolatedDefaults(), credentials: MemoryCredentials(),
                                  codexAvailable: { true })
        settings.requestEnable(.gpt)
        XCTAssertEqual(settings.pendingEnable, .gpt)
        XCTAssertFalse(settings.gptEnabled, "请求启用时仍须等待明确确认")
        settings.cancelEnable()
        XCTAssertNil(settings.pendingEnable)
        XCTAssertFalse(settings.gptEnabled)
        settings.requestEnable(.gpt)
        XCTAssertTrue(settings.confirmEnable())
        XCTAssertNil(settings.pendingEnable)
        XCTAssertTrue(settings.gptEnabled)
    }

    @MainActor
    func testMissingJevKeyKeepsConfirmationVisibleUntilKeyIsSaved() {
        let credentials = MemoryCredentials()
        let settings = AISettings(defaults: isolatedDefaults(), credentials: credentials)
        settings.requestEnable(.jev)

        XCTAssertFalse(settings.confirmEnable())
        XCTAssertEqual(settings.pendingEnable, .jev)
        XCTAssertTrue(settings.status(for: .jev).contains("API Key"))
        XCTAssertFalse(settings.jevEnabled)

        XCTAssertTrue(settings.confirmEnable(credential: "fixture"))
        XCTAssertNil(settings.pendingEnable)
        XCTAssertTrue(settings.jevEnabled)
        XCTAssertEqual(credentials.values[.jev], "fixture")
    }

    func testMediaEditorHasIndependentLabelsAndNoProviderOrNetworkReferences() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for path in ["AISecretary/Media/MediaSampleCollector.swift", "AISecretary/App/MediaSampleView.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path))
            for forbidden in ["URLSession", "OpenAIProvider", "JevProvider", "AIOrchestrator", "suggestionKind"] {
                // The collector supplies nil prediction metadata only when constructing a human label.
                if forbidden == "suggestionKind" && path.contains("Collector") { continue }
                XCTAssertFalse(source.contains(forbidden), "Unexpected dependency: \(forbidden)")
            }
        }
        let view = try String(contentsOf: root.appendingPathComponent("AISecretary/App/MediaSampleView.swift"))
        XCTAssertTrue(view.contains("MessageKind.allCases"))
        XCTAssertTrue(view.contains("人工确认并保存"))
    }

    @MainActor
    func testClosingSettingsClearsCapturedPixelsWithoutSaving() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ArchiveStore(url: url, key: Data(repeating: 42, count: 32))
        defer { store.close(); try? FileManager.default.removeItem(at: url) }
        let repository = try ArchiveRepository(store: store)
        let collector = MediaSampleCollector(defaults: isolatedDefaults(), capture: { _ in
            let bitmap = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8,
                bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
        }, layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        await collector.captureCurrent(WindowCaptureTarget(pid: 42, identity: UUID(), appName: "WeChat",
            bundleID: "com.tencent.xinWeChat", title: "WeChat", frame: CGRect(x: 0, y: 0, width: 100, height: 100)))
        XCTAssertNotNil(collector.messageImage)
        let controller = AISettingsWindowController(
            settings: AISettings(defaults: isolatedDefaults(), credentials: MemoryCredentials()), samples: collector)
        controller.loadSettingsContent()
        controller.window?.close()
        XCTAssertNil(collector.messageImage)
        XCTAssertTrue(try repository.mediaSamples().isEmpty)
    }

    @MainActor
    func testClosingBeforeQueuedCaptureRunsNeverActivatesWeChat() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ArchiveStore(url: url, key: Data(repeating: 42, count: 32))
        defer { store.close(); try? FileManager.default.removeItem(at: url) }
        let repository = try ArchiveRepository(store: store)
        let target = sampleTarget()
        var activations = 0
        var captures = 0
        let collector = MediaSampleCollector(defaults: isolatedDefaults(), capture: { _ in
            captures += 1
            throw ContextFailure.capture
        }, layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        let controller = AISettingsWindowController(
            settings: AISettings(defaults: isolatedDefaults(), credentials: MemoryCredentials()),
            samples: collector, activateTarget: { _ in activations += 1; return true }, frontmostPID: { target.pid })
        controller.present(target: target)
        let task = try XCTUnwrap(controller.captureCurrentSamples())
        controller.window?.close()
        await task.value
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(captures, 0)
    }

    @MainActor
    func testOldCaptureCannotClearNewCaptureAfterCloseAndReopen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ArchiveStore(url: url, key: Data(repeating: 42, count: 32))
        defer { store.close(); try? FileManager.default.removeItem(at: url) }
        let repository = try ArchiveRepository(store: store)
        let target = sampleTarget()
        var pending: [CheckedContinuation<CapturedWindow, Error>] = []
        var activations = 0
        let firstCaptureStarted = expectation(description: "First capture started")
        let secondCaptureStarted = expectation(description: "Second capture started")
        let collector = MediaSampleCollector(defaults: isolatedDefaults(), capture: { _ in
            try await withCheckedThrowingContinuation {
                pending.append($0)
                if pending.count == 1 { firstCaptureStarted.fulfill() }
                if pending.count == 2 { secondCaptureStarted.fulfill() }
            }
        }, layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        let controller = AISettingsWindowController(
            settings: AISettings(defaults: isolatedDefaults(), credentials: MemoryCredentials()),
            samples: collector, activateTarget: { _ in activations += 1; return true }, frontmostPID: { target.pid })
        controller.present(target: target)
        let oldTask = try XCTUnwrap(controller.captureCurrentSamples())
        await fulfillment(of: [firstCaptureStarted], timeout: 3)
        controller.window?.close()
        controller.present(target: target)
        let newTask = try XCTUnwrap(controller.captureCurrentSamples())
        await fulfillment(of: [secondCaptureStarted], timeout: 3)
        pending[0].resume(returning: sampleFrame())
        await oldTask.value
        XCTAssertEqual(activations, 2, "Old work must not reactivate WeChat after close")
        XCTAssertFalse(newTask.isCancelled)
        let unexpectedTask = controller.captureCurrentSamples()
        XCTAssertNil(unexpectedTask, "The new capture must still own the task handle")
        unexpectedTask?.cancel()
        if let unexpectedTask { await unexpectedTask.value }
        pending[1].resume(returning: sampleFrame())
        await newTask.value
        XCTAssertNotNil(collector.messageImage)
    }

    private func sampleTarget() -> WindowCaptureTarget {
        WindowCaptureTarget(pid: 42, identity: UUID(), appName: "WeChat",
            bundleID: "com.tencent.xinWeChat", title: "WeChat",
            frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    }

    private func sampleFrame() -> CapturedWindow {
        let bitmap = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8,
            bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "AISecretary.AISettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}

private final class MemoryCredentials: ProviderCredentialStoring {
    var values: [AIProviderKind: String] = [:]
    var unavailable = false
    var readCount = 0
    func read(_ provider: AIProviderKind) throws -> String? {
        readCount += 1
        if unavailable { throw NSError(domain: "fixture", code: 1) }
        return values[provider]
    }
    func save(_ key: String, for provider: AIProviderKind) throws { values[provider] = key }
    func delete(_ provider: AIProviderKind) throws { values[provider] = nil }
}
