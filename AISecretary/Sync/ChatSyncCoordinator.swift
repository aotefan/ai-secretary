import Foundation

/// Stage A has no production implementation. A future visible-window source must prove each condition.
protocol ChatSyncPageSource: AnyObject {
    func safetyStop() -> SyncSafetyStop?
    func verifyLatest() -> Bool
    func capturePage() -> ObservedPage?
    func scrollOlder(fraction: Double) -> Bool
    func currentTime() -> Date
}

enum SyncSafetyStop: Equatable {
    case sessionChanged, windowUnavailable, permissionRevoked, userIntervened, cancelled
}

enum SyncReportSource: Equatable { case injectedPages, visibleWindow, visiblePage }
enum SyncRunStatus: Equatable { case complete, partial, cancelled, failed }

struct SyncReport {
    let sessionID: UUID
    let syncID: UUID
    let insertedCount: Int
    let scannedPages: Int
    let coverage: SyncCoverage
    let status: SyncRunStatus
    let reason: String
    let source: SyncReportSource
    init(sessionID: UUID, syncID: UUID, insertedCount: Int, scannedPages: Int,
         coverage: SyncCoverage, status: SyncRunStatus, reason: String,
         source: SyncReportSource = .injectedPages) {
        self.sessionID = sessionID
        self.syncID = syncID
        self.insertedCount = insertedCount
        self.scannedPages = scannedPages
        self.coverage = coverage
        self.status = status
        self.reason = reason
        self.source = source
    }
}

final class ChatSyncCoordinator {
    private let boundary: SyncBoundary
    private let lock = NSLock()
    private var active = false
    private var cancelled = false
    private var terminalSelected = false

    init(boundary: SyncBoundary = SyncBoundary()) { self.boundary = boundary }

    func cancel() {
        lock.lock()
        if active && !terminalSelected { cancelled = true }
        lock.unlock()
    }

