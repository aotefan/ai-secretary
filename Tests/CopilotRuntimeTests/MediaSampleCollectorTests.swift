import XCTest
import AppKit
import SwiftUI
@testable import CopilotRuntime

final class MediaSampleCollectorTests: XCTestCase {
    @MainActor
    func testSampleEditorShowsSyntheticMessageCropInsideSettingsSheet() async throws {
        _ = NSApplication.shared
        let repository = SampleRepositorySpy()
        let collector = enabledCollector(repository)
        await collector.captureCurrent(target())
        XCTAssertNotNil(collector.messageImage)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 510, height: 620),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SampleEditorHarness(collector: collector,
            settings: AISettings(defaults: defaults())))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<30 where window.attachedSheet == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertGreaterThan(sheet.frame.height, 450,
            "The sample crop must be visible so the user can select one message")
    }

    @MainActor
    func testTeacherReviewShowsSyntheticCropInsideSettingsSheet() async throws {
        _ = NSApplication.shared
        let repository = SampleRepositorySpy()
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: frame().image)
            .representation(using: .png, properties: [:]))
        let sample = ConfirmedMediaSample(id: UUID(), kind: .quotedMessage, pngData: png,
            cropBounds: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5), capturedAt: Date(),
            confirmedAt: Date(), source: .gptTeacher, suggestionModel: "synthetic-test-model",
            suggestionKind: .quotedMessage, suggestionConfidence: nil)
        repository.saved = [sample]
        let collector = enabledCollector(repository)
        collector.beginReview(id: sample.id)
        let review = try XCTUnwrap(collector.reviewSample)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 510, height: 620),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SampleReviewHarness(collector: collector, sample: review))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<30 where window.attachedSheet == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertGreaterThan(sheet.frame.height, 400,
            "The teacher crop must be visible during human review")
    }
    @MainActor
    func testGPTTeacherPageSamplesPersistOnlyWithLocalSampleConsent() {
        let repository = SampleRepositorySpy()
        let collector = MediaSampleCollector(defaults: defaults(), repository: { repository })
        let image = frame().image
        let region = VisibleMessageClassification(bounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
            kind: .quotedMessage, confidence: nil, source: .gptVision)
        XCTAssertEqual(collector.saveGPTClassifiedRegions([region], in: image, model: "gpt-6-luna", capturedAt: Date()), 0)
        XCTAssertTrue(repository.saved.isEmpty)
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        XCTAssertEqual(collector.saveGPTClassifiedRegions([region], in: image, model: "gpt-6-luna",
            capturedAt: Date(timeIntervalSince1970: 1000)), 1)
        let saved = try! XCTUnwrap(repository.saved.first)
        XCTAssertEqual(saved.kind, .quotedMessage)
        XCTAssertEqual(saved.source, .gptTeacher)
        XCTAssertEqual(saved.suggestionModel, "gpt-6-luna")
        XCTAssertEqual(saved.suggestionKind, .quotedMessage)
        XCTAssertEqual(saved.pngData.prefix(8), Data([137, 80, 78, 71, 13, 10, 26, 10]))
    }

    @MainActor
    func testDisabledCaptureAndUnacceptedDisclosureNeverCapture() async {
        var captures = 0
        let collector = MediaSampleCollector(defaults: defaults(), capture: { _ in
            captures += 1
            return self.frame()
        }, layout: { _ in .manualSuggestion }, repository: {
            return SampleRepositorySpy()
        })
        XCTAssertFalse(collector.isEnabled)
        XCTAssertFalse(collector.setEnabled(true))
        await collector.captureCurrent(target())
        XCTAssertEqual(captures, 0)
        XCTAssertNil(collector.messageImage)
    }

    @MainActor
    func testCaptureDetachesOnlyMessagePixelsAndDefaultsContainOnlyConsent() async throws {
        let preferences = defaults()
        let repository = SampleRepositorySpy()
        weak var fullImage: CGImage?
        let collector = MediaSampleCollector(defaults: preferences, capture: { _ in
            let frame = self.frame()
            fullImage = frame.image
            return frame
        }, layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        await collector.captureCurrent(target())
        XCTAssertEqual(collector.messageImage?.width, 65)
        XCTAssertEqual(collector.messageImage?.height, 60)
        XCTAssertNil(fullImage, "A subimage must not retain the full window pixel buffer")
        XCTAssertEqual(collector.selection, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        XCTAssertTrue(repository.saved.isEmpty)
        XCTAssertEqual(preferences.dictionaryRepresentation().keys.filter { $0.hasPrefix("media.samples.") }, ["media.samples.enabled"])
    }

    @MainActor
    func testEmptyCalibrationUsesReliableAutomaticLayoutAfterCapture() async {
        let collector = MediaSampleCollector(defaults: defaults(), capture: { _ in
            CapturedWindow(image: try XCTUnwrap(self.detectableFrame()), timestamp: Date(timeIntervalSince1970: 1000))
        }, layout: { _ in nil }, repository: { SampleRepositorySpy() })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        await collector.captureCurrent(target())
        XCTAssertNotNil(collector.messageImage)
        XCTAssertLessThan(collector.messageImage?.width ?? .max, 900)
        XCTAssertLessThan(collector.messageImage?.height ?? .max, 600)
        XCTAssertTrue(collector.status.contains("框选"))
    }

    @MainActor
    func testMissingCalibrationAndUnreliableDetectionRejectCaptureWithoutGuessing() async {
        var captures = 0
        let collector = MediaSampleCollector(defaults: defaults(), capture: { _ in
            captures += 1
            return self.frame()
        }, layout: { _ in nil }, detectLayout: { _ in nil }, repository: { SampleRepositorySpy() })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        await collector.captureCurrent(target())
        XCTAssertEqual(captures, 1)
        XCTAssertNil(collector.messageImage)
        XCTAssertTrue(collector.status.contains("校准"))
    }

    @MainActor
    func testDisabledRestartCanRefreshAndDeleteExistingSamplesUsingMetadataOnly() throws {
        let preferences = defaults()
        let repository = SampleRepositorySpy()
        repository.saved = [sample(kind: .image), sample(kind: .video)]
        preferences.set(true, forKey: "media.samples.enabled")
        let previousRun = MediaSampleCollector(defaults: preferences, repository: { repository })
        XCTAssertTrue(previousRun.isEnabled)
        XCTAssertTrue(previousRun.setEnabled(false))

        let restarted = MediaSampleCollector(defaults: preferences, repository: { repository })
        XCTAssertFalse(restarted.isEnabled)
        restarted.refresh()
        XCTAssertEqual(restarted.samples.map(\.kind), [.image, .video])
        XCTAssertEqual(repository.summaryLoads, 1)
        XCTAssertEqual(repository.fullLoads, 0)

        let firstID = try XCTUnwrap(restarted.samples.first?.id)
        restarted.delete(id: firstID)
        XCTAssertEqual(repository.deleted, [firstID])

        let reopened = MediaSampleCollector(defaults: preferences, repository: { repository })
        XCTAssertFalse(reopened.isEnabled)
        reopened.refresh()
        XCTAssertEqual(reopened.samples.map(\.kind), [.video])
        reopened.deleteAll()
        XCTAssertTrue(reopened.samples.isEmpty)
        XCTAssertEqual(repository.deleteAllCalls, 1)
        XCTAssertEqual(repository.fullLoads, 0)
    }

    @MainActor
    func testInvalidAndWholePageSelectionsCannotSave() async {
        let repository = SampleRepositorySpy()
        let collector = enabledCollector(repository)
        await collector.captureCurrent(target())
        for selection in [CGRect.zero, CGRect(x: 0, y: 0, width: 1, height: 1),
                          CGRect(x: -0.1, y: 0, width: 0.3, height: 0.4),
                          CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 0.5)] {
            collector.selection = selection
            XCTAssertFalse(collector.confirm(kind: .image))
        }
        XCTAssertTrue(repository.saved.isEmpty)
    }

    @MainActor
    func testConfirmationStoresSelectedPNGAndHumanLabelThenClearsPixels() async throws {
        let repository = SampleRepositorySpy()
        let collector = enabledCollector(repository)
        await collector.captureCurrent(target())
        collector.selection = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        XCTAssertTrue(collector.confirm(kind: .unknown))
        let sample = try XCTUnwrap(repository.saved.first)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: sample.pngData))
        XCTAssertEqual(decoded.pixelsWide, 33)
        XCTAssertEqual(decoded.pixelsHigh, 30)
        XCTAssertEqual(sample.kind, .unknown)
        XCTAssertEqual(sample.source, .humanConfirmed)
        XCTAssertNil(sample.suggestionKind)
        XCTAssertNil(sample.suggestionModel)
        XCTAssertNil(collector.messageImage)
        XCTAssertEqual(collector.samples.count, 1)
        XCTAssertFalse(collector.confirm(kind: .image))
        XCTAssertEqual(repository.saved.count, 1)
    }

    @MainActor
    func testLiveHumanConfirmationSavesOnlyWhenSampleCollectionWasEnabled() throws {
        let repository = SampleRepositorySpy()
        let image = frame().image
        let bounds = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        let date = Date(timeIntervalSince1970: 456)
        let disabled = MediaSampleCollector(defaults: defaults(), repository: { repository })

        XCTAssertFalse(disabled.saveConfirmedRegion(bounds, kind: .textMessage, image: image, capturedAt: date))
        XCTAssertTrue(repository.saved.isEmpty)

        let enabled = enabledCollector(repository)
        XCTAssertTrue(enabled.saveConfirmedRegion(bounds, kind: .quotedMessage, image: image, capturedAt: date))
        let saved = try XCTUnwrap(repository.saved.first)
        XCTAssertEqual(saved.kind, .quotedMessage)
        XCTAssertEqual(saved.source, .humanConfirmed)
        XCTAssertEqual(saved.capturedAt, date)
        XCTAssertNotNil(NSBitmapImageRep(data: saved.pngData))
    }

    @MainActor
    func testCancelDisableAndLateCaptureClearPixelsWithoutWriting() async {
        let repository = SampleRepositorySpy()
        let collector = enabledCollector(repository)
        await collector.captureCurrent(target())
        collector.cancel()
        XCTAssertNil(collector.messageImage)
        await collector.captureCurrent(target())
        XCTAssertTrue(collector.setEnabled(false))
        XCTAssertNil(collector.messageImage)
        XCTAssertTrue(repository.saved.isEmpty)

        var pending: CheckedContinuation<CapturedWindow, Error>?
        let delayed = MediaSampleCollector(defaults: defaults(), capture: { _ in
            try await withCheckedThrowingContinuation { pending = $0 }
        }, layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(delayed.setEnabled(true, disclosureAccepted: true))
        let task = Task { await delayed.captureCurrent(self.target()) }
        while pending == nil { await Task.yield() }
        delayed.cancel()
        pending?.resume(returning: frame())
        await task.value
        XCTAssertNil(delayed.messageImage)
        XCTAssertTrue(repository.saved.isEmpty)
    }

    @MainActor
    func testSingleAndAllDeleteUseRepository() async throws {
        let repository = SampleRepositorySpy()
        let collector = enabledCollector(repository)
        await collector.captureCurrent(target())
        XCTAssertTrue(collector.confirm(kind: .image))
        let id = try XCTUnwrap(collector.samples.first?.id)
        collector.delete(id: id)
        XCTAssertEqual(repository.deleted, [id])
        XCTAssertTrue(collector.samples.isEmpty)
        collector.deleteAll()
        XCTAssertEqual(repository.deleteAllCalls, 1)
    }

    @MainActor
    func testConsentPersistsButRepositoryIsOpenedLazilyAfterRestart() {
        let preferences = defaults()
        let repository = SampleRepositorySpy()
        let first = MediaSampleCollector(defaults: preferences, repository: { repository })
        XCTAssertTrue(first.setEnabled(true, disclosureAccepted: true))
        var opens = 0
        let reopened = MediaSampleCollector(defaults: preferences, repository: {
            opens += 1
            return repository
        })
        XCTAssertTrue(reopened.isEnabled)
        XCTAssertEqual(opens, 0)
        reopened.refresh()
        XCTAssertEqual(opens, 1)
        XCTAssertTrue(reopened.setEnabled(false))
        XCTAssertFalse(MediaSampleCollector(defaults: preferences).isEnabled)
    }

    @MainActor
    func testRepositoryErrorsFailClosedAndCanRetryConsent() async {
        let preferences = defaults()
        var unavailable = true
        let repository = SampleRepositorySpy()
        let collector = MediaSampleCollector(defaults: preferences, capture: { _ in self.frame() },
            layout: { _ in .manualSuggestion }, repository: {
                if unavailable { throw ArchiveKeyStoreError.invalidKey }
                return repository
            })
        XCTAssertFalse(collector.setEnabled(true, disclosureAccepted: true))
        XCTAssertFalse(collector.isEnabled)
        XCTAssertFalse(preferences.bool(forKey: "media.samples.enabled"))
        unavailable = false
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        await collector.captureCurrent(target())
        repository.failSave = true
        XCTAssertFalse(collector.confirm(kind: .image))
        XCTAssertTrue(repository.saved.isEmpty)
        XCTAssertNotNil(collector.messageImage)
        XCTAssertTrue(collector.status.contains("加密"))
    }

    @MainActor
    private func enabledCollector(_ repository: SampleRepositorySpy) -> MediaSampleCollector {
        let collector = MediaSampleCollector(defaults: defaults(), capture: { _ in self.frame() },
            layout: { _ in .manualSuggestion }, repository: { repository })
        XCTAssertTrue(collector.setEnabled(true, disclosureAccepted: true))
        return collector
    }

    private func defaults() -> UserDefaults {
        let suite = "MediaSampleCollectorTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        addTeardownBlock { preferences.removePersistentDomain(forName: suite) }
        return preferences
    }

    private func frame() -> CapturedWindow {
        let context = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8,
            bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        return CapturedWindow(image: context.makeImage()!, timestamp: Date(timeIntervalSince1970: 1000))
    }

    private func detectableFrame() -> CGImage? {
        let width = 900, height = 600, sidebarX = 220
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: sidebarX, height: height))
        context.setFillColor(CGColor(gray: 0.42, alpha: 1))
        context.fill(CGRect(x: sidebarX - 1, y: 0, width: 2, height: height))
        context.fill(CGRect(x: sidebarX, y: height - 111, width: width - sidebarX, height: 2))
        context.fill(CGRect(x: sidebarX, y: height - 471, width: width - sidebarX, height: 2))
        return context.makeImage()
    }

    private func sample(kind: MessageKind) -> ConfirmedMediaSample {
        ConfirmedMediaSample(id: UUID(), kind: kind, pngData: Data("crop".utf8),
            cropBounds: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
            capturedAt: Date(timeIntervalSince1970: 1000), confirmedAt: Date(timeIntervalSince1970: 2000),
            source: .humanConfirmed, suggestionModel: nil, suggestionKind: nil, suggestionConfidence: nil)
    }

    private func target() -> WindowCaptureTarget {
        WindowCaptureTarget(pid: 42, identity: UUID(), appName: "WeChat", bundleID: "com.tencent.xinWeChat",
            title: "WeChat", frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    }
}

