import Foundation

/// The source may inspect only the authorized, visible WeChat window.
@MainActor
protocol VisibleHistoryPageSource: AnyObject {
    func safetyStop() -> SyncSafetyStop?
    func verifyLatest() async -> Bool
    func capturePage(index: Int) async -> ObservedPage?
    func scrollOlder(fraction: Double) async -> Bool
}

@MainActor
struct VisibleHistoryCollector {
    let boundary: SyncBoundary
    let maximumPages: Int
    let maximumDuration: TimeInterval

    init(boundary: SyncBoundary = SyncBoundary(), maximumPages: Int = 200,
         maximumDuration: TimeInterval = 120) {
        self.boundary = boundary
        self.maximumPages = maximumPages
        self.maximumDuration = maximumDuration
    }

    func run(sessionID: UUID, source: VisibleHistoryPageSource,
             archive: ArchiveRepository, startedAt: Date = Date()) async -> SyncReport {
        let syncID = UUID()
        func report(_ inserted: Int, _ pages: Int, _ coverage: SyncCoverage,
                    _ status: SyncRunStatus, _ reason: String) -> SyncReport {
            SyncReport(sessionID: sessionID, syncID: syncID, insertedCount: inserted,
                       scannedPages: pages, coverage: coverage, status: status,
                       reason: reason, source: .visibleWindow)
        }
        guard source.safetyStop() == nil else {
            return report(0, 0, .partial, .cancelled, "窗口或权限已变化")
        }
        guard await source.verifyLatest(), source.safetyStop() == nil, !Task.isCancelled else {
            return report(0, 0, .partial, .partial, "无法确认已到达最新消息")
        }
        let scanStartedAt = Date()
        do {
            let archived = try archive.messages(sessionID: sessionID)
            var stitcher = PageStitcher(archived: archived, visibleScrolling: true)
            var pages: [ObservedPage] = []
            var scannedPages = 0
            var finalCandidates: [ArchivedMessage] = []
            var seenAt: [UUID: Date] = [:]
            var possibleDuplicates = Set<UUID>()
            var alreadyStored = Set<UUID>()
            var newestPageWasStored = false
            var decision: BoundaryDecision = .partial(reason: "尚未证实覆盖近 24 小时")
            while scannedPages < maximumPages && Date().timeIntervalSince(scanStartedAt) < maximumDuration {
                guard !Task.isCancelled, source.safetyStop() == nil else {
                    decision = .partial(reason: "采集已取消或目标窗口变化")
                    break
                }
                guard let page = await source.capturePage(index: pages.count),
                      !Task.isCancelled, source.safetyStop() == nil,
                      page.messages.allSatisfy({ $0.sessionID == sessionID }) else {
                    decision = .partial(reason: "当前页无法安全识别")
                    break
                }
                scannedPages += 1
                if let last = pages.last, last.imageSignature == page.imageSignature {
                    decision = .partial(reason: "画面无进展，尚未证实 24 小时边界")
                    break
                }
                if let last = pages.last,
                   MessageAnchor.adjacentVisible(older: page.messages, newer: last.messages) == nil {
                    decision = .partial(reason: "相邻页面缺少可靠连续重叠")
                    break
                }
                pages.append(page)
                let pageRunID = VisibleHistoryPageBuilder.runID(sessionID: sessionID,
                                                                imageSignature: page.imageSignature)
                let storedPageIDs = try archive.hasSyncRun(id: pageRunID, sessionID: sessionID)
                    ? Set(page.messages.map(\.id)) : Set<UUID>()
                if pages.count == 1 { newestPageWasStored = !storedPageIDs.isEmpty }
                let stitched = stitcher.append(page)
                finalCandidates = stitched.orderedCandidates
                possibleDuplicates = stitched.possibleDuplicate
                alreadyStored.formUnion(storedPageIDs)
                for overlap in stitched.overlaps where storedPageIDs.contains(overlap.observedID) {
                    alreadyStored.insert(overlap.existingID)
                }
                for id in stitched.archivedObservationIDs {
                    seenAt[id] = max(seenAt[id] ?? .distantPast, page.capturedAt)
                }
                decision = boundary.evaluateVisibleHistory(pages: pages, archived: archived,
                                                           startedAt: startedAt)
                guard case .continue = decision else { break }
                guard await source.scrollOlder(fraction: 0.4) else {
                    decision = .partial(reason: "无法安全滚动到更早消息")
                    break
                }
            }
            if scannedPages == maximumPages || Date().timeIntervalSince(scanStartedAt) >= maximumDuration {
                decision = .partial(reason: "达到采集页数或时间上限")
            }
            guard !pages.isEmpty else {
                return report(0, scannedPages, .partial, Task.isCancelled ? .cancelled : .partial,
                              "没有可保存的已验证页面")
            }
            for index in finalCandidates.indices where possibleDuplicates.contains(finalCandidates[index].id) {
                finalCandidates[index].dedupeState = .unresolved
            }
            finalCandidates.removeAll { alreadyStored.contains($0.id) }
            guard source.safetyStop() == nil, !Task.isCancelled else {
                return report(0, scannedPages, .partial, .cancelled, "提交前目标窗口变化")
            }
            let inserted = try archive.insertSyncCandidates(finalCandidates, archivedSeenAt: seenAt,
                sessionID: sessionID, syncID: syncID,
                insertBeforeExisting: newestPageWasStored)
            var markedAllPages = true
            for page in pages {
                let pageRunID = VisibleHistoryPageBuilder.runID(sessionID: sessionID,
                                                                imageSignature: page.imageSignature)
                if (try? archive.insertSyncCandidates([], archivedSeenAt: [:],
                    sessionID: sessionID, syncID: pageRunID, idempotentIfRunExists: true)) == nil {
                    markedAllPages = false
                }
            }
            let coverage = decision.coverage
            return report(inserted.count, scannedPages, coverage,
                          coverage == .complete && markedAllPages ? .complete : .partial,
                          markedAllPages ? decision.reason : "消息已保存，页面去重标记未完成")
        } catch {
            return report(0, 0, .partial, .failed, "加密归档失败")
        }
    }
}

private extension BoundaryDecision {
    var reason: String {
        switch self {
        case .continue: "尚未证实覆盖近 24 小时"
        case .complete(let reason), .partial(let reason): reason
        }
    }
}