    func run(sessionID: UUID, startedAt: Date, source: ChatSyncPageSource, archive: ArchiveRepository) -> SyncReport {
        let syncID = UUID()
        lock.lock()
        guard !active else {
            lock.unlock()
            return SyncReport(sessionID: sessionID, syncID: syncID, insertedCount: 0, scannedPages: 0,
                              coverage: .partial, status: .failed, reason: "已有同步任务在运行")
        }
        active = true
        cancelled = false
        terminalSelected = false
        lock.unlock()
        defer {
            lock.lock()
            active = false
            cancelled = false
            terminalSelected = false
            lock.unlock()
        }

        var pages: [ObservedPage] = []
        var finalCandidates: [ArchivedMessage] = []
        var archivedSeenAt: [UUID: Date] = [:]
        var possibleDuplicateIDs = Set<UUID>()
        var outcome: BoundaryDecision = .partial(reason: "尚未证实覆盖范围")
        var stop: SyncSafetyStop?
        do {
            let archived = try archive.messages(sessionID: sessionID)
            var stitcher = PageStitcher(archived: archived)
            if let detectedStop = safetyStop(source) { stop = detectedStop; outcome = .partial(reason: "安全状态变化：\(detectedStop)") }
            else if !source.verifyLatest() { outcome = .partial(reason: "无法证实已回到最新消息") }
            else if let detectedStop = safetyStop(source) { stop = detectedStop; outcome = .partial(reason: "安全状态变化：\(detectedStop)") }
            else {
                while pages.count < 200 {
                    if source.currentTime().timeIntervalSince(startedAt) >= 120 {
                        outcome = .partial(reason: "已达到 120 秒上限")
                        break
                    }
                    if let detectedStop = safetyStop(source) {
                        stop = detectedStop
                        outcome = .partial(reason: "安全状态变化：\(detectedStop)")
                        break
                    }
                    guard let page = source.capturePage() else {
                        outcome = .partial(reason: "无法采集可见页面")
                        break
                    }
                    if let detectedStop = safetyStop(source) {
                        stop = detectedStop
                        outcome = .partial(reason: "采集后安全状态变化：\(detectedStop)")
                        break
                    }
                    if source.currentTime().timeIntervalSince(startedAt) >= 120 {
                        outcome = .partial(reason: "已达到 120 秒上限")
                        break
                    }
                    guard page.messages.allSatisfy({ $0.sessionID == sessionID }) else {
                        outcome = .partial(reason: "页面会话不一致")
                        break
                    }
                    if let previous = pages.last, previous.imageSignature == page.imageSignature {
                        outcome = .partial(reason: "画面无进展")
                        break
                    }
                    pages.append(page)
                    let result = stitcher.append(page)
                    finalCandidates = result.orderedCandidates
                    possibleDuplicateIDs = result.possibleDuplicate
                    for id in result.archivedObservationIDs {
                        archivedSeenAt[id] = max(archivedSeenAt[id] ?? .distantPast, page.capturedAt)
                    }
                    outcome = boundary.evaluate(pages: pages, archived: archived, startedAt: startedAt)
                    if case .continue = outcome {
                        if pages.count == 200 {
                            outcome = .partial(reason: "已达到 200 页上限")
                            break
                        }
                        if let detectedStop = safetyStop(source) {
                            stop = detectedStop
                            outcome = .partial(reason: "安全状态变化：\(detectedStop)")
                            break
                        }
                        guard source.scrollOlder(fraction: 0.7) else {
                            outcome = .partial(reason: "无法安全滚动到更早页面")
                            break
                        }
                    } else { break }
                }
            }
            guard !pages.isEmpty else {
                return finish(sessionID: sessionID, syncID: syncID, insertedCount: 0, scannedPages: 0,
                              coverage: .partial, status: stop == .cancelled ? .cancelled : .partial, reason: outcome.reason)
            }
            if let detectedStop = safetyStop(source) {
                stop = detectedStop
                outcome = .partial(reason: "提交前安全状态变化：\(detectedStop)")
            }
            for index in finalCandidates.indices where possibleDuplicateIDs.contains(finalCandidates[index].id) {
                finalCandidates[index].dedupeState = .unresolved
            }
            // Commit only final ordered candidates. A later archive anchor may have retracted earlier observations.
            let ids = try archive.insertSyncCandidates(finalCandidates, archivedSeenAt: archivedSeenAt,
                                                       sessionID: sessionID, syncID: syncID)
            if let detectedStop = safetyStop(source) {
                stop = detectedStop
                outcome = .partial(reason: "提交后安全状态变化：\(detectedStop)")
            }
            return finish(sessionID: sessionID, syncID: syncID, insertedCount: ids.count, scannedPages: pages.count,
                          coverage: outcome.coverage, status: outcome.coverage == .complete ? .complete
                              : stop == .cancelled ? .cancelled : .partial, reason: outcome.reason)
        } catch {
            return finish(sessionID: sessionID, syncID: syncID, insertedCount: 0, scannedPages: pages.count,
                          coverage: .partial, status: .failed, reason: "加密归档失败（未提交本次候选）")
        }
    }

    private func safetyStop(_ source: ChatSyncPageSource) -> SyncSafetyStop? {
        lock.lock()
        let wasCancelled = cancelled
        lock.unlock()
        guard !wasCancelled else { return .cancelled }
        let detected = source.safetyStop()
        lock.lock()
        let cancelledDuringCheck = cancelled
        lock.unlock()
        return cancelledDuringCheck ? .cancelled : detected
    }

    private func finish(sessionID: UUID, syncID: UUID, insertedCount: Int, scannedPages: Int,
                        coverage: SyncCoverage, status: SyncRunStatus, reason: String) -> SyncReport {
        lock.lock()
        let wasCancelled = cancelled
        terminalSelected = true
        lock.unlock()
        return SyncReport(sessionID: sessionID, syncID: syncID, insertedCount: insertedCount, scannedPages: scannedPages,
                          coverage: wasCancelled ? .partial : coverage, status: wasCancelled ? .cancelled : status,
                          reason: wasCancelled ? "用户已取消同步" : reason)
    }
}

private extension BoundaryDecision {
    var reason: String {
        switch self {
        case .continue: return "尚未证实覆盖范围"
        case .complete(let reason), .partial(let reason): return reason
        }
    }
}
