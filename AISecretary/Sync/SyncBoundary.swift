import Foundation

enum SyncCoverage: String, Codable, Equatable { case complete, partial }

enum BoundaryDecision: Equatable {
    case `continue`
    case complete(reason: String)
    case partial(reason: String)

    var coverage: SyncCoverage {
        if case .complete = self { return .complete }
        return .partial
    }
}

struct SyncBoundary {
    let timeZone: TimeZone
    init(timeZone: TimeZone = .current) { self.timeZone = timeZone }

    func evaluate(pages: [ObservedPage], archived: [ArchivedMessage], startedAt: Date) -> BoundaryDecision {
        guard !pages.isEmpty else { return .partial(reason: "尚无可见页面") }
        for (newer, older) in zip(pages, pages.dropFirst()) {
            guard MessageAnchor.adjacent(older: older.messages, newer: newer.messages) != nil else {
                return .partial(reason: "相邻页面缺少可靠连续重叠")
            }
        }
        if pages.last?.reachedConversationTop == true {
            return .complete(reason: "已验证到达会话顶部")
        }
        var dates: [Date] = []
        for page in pages {
            guard !page.confirmedTimeLabels.isEmpty else { return .partial(reason: "页面时间未确定") }
            var pageDates: [Date] = []
            for label in page.confirmedTimeLabels {
                guard let date = resolve(label, startedAt: startedAt), date <= startedAt else {
                    return .partial(reason: "可见时间无法归属具体日期")
                }
                pageDates.append(date)
            }
            guard zip(pageDates, pageDates.dropFirst()).allSatisfy({ $0 <= $1 }) else {
                return .partial(reason: "页面时间顺序有歧义")
            }
            dates.append(contentsOf: pageDates)
        }
        if dates.contains(where: { $0 <= startedAt.addingTimeInterval(-24 * 60 * 60) }) {
            return .complete(reason: "已到达可靠的 24 小时时间边界")
        }
        if pages.contains(where: { MessageAnchor.archived(archived, observed: $0.messages) != nil }) {
            return .complete(reason: "已找到归档连续锚点")
        }
        return .continue
    }

    /// Live captures may show only HH:mm on intermediate pages. A continuous visual
    /// overlap plus an older dated separator is enough; undated pages alone are not.
    func evaluateVisibleHistory(pages: [ObservedPage], archived: [ArchivedMessage],
                                startedAt: Date) -> BoundaryDecision {
        guard !pages.isEmpty else { return .partial(reason: "尚无可见页面") }
        for (newer, older) in zip(pages, pages.dropFirst()) {
            guard MessageAnchor.adjacentVisible(older: older.messages, newer: newer.messages) != nil else {
                return .partial(reason: "相邻页面缺少可靠连续重叠")
            }
        }
        if pages.last?.reachedConversationTop == true {
            return .complete(reason: "已验证到达会话顶部")
        }
        for label in pages.last?.confirmedTimeLabels ?? [] {
            guard let date = resolve(label, startedAt: startedAt), date <= startedAt else {
                return .partial(reason: "可见时间无法归属具体日期")
            }
            if date <= startedAt.addingTimeInterval(-24 * 60 * 60) {
                return .complete(reason: "已到达可靠的 24 小时时间边界")
            }
        }
        return .continue
    }

    private func resolve(_ raw: String, startedAt: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = text
        for (prefix, offset) in [("今天", 0), ("昨天", -1)] where text.hasPrefix(prefix + " ") {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startedAt) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            normalized = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!) + text.dropFirst(prefix.count)
        }
        normalized = normalized.replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-").replacingOccurrences(of: "日", with: "")
        guard normalized.range(of: #"^\d{4}-\d{1,2}-\d{1,2} \d{1,2}:\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let values = normalized.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        guard values.count == 5 else { return nil }
        let components = DateComponents(year: values[0], month: values[1], day: values[2], hour: values[3], minute: values[4])
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date) == components else { return nil }
        // Fall-back DST repeats a wall-clock minute. Without an offset either occurrence is possible.
        let searchStart = calendar.startOfDay(for: date).addingTimeInterval(-1)
        let first = calendar.nextDate(after: searchStart, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .first)
        let last = calendar.nextDate(after: searchStart, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .last)
        guard first == last else { return nil }
        return date
    }
}
