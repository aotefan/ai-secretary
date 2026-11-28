import Foundation
import CoreGraphics
import Combine

struct PendingCalibration {
    let image: CGImage
    let target: WindowCaptureTarget
    let capturedAt: Date
    let suggestedLayout: ChatLayout
}

struct PendingSession: Equatable {
    let target: WindowCaptureTarget
    let capturedAt: Date
    let title: SessionTitle
    let messagePage: MessagePageResult
    let matches: [SessionRecord]
}

@MainActor
final class ContextManager: ObservableObject {
    enum State: Equatable {
        case idle, capturing, detectingLayout, calibrating, recognizingHeader, recognizingMessages, syncingHistory
        case resolvingSession, ready, failed(ContextFailure)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var result: WorkContext?
    @Published private(set) var pendingCalibration: PendingCalibration?
    @Published private(set) var pendingSession: PendingSession?
    @Published private(set) var historyReport: SyncReport?
    @Published private(set) var currentPageReport: SyncReport?
    @Published private(set) var archiveNotice: String?
    @Published private(set) var archivedMessages: [ArchivedMessage] = []
    @Published private(set) var viewportRevision = 0
    var currentMessageArchiveIDs: [UUID: UUID] { currentArchiveIDs }
    var currentPageArchiveIDs: Set<UUID> { Set(currentArchiveIDs.values) }
    var currentPageMessages: [ArchivedMessage] {
        guard currentPageReport != nil, let result, let reviewImage else { return [] }
        return VisibleHistoryPageBuilder.make(result, messageImage: reviewImage, index: 0)?.messages ?? []
    }
    var visibleArchiveMessages: [ArchivedMessage] {
        guard let sessionID = result?.session?.localSessionID else { return [] }
        return archivedMessages.filter { $0.sessionID == sessionID }
    }
    private let archiveProjectionCache = ArchiveConversationProjectionCache()
    var archiveProjection: ArchiveConversationProjection.Snapshot {
        archiveProjectionCache.snapshot(for: visibleArchiveMessages, session: result?.session)
    }
    private(set) var isAutoScrolling = false
    var requiresUserAction: Bool { state == .calibrating || state == .resolvingSession }
    var isProcessing: Bool {
        switch state {
        case .capturing, .detectingLayout, .recognizingHeader, .recognizingMessages, .syncingHistory: return true
        case .idle, .calibrating, .resolvingSession, .ready, .failed: return false
        }
    }
    var isBusy: Bool {
        switch state {
        case .capturing, .detectingLayout, .calibrating, .recognizingHeader, .recognizingMessages, .resolvingSession, .syncingHistory:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    private let capture: (WindowCaptureTarget) async throws -> CapturedWindow
    private let detectLayout: (CGImage) -> ChatLayout?
    private let recognizeHeader: (CGImage) async throws -> [RecognizedBlock]
    private let recognizeText: (CGImage) async throws -> [RecognizedBlock]
    private let processMessagePage: MessagePageProcessing
    private let scrollVisibleWindow: (WindowCaptureTarget, CGFloat) -> Bool
    private let openArchive: (() throws -> ArchiveRepository)?
    private let registry: SessionRegistry
    private let calibrations: LayoutCalibrationStore
    private var generation = 0
    private var task: Task<Void, Never>?
    private var reviewTarget: WindowCaptureTarget?
    private var currentArchiveIDs: [UUID: UUID] = [:]
    private var lastVisibleArchiveIDs: [UUID] = []
    private var viewportDirection: VisiblePageDirection = .unknown
    private var reviewCapturedAt: Date?
    @Published private(set) var reviewImage: CGImage?

    init(capture: @escaping (WindowCaptureTarget) async throws -> CapturedWindow = ScreenProvider.capture,
         detectLayout: @escaping (CGImage) -> ChatLayout? = ChatLayoutDetector.detect,
         recognizeHeader: @escaping (CGImage) async throws -> [RecognizedBlock] = OCRProvider.recognize,
         recognizeText: @escaping (CGImage) async throws -> [RecognizedBlock] = OCRProvider.recognizeMessageBody,
         processMessagePage: @escaping MessagePageProcessing = MessagePageProcessor.failClosed,
         scrollVisibleWindow: @escaping (WindowCaptureTarget, CGFloat) -> Bool = { _, _ in false },
         openArchive: (() throws -> ArchiveRepository)? = nil,
         registry: SessionRegistry = SessionRegistry(),
         calibrations: LayoutCalibrationStore = LayoutCalibrationStore()) {
        self.capture = capture
        self.detectLayout = detectLayout
        self.recognizeHeader = recognizeHeader
        self.recognizeText = recognizeText
        self.processMessagePage = processMessagePage
        self.scrollVisibleWindow = scrollVisibleWindow
        self.openArchive = openArchive
        self.registry = registry
        self.calibrations = calibrations
    }

    @discardableResult func start(_ target: WindowCaptureTarget) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        let continuingSession = result?.window == target.title && result?.bundleID == target.bundleID
        generation += 1
        let current = generation
        pendingCalibration = nil
        pendingSession = nil
        archiveNotice = nil
        currentArchiveIDs = [:]
        currentPageReport = nil
        if !continuingSession {
            historyReport = nil
            archivedMessages = []
            result = nil
            lastVisibleArchiveIDs = []
            viewportDirection = .unknown
        }
        state = .capturing
        let work = Task { [weak self] in
            guard let self else { return }
            do {
                let captured = try await capture(target)
                guard generation == current, !Task.isCancelled else { return }
                state = .detectingLayout
                let detected = detectLayout(captured.image)
                let saved = try calibrations.layout(for: target.bundleID)
                let layout = detected ?? saved ?? .manualSuggestion
                try await process(captured: captured, target: target, layout: layout, generation: current)
            } catch {
                handle(error, generation: current)
            }
            if generation == current { task = nil }
        }
        task = work
        return work
    }

    @discardableResult
    func startHistorySync(_ target: WindowCaptureTarget,
                          safetyStop: @escaping @MainActor () -> SyncSafetyStop?) -> Task<Void, Never>? {
        guard !isBusy, let openArchive, let current = result, let session = current.session,
              current.bundleID == target.bundleID, current.window == target.title else { return nil }
        generation += 1
        let currentGeneration = generation
        historyReport = nil
        state = .syncingHistory
        isAutoScrolling = true
        let source = VisibleWindowHistorySource(
            safety: { [weak self] in
                guard let self, self.generation == currentGeneration else { return .sessionChanged }
                return safetyStop()
            },
            capture: { [weak self] index in
                guard let self, self.generation == currentGeneration else { return nil }
                return await self.captureHistoryPage(target: target, session: session, index: index)
            },
            signature: { [weak self] in
                guard let self, self.generation == currentGeneration else { return nil }
                return await self.captureHistorySignature(target: target)
            },
            scroll: { [weak self] fraction in
                guard let self, self.generation == currentGeneration else { return false }
                return self.scrollVisibleWindow(target, fraction)
            })
        let work = Task { [weak self] in
            guard let self else { return }
            do {
                let archive = try openArchive()
                let report = await VisibleHistoryCollector().run(sessionID: session.localSessionID,
                                                                 source: source, archive: archive)
                guard generation == currentGeneration else { return }
                historyReport = report
                do { archivedMessages = try archive.messages(sessionID: session.localSessionID) }
                catch { archiveNotice = "归档已保存，但列表读取失败" }
                state = .ready
            } catch {
                guard generation == currentGeneration else { return }
                historyReport = SyncReport(sessionID: session.localSessionID, syncID: UUID(),
                    insertedCount: 0, scannedPages: 0, coverage: .partial, status: .failed,
                    reason: "加密归档无法打开", source: .visibleWindow)
                state = .ready
            }
            if generation == currentGeneration {
                isAutoScrolling = false
                task = nil
            }
        }
        task = work
        return work
    }

    @discardableResult func applyCalibration(_ layout: ChatLayout) -> Task<Void, Never>? {
        guard case .calibrating = state, task == nil, let pending = pendingCalibration,
              layout.isValid else { return nil }
        do {
            try calibrations.save(layout, for: pending.target.bundleID)
        } catch {
            fail(.layout)
            return nil
        }
        let current = generation
        pendingCalibration = nil
        let work = Task { [weak self] in
            guard let self else { return }
            do {
                let captured = CapturedWindow(image: pending.image, timestamp: pending.capturedAt)
                try await process(captured: captured, target: pending.target, layout: layout, generation: current)
            } catch {
                handle(error, generation: current)
            }
            if generation == current { task = nil }
        }
        task = work
        return work
    }

    func updateMessage(id: UUID, field: EditableMessageField, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var updated = result,
              let index = updated.messages.firstIndex(where: { $0.id == id }) else { return }
        let corrected = MessageField(value: trimmed, confidence: .confirmed, source: .manual)
        switch field {
        case .sender: updated.messages[index].sender = corrected
        case .time: updated.messages[index].time = corrected
        case .content:
            updated.messages[index].content = trimmed
            updated.content = WorkContext.composedContent(messages: updated.messages,
                blocks: updated.blocks, cardPreviews: updated.cardPreviews)
        }
        result = updated
        if let sessionID = updated.session?.localSessionID, let openArchive {
            do {
                let archive = try openArchive()
                try archive.updateRecognizedMessage(id: currentArchiveIDs[id] ?? id,
                                                    sessionID: sessionID,
                                                    field: field, value: trimmed)
                do {
                    archivedMessages = try archive.messages(sessionID: sessionID)
                    archiveNotice = "已加密保存人工修改"
                    refreshCurrentPageReport(editedArchiveID: currentArchiveIDs[id] ?? id)
                } catch { archiveNotice = "人工修改已保存，但列表读取失败" }
            } catch {
                archiveNotice = "人工修改未能写入加密归档"
            }
        }
    }

    func updateArchivedMessage(id: UUID, field: EditableMessageField, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sessionID = result?.session?.localSessionID,
              archivedMessages.contains(where: { $0.id == id && $0.sessionID == sessionID }),
              let openArchive else { return }
        do {
            let archive = try openArchive()
            try archive.updateRecognizedMessage(id: id, sessionID: sessionID, field: field, value: trimmed)
            archivedMessages = try archive.messages(sessionID: sessionID)
            if let visibleID = currentArchiveIDs.first(where: { $0.value == id })?.key,
               var updated = result,
               let index = updated.messages.firstIndex(where: { $0.id == visibleID }) {
                let corrected = MessageField(value: trimmed, confidence: .confirmed, source: .manual)
                switch field {
                case .sender: updated.messages[index].sender = corrected
                case .time: updated.messages[index].time = corrected
                case .content:
                    updated.messages[index].content = trimmed
                    updated.content = WorkContext.composedContent(messages: updated.messages,
                        blocks: updated.blocks, cardPreviews: updated.cardPreviews)
                }
                result = updated
            }
            archiveNotice = "已加密保存人工修改"
            refreshCurrentPageReport(editedArchiveID: id)
        } catch {
            archiveNotice = "人工修改未能写入加密归档"
        }
    }

    @discardableResult
    func confirmMessageRegion(_ bounds: CGRect, as kind: MessageKind) async -> Bool {
        guard let image = reviewImage, let target = reviewTarget, let capturedAt = reviewCapturedAt,
              let previous = result, Self.isValidReviewBounds(bounds) else { return false }
        let classification = VisibleMessageClassification(bounds: bounds, kind: kind, confidence: 1,
                                                          source: .humanConfirmed)
        do {
            let recognized = kind == .textMessage
                ? try await MessagePageProcessor(recognize: recognizeText).process(image, regions: [classification])
                : MessagePageResult(textBlocks: [], items: [classification], coverage: .partial)
            guard !Task.isCancelled else { return false }
            let combinedBlocks = previous.blocks + recognized.textBlocks
            let orderedBlocks = WorkContext.normalizedBlockOrder(combinedBlocks)
            let indexMap = Dictionary(uniqueKeysWithValues: orderedBlocks.enumerated().map {
                ($0.element.index, $0.offset)
            })
            let newBlockIndexes = orderedBlocks.enumerated().compactMap { offset, entry in
                entry.index >= previous.blocks.count ? offset : nil
            }
            let confirmedMessage = kind == .textMessage
                ? ChatMessageParser.confirmedMessage(blocks: recognized.textBlocks, bounds: bounds,
                    session: previous.session, capturedAt: capturedAt, sourceBlockIndexes: newBlockIndexes)
                : nil
            guard kind != .textMessage || confirmedMessage != nil else { return false }
            let page = MessagePageResult(
                textBlocks: combinedBlocks,
                items: previous.classifications.filter { item in
                    guard item.source == .unavailable else { return true }
                    let overlap = item.bounds.intersection(bounds)
                    return overlap.isNull || overlap.width <= 0 || overlap.height <= 0
                } + [classification],
                coverage: .partial)
            let retainedMessages = previous.messages.map { message in
                ChatMessage(id: message.id, sender: message.sender, time: message.time,
                            content: message.content, direction: message.direction,
                            sourceBlockIndexes: message.sourceBlockIndexes.compactMap { indexMap[$0] })
            }
            result = WorkContext(target: target, capturedAt: capturedAt, session: previous.session,
                messages: retainedMessages + (confirmedMessage.map { [$0] } ?? []),
                blocks: page.textBlocks, metadataBlocks: previous.metadataBlocks,
                classifications: page.items, cardPreviews: previous.cardPreviews,
                recognitionCoverage: .partial)
            state = .ready
            if let openArchive, let confirmedMessage, let updated = result,
               let historyPage = VisibleHistoryPageBuilder.make(updated, messageImage: image, index: 0),
               let savedMessage = historyPage.messages.first(where: { $0.id == confirmedMessage.id }),
               let sessionID = updated.session?.localSessionID {
                do {
                    _ = try openArchive().insertSyncCandidates([savedMessage], archivedSeenAt: [:],
                        sessionID: sessionID, syncID: confirmedMessage.id, idempotentIfRunExists: true)
                    currentArchiveIDs[confirmedMessage.id] = confirmedMessage.id
                    archivedMessages = try openArchive().messages(sessionID: sessionID)
                    currentPageReport = SyncReport(sessionID: sessionID, syncID: UUID(),
                        insertedCount: 1, scannedPages: 1, coverage: .partial, status: .partial,
                        reason: "当前屏（人工确认）", source: .visiblePage)
                    archiveNotice = "已加密保存人工确认的文字"
                } catch {
                    archiveNotice = "人工确认的文字未能写入加密归档"
                }
            }
            return true
        } catch {
            state = .failed(.recognition)
            return false
        }
    }

    func confirmSession(displayName: String, type: SessionType, externalID: String?, existingID: UUID?) {
        guard case .resolvingSession = state, let pending = pendingSession else { return }
        do {
            let record: SessionRecord
            if let existingID {
                record = try registry.bindAlias(recordID: existingID, displayName: displayName,
                                                externalID: externalID)
            } else {
                record = try registry.create(displayName: displayName, type: type, externalID: externalID)
            }
            let session = SessionDescriptor(type: record.type, displayName: record.displayName,
                                            localSessionID: record.localSessionID,
                                            externalID: record.externalID,
                                            identitySource: .userConfirmed,
                                            confidence: pending.title.confidence)
            result = makeContext(target: pending.target, capturedAt: pending.capturedAt,
                                 session: session, page: pending.messagePage)
            pendingSession = nil
            state = .ready
        } catch {
            fail(.sessionRegistry)
        }
    }

    func invalidate() {
        generation += 1
        task?.cancel()
        task = nil
        pendingCalibration = nil
        pendingSession = nil
        reviewTarget = nil
        reviewCapturedAt = nil
        reviewImage = nil
        isAutoScrolling = false
        currentArchiveIDs = [:]
        currentPageReport = nil
        if isBusy { state = .idle }
    }

    func noteViewportDirection(_ direction: VisiblePageDirection) {
        viewportDirection = direction
    }

    func clear() {
        invalidate()
        historyReport = nil
        lastVisibleArchiveIDs = []
        viewportDirection = .unknown
        result = nil
        archivedMessages = []
        archiveNotice = nil
        state = .idle
    }

    private static func isValidReviewBounds(_ bounds: CGRect) -> Bool {
        [bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height].allSatisfy(\.isFinite)
            && bounds.width > 0 && bounds.height > 0
            && bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 1 && bounds.maxY <= 1
    }

    func fail(_ failure: ContextFailure) {
        clear()
        state = .failed(failure)
    }

    private func process(captured: CapturedWindow, target: WindowCaptureTarget,
                         layout: ChatLayout, generation current: Int) async throws {
        guard let headerImage = ImageCropper.crop(captured.image, to: layout.headerRegion),
              let messageImage = ImageCropper.crop(captured.image, to: layout.messageRegion) else {
            throw ContextFailure.layout
        }
        state = .recognizingHeader
        let headerBlocks = try await recognizeHeader(headerImage)
        guard generation == current, !Task.isCancelled else { return }
        guard let title = SessionTitleParser.parse(blocks: headerBlocks) else { throw ContextFailure.header }

        state = .recognizingMessages
        let messagePage = try await processMessagePage(messageImage)
        guard generation == current, !Task.isCancelled else { return }
        guard !messagePage.items.isEmpty || messagePage.textBlocks.contains(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            throw ContextFailure.empty
        }

        let matches = try registry.matches(displayName: title.displayName, type: title.type)
            .filter { $0.type == title.type }
        let record: SessionRecord
        if let match = matches.max(by: { $0.updatedAt < $1.updatedAt }) {
            record = match
        } else if title.type == .group, title.rawTitle.hasSuffix("（") || title.rawTitle.hasSuffix("("),
                  let legacy = try registry.records().filter({
                      $0.type == .unknown && $0.displayName == title.rawTitle
                  }).max(by: { $0.updatedAt < $1.updatedAt }) {
            record = try registry.promoteClippedGroup(recordID: legacy.localSessionID,
                                                      rawTitle: title.rawTitle, displayName: title.displayName)
        } else {
            record = try registry.create(displayName: title.displayName, type: title.type, externalID: nil)
        }
        let session = SessionDescriptor(type: record.type, displayName: title.displayName,
                                        localSessionID: record.localSessionID,
                                        externalID: record.externalID,
                                        identitySource: .screenHeader,
                                        confidence: title.confidence)
        reviewTarget = target
        reviewCapturedAt = captured.timestamp
        reviewImage = messageImage
        let initial = makeContext(target: target, capturedAt: captured.timestamp,
                                  session: session, page: messagePage, messageImage: messageImage)
        let collected = await collectLongMessage(initial, target: target, layout: layout,
                                                 generation: current)
        guard generation == current, !Task.isCancelled else { return }
        let finalContext = collected ?? initial
        if result?.session?.localSessionID != finalContext.session?.localSessionID {
            historyReport = nil
        }
        result = finalContext
        state = .ready
        persistRecognizedPage(finalContext, image: reviewImage ?? messageImage)
        viewportRevision += 1
    }

    private func refreshCurrentPageReport(editedArchiveID: UUID) {
        guard currentPageArchiveIDs.contains(editedArchiveID), let report = currentPageReport else { return }
        currentPageReport = SyncReport(sessionID: report.sessionID, syncID: UUID(),
            insertedCount: report.insertedCount, scannedPages: 1, coverage: .partial,
            status: .partial, reason: "当前屏（人工修正）", source: .visiblePage)
    }

    private func persistRecognizedPage(_ context: WorkContext, image: CGImage) {
        guard let openArchive, let sessionID = context.session?.localSessionID,
              let page = VisibleHistoryPageBuilder.make(context, messageImage: image, index: 0) else { return }
        do {
            let archive = try openArchive()
            if !page.messages.isEmpty {
                let existing = try archive.messages(sessionID: sessionID)
                var mapped = VisibleMessageSimilarity.repeatedSequences(reference: existing,
                                                                        observed: page.messages)
                var matchedExisting = Set(mapped.values)
                var candidates: [ArchivedMessage] = []
                for message in page.messages {
                    if mapped[message.id] != nil { continue }
                    if let match = existing.first(where: {
                        !matchedExisting.contains($0.id)
                            && VisibleMessageSimilarity.likelySameCapture($0, message)
                    }) {
                        mapped[message.id] = match.id
                        matchedExisting.insert(match.id)
                    } else {
                        candidates.append(message)
                    }
                }
                let runID = VisibleHistoryPageBuilder.runID(sessionID: sessionID,
                                                           imageSignature: page.imageSignature)
                if try archive.hasSyncRun(id: runID, sessionID: sessionID) {
                    let priorIDs = try archive.messageIDsForSyncRun(id: runID, sessionID: sessionID)
                    if priorIDs.count == candidates.count {
                        for (message, id) in zip(candidates, priorIDs) { mapped[message.id] = id }
                        candidates = []
                    }
                }
                let observedIDs = page.messages.map { mapped[$0.id] ?? $0.id }
                guard let orderedIDs = VisiblePageOrder.merge(existing: existing.map(\.id),
                    observed: observedIDs, previousVisible: lastVisibleArchiveIDs,
                    direction: viewportDirection) else {
                    currentArchiveIDs = mapped
                    archivedMessages = existing
                    archiveNotice = "新消息缺少可确认的前后锚点，暂未写入归档"
                    publishCurrentPageReport(sessionID: sessionID, page: page)
                    return
                }
                let saved = try archive.insertSyncCandidates(candidates, archivedSeenAt: [:],
                    sessionID: sessionID, syncID: runID, idempotentIfRunExists: true)
                let archiveIDs = saved.isEmpty
                    ? try archive.messageIDsForSyncRun(id: runID, sessionID: sessionID) : saved
                if archiveIDs.count == candidates.count {
                    for (message, id) in zip(candidates, archiveIDs) { mapped[message.id] = id }
                }
                let finalOrder = VisiblePageOrder.merge(existing: existing.map(\.id),
                    observed: page.messages.map { mapped[$0.id] ?? $0.id },
                    previousVisible: lastVisibleArchiveIDs, direction: viewportDirection) ?? orderedIDs
                try archive.reorderMessages(sessionID: sessionID, orderedIDs: finalOrder)
                let priorByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
                for message in page.messages where message.senderSource == .ocr
                    && message.senderConfidence == .confirmed {
                    guard let savedID = mapped[message.id],
                          priorByID[savedID]?.senderSource == .session else { continue }
                    _ = try archive.replaceInferredSenderWithOCR(id: savedID, sessionID: sessionID,
                                                                 value: message.senderRaw)
                }
                currentArchiveIDs = mapped
                lastVisibleArchiveIDs = page.messages.compactMap { mapped[$0.id] }
                viewportDirection = .unknown
                archiveNotice = saved.isEmpty ? "本屏已加密保存" : "本屏已加密保存 \(saved.count) 条文字"
            }
            archivedMessages = try archive.messages(sessionID: sessionID)
            publishCurrentPageReport(sessionID: sessionID, page: page)
        } catch {
            archiveNotice = "当前文字未能写入加密归档"
            currentPageReport = nil
        }
    }

    private func publishCurrentPageReport(sessionID: UUID, page: ObservedPage) {
        guard !page.messages.isEmpty else { currentPageReport = nil; return }
        currentPageReport = SyncReport(sessionID: sessionID,
            syncID: VisibleHistoryPageBuilder.runID(sessionID: sessionID,
                                                    imageSignature: page.imageSignature),
            insertedCount: 0, scannedPages: 1, coverage: .partial, status: .partial,
            reason: "仅当前可见页面", source: .visiblePage)
    }

    private func collectLongMessage(_ initial: WorkContext, target: WindowCaptureTarget,
                                    layout: ChatLayout, generation current: Int) async -> WorkContext? {
        guard initial.messages.count == 1, initial.classifications.count == 1,
              let firstRegion = initial.classifications.first,
              firstRegion.kind == .textMessage,
              firstRegion.bounds.minY <= 0.015,
              firstRegion.bounds.height >= 0.4,
              firstRegion.bounds.maxY < 0.98 else { return nil }
        var merged = initial.messages[0].content
        var latest = initial
        var collected = 0
        isAutoScrolling = true
        defer { isAutoScrolling = false }
        for _ in 0..<6 {
            guard generation == current, !Task.isCancelled,
                  scrollVisibleWindow(target, 0.4) else { break }
            do {
                try await Task.sleep(nanoseconds: 450_000_000)
                guard generation == current, !Task.isCancelled else { break }
                let captured = try await capture(target)
                guard let header = ImageCropper.crop(captured.image, to: layout.headerRegion),
                      let message = ImageCropper.crop(captured.image, to: layout.messageRegion),
                      let title = SessionTitleParser.parse(blocks: try await recognizeHeader(header)),
                      title.displayName == initial.session?.displayName else { break }
                let page = try await processMessagePage(message)
                let candidate = makeContext(target: target, capturedAt: captured.timestamp,
                                            session: initial.session, page: page, messageImage: message)
                guard candidate.messages.count == 1, candidate.classifications.count == 1,
                      let region = candidate.classifications.first,
                      region.kind == .textMessage,
                      candidate.messages[0].direction == initial.messages[0].direction,
                      let joined = LongMessageTextMerger.append(merged,
                          next: candidate.messages[0].content), joined.count > merged.count else { break }
                merged = joined
                latest = candidate
                reviewImage = message
                reviewCapturedAt = captured.timestamp
                collected += 1
                if region.bounds.minY > 0.015 { break }
            } catch is CancellationError {
                break
            } catch {
                break
            }
        }
        guard collected > 0, generation == current, !Task.isCancelled else { return nil }
        var combinedMessage = initial.messages[0]
        combinedMessage.content = merged
        return WorkContext(target: target, capturedAt: latest.timestamp, session: initial.session,
                           messages: [combinedMessage], blocks: [], classifications: [],
                           recognitionCoverage: .partial)
    }

    private func captureHistoryPage(target: WindowCaptureTarget, session: SessionDescriptor,
                                    index: Int) async -> ObservedPage? {
        do {
            let captured = try await capture(target)
            let savedLayout = try calibrations.layout(for: target.bundleID)
            let layout = detectLayout(captured.image) ?? savedLayout ?? .manualSuggestion
            guard let header = ImageCropper.crop(captured.image, to: layout.headerRegion),
                  let message = ImageCropper.crop(captured.image, to: layout.messageRegion),
                  let title = SessionTitleParser.parse(blocks: try await recognizeHeader(header)),
                  title.displayName == session.displayName else { return nil }
            let page = try await processMessagePage(message)
            let context = makeContext(target: target, capturedAt: captured.timestamp,
                                      session: session, page: page, messageImage: message)
            return VisibleHistoryPageBuilder.make(context, messageImage: message, index: index)
        } catch {
            return nil
        }
    }

    private func captureHistorySignature(target: WindowCaptureTarget) async -> Data? {
        do {
            let captured = try await capture(target)
            let savedLayout = try calibrations.layout(for: target.bundleID)
            let layout = detectLayout(captured.image) ?? savedLayout ?? .manualSuggestion
            guard let message = ImageCropper.crop(captured.image, to: layout.messageRegion) else { return nil }
            return VisibleHistoryPageBuilder.signature(message)
        } catch { return nil }
    }

    private func makeContext(target: WindowCaptureTarget, capturedAt: Date,
                             session: SessionDescriptor?, page: MessagePageResult,
                             messageImage: CGImage? = nil) -> WorkContext {
        let messages = ChatMessageParser.parse(blocks: page.textBlocks, session: session,
                                               capturedAt: capturedAt, messageImage: messageImage,
                                               regions: page.items, metadataBlocks: page.metadataBlocks)
        return WorkContext(target: target, capturedAt: capturedAt, session: session,
                           messages: messages, blocks: page.textBlocks,
                           metadataBlocks: page.metadataBlocks,
                           classifications: page.items, cardPreviews: page.cardPreviews,
                           recognitionCoverage: page.coverage)
    }

    private func handle(_ error: Error, generation current: Int) {
        guard generation == current else { return }
        if error is CancellationError {
            state = .idle
        } else {
            let fallback: ContextFailure
            switch state {
            case .capturing: fallback = .capture
            case .detectingLayout, .calibrating: fallback = .layout
            case .recognizingHeader, .recognizingMessages, .syncingHistory: fallback = .recognition
            case .resolvingSession: fallback = .sessionRegistry
            case .idle, .ready, .failed: fallback = .recognition
            }
            result = nil
            historyReport = nil
            pendingCalibration = nil
            pendingSession = nil
            state = .failed((error as? ContextFailure) ?? fallback)
        }
    }
}

@MainActor
final class VisibleWindowHistorySource: VisibleHistoryPageSource {
    let safety: () -> SyncSafetyStop?
    let capture: (Int) async -> ObservedPage?
    let signature: () async -> Data?
    let scroll: (CGFloat) -> Bool
    let latestSettleNanoseconds: UInt64