private final class SampleRepositorySpy: MediaSampleStoring {
    var saved: [ConfirmedMediaSample] = []
    var deleted: [UUID] = []
    var deleteAllCalls = 0
    var failSave = false
    var summaryLoads = 0
    var fullLoads = 0
    func saveMediaSample(_ sample: ConfirmedMediaSample) throws {
        if failSave { throw ArchiveStoreError.closed }
        saved.append(sample)
    }
    func mediaSample(id: UUID) throws -> ConfirmedMediaSample? { saved.first { $0.id == id } }
    func confirmMediaSample(id: UUID, kind: MessageKind) throws {
        guard let index = saved.firstIndex(where: { $0.id == id }), saved[index].source == .gptTeacher else {
            throw ArchiveRepositoryError.invalidMediaSample
        }
        let original = saved[index]
        saved[index] = ConfirmedMediaSample(id: original.id, kind: kind, pngData: original.pngData,
            cropBounds: original.cropBounds, capturedAt: original.capturedAt, confirmedAt: Date(),
            source: .humanConfirmed, suggestionModel: original.suggestionModel,
            suggestionKind: original.suggestionKind, suggestionConfidence: original.suggestionConfidence)
    }
    func mediaSamples() throws -> [ConfirmedMediaSample] {
        fullLoads += 1
        return saved
    }
    func mediaSampleSummaries() throws -> [MediaSampleSummary] {
        summaryLoads += 1
        return saved.map { MediaSampleSummary(id: $0.id, kind: $0.kind, confirmedAt: $0.confirmedAt) }
    }
    func deleteMediaSample(_ id: UUID) throws {
        deleted.append(id)
        saved.removeAll { $0.id == id }
    }
    func deleteAllMediaSamples() throws { deleteAllCalls += 1; saved = [] }
}

private struct SampleEditorHarness: View {
    @ObservedObject var collector: MediaSampleCollector
    @ObservedObject var settings: AISettings
    @State private var presented = true

    var body: some View {
        Text("synthetic sample host").sheet(isPresented: $presented) {
            MediaSampleEditor(collector: collector, settings: settings)
        }
    }
}

private struct SampleReviewHarness: View {
    @ObservedObject var collector: MediaSampleCollector
    let sample: ConfirmedMediaSample
    @State private var presented = true

    var body: some View {
        Text("synthetic review host").sheet(isPresented: $presented) {
            MediaSampleReview(collector: collector, sample: sample)
        }
    }
}
