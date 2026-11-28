import Foundation

/// Joins two OCR views of the same visible bubble only when they share a strong anchor.
enum LongMessageTextMerger {
    static func append(_ first: String, next: String) -> String? {
        let older = Array(first), newer = Array(next)
        guard older.count >= 24, newer.count >= 24 else { return nil }
        let anchorLength = 20
        var best: (start: Int, overlap: Int)?
        let searchLimit = min(newer.count - anchorLength, max(0, newer.count / 2))
        for nextOffset in 0...searchLimit {
            let anchor = newer[nextOffset..<(nextOffset + anchorLength)]
            for oldOffset in 0...(older.count - anchorLength) where
                older[oldOffset..<(oldOffset + anchorLength)].elementsEqual(anchor) {
                let start = oldOffset - nextOffset
                guard start >= 0, start < older.count else { continue }
                let overlap = min(older.count - start, newer.count)
                guard overlap >= anchorLength else { continue }
                let equal = (0..<overlap).reduce(0) { count, offset in
                    count + (older[start + offset] == newer[offset] ? 1 : 0)
                }
                guard equal * 10 >= overlap * 9 else { continue }
                if best == nil || overlap > best!.overlap { best = (start, overlap) }
            }
        }
        guard let best else { return nil }
        return String(older.prefix(best.start) + newer)
    }
}