    init(safety: @escaping () -> SyncSafetyStop?,
         capture: @escaping (Int) async -> ObservedPage?,
         signature: @escaping () async -> Data?,
         scroll: @escaping (CGFloat) -> Bool,
         latestSettleNanoseconds: UInt64 = 400_000_000) {
        self.safety = safety
        self.capture = capture
        self.signature = signature
        self.scroll = scroll
        self.latestSettleNanoseconds = latestSettleNanoseconds
    }

    func safetyStop() -> SyncSafetyStop? { safety() }

    func verifyLatest() async -> Bool {
        guard var previous = await signature() else { return false }
        let deadline = Date().addingTimeInterval(90)
        for _ in 0..<180 {
            guard Date() < deadline else { return false }
            guard safety() == nil, !Task.isCancelled, scroll(0.7) else { return false }
            try? await Task.sleep(nanoseconds: latestSettleNanoseconds)
            guard safety() == nil, !Task.isCancelled,
                  let current = await signature() else { return false }
            if current == previous { return true }
            previous = current
        }
        return false
    }

    func capturePage(index: Int) async -> ObservedPage? {
        guard safety() == nil, !Task.isCancelled else { return nil }
        return await capture(index)
    }

    func scrollOlder(fraction: Double) async -> Bool {
        guard safety() == nil, !Task.isCancelled, scroll(-CGFloat(fraction)) else { return false }
        try? await Task.sleep(nanoseconds: 400_000_000)
        return safety() == nil && !Task.isCancelled
    }
}
