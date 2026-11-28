import Foundation

enum VisiblePageDirection {
    case older, newer, unknown
}

/// Preserve the archive's established sequence while placing a newly observed page
/// against an overlapping message, or against the immediately preceding viewport.
enum VisiblePageOrder {
    static func merge(existing: [UUID], observed: [UUID], previousVisible: [UUID],
                      direction: VisiblePageDirection) -> [UUID]? {
        let old = Set(existing)
        let seen = Set(observed)
        guard seen.count == observed.count else { return nil }
        var result = existing
        if existing.isEmpty { return observed }
        let anchors = observed.filter { old.contains($0) }
        if !anchors.isEmpty {
            let positions = Dictionary(uniqueKeysWithValues: existing.enumerated().map { ($0.element, $0.offset) })
            guard zip(anchors, anchors.dropFirst()).allSatisfy({ pair in
                positions[pair.0, default: -1] < positions[pair.1, default: -1]
            }) else { return nil }
            for (index, id) in observed.enumerated() where !old.contains(id) {
                if let next = observed[(index + 1)...].first(where: { result.contains($0) }),
                   let position = result.firstIndex(of: next) {
                    result.insert(id, at: position)
                } else if let previous = observed[..<index].reversed().first(where: { result.contains($0) }),
                          let position = result.firstIndex(of: previous) {
                    result.insert(id, at: position + 1)
                } else { return nil }
            }
            return result
        }
        let previous = previousVisible.filter { old.contains($0) }
        switch direction {
        case .older:
            guard let first = previous.first, let index = result.firstIndex(of: first) else { return nil }
            result.insert(contentsOf: observed, at: index)
        case .newer:
            guard let last = previous.last, let index = result.firstIndex(of: last) else { return nil }
            result.insert(contentsOf: observed, at: index + 1)
        case .unknown:
            return nil
        }
        return result
    }
}
