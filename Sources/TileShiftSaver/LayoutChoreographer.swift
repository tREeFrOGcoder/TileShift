import CoreGraphics
import Foundation

struct RowShiftPlan {
    let rowIndex: Int
    let retireCount: Int
    let incomingPhotos: [PhotoItem]
    let finalRowPhotos: [PhotoItem]
}

/// Rows are independent. A shift can change the width of a photograph but never its aspect ratio.
final class LayoutChoreographer {
    private var nextRow = 0
    private var maxTileAspect = 1.62

    static func rowFrames(in size: CGSize, count: Int, gap: CGFloat) -> [CGRect] {
        let height = max(1, size.height - CGFloat(count + 1) * gap) / CGFloat(count)
        return (0..<count).map { i in
            let y = gap + CGFloat(count - i - 1) * (height + gap)
            return CGRect(x: 0, y: y, width: size.width, height: height)
        }
    }

    /// Keep at least 85% of a standard photo's area. If the row cannot be filled
    /// inside those limits, center it instead of stretching the last photograph.
    static func justifiedTileFrames(
        for photos: [PhotoItem], rowWidth: CGFloat, rowHeight: CGFloat,
        gap: CGFloat, scale: CGFloat, maxTileAspect: CGFloat
    ) -> [CGRect] {
        guard !photos.isEmpty, rowHeight > 0 else { return [] }
        let usable = max(1, rowWidth - CGFloat(photos.count + 1) * gap)
        let target = usable / rowHeight
        let aspects = photos.map { CGFloat($0.layoutAspect) }
        let low = aspects.map { max(0.65, $0 * 0.85) }
        let high = aspects.map { min(maxTileAspect, $0 / 0.85) }
        // A sublinear weight brings the areas closer together in mixed rows.
        let weights = aspects.map { pow($0, 0.64) }
        func widths(_ factor: CGFloat) -> [CGFloat] {
            aspects.indices.map { min(high[$0], max(low[$0], weights[$0] * factor)) }
        }
        var lower: CGFloat = 0
        var upper: CGFloat = 4
        for _ in 0..<20 {
            let mid = (lower + upper) * 0.5
            if widths(mid).reduce(0, +) < target { lower = mid } else { upper = mid }
        }
        let ratios = widths(upper)
        let sum = ratios.reduce(0, +)
        let h = min(rowHeight, usable / sum)
        let pixelScale = max(1, scale)
        func snap(_ value: CGFloat) -> CGFloat { (value * pixelScale).rounded() / pixelScale }
        let y = snap((rowHeight - h) * 0.5)
        var x = gap + (usable - h * sum) * 0.5
        return ratios.map { ratio in
            let start = snap(x)
            x += h * ratio
            let end = snap(x)
            x += gap
            return CGRect(x: start, y: y, width: max(1, end - start), height: max(1, snap(h)))
        }
    }

    private func cost(_ photos: [PhotoItem], in row: CGRect, gap: CGFloat) -> Double {
        let freeWidth = max(1, row.width - CGFloat(photos.count + 1) * gap)
        let fill = photos.reduce(0.0) { $0 + $1.layoutAspect } * row.height / freeWidth
        let minimum = photos.reduce(0.0) { $0 + max(0.65, $1.layoutAspect * 0.85) }
        let overflow = max(0, minimum * row.height / freeWidth - 1)
        let maximum = photos.reduce(0.0) { $0 + min(maxTileAspect, $1.layoutAspect / 0.85) }
        let unused = max(0, 1 - maximum * row.height / freeWidth)
        let narrowest = photos.map { max(0.65, $0.layoutAspect * 0.85) }.min() ?? 1
        // A small portrait becomes disproportionately small when the row must shrink.
        let imbalance = max(0, maxTileAspect * pow(1 + overflow, 2) / narrowest - 2.60)
        return abs(log(fill)) + 4 * overflow + unused + 6 * imbalance
            + 0.045 * Double(max(0, photos.count - 2))
    }

    func planInitialRows(deck: PhotoDeck, viewSize: CGSize, gap: CGFloat) -> [[PhotoItem]] {
        nextRow = 0
        maxTileAspect = deck.maxTileAspect
        guard deck.totalCount > 0 else { return [] }
        let count = deck.rowCount
        let rows = Self.rowFrames(in: viewSize, count: count, gap: gap)
        // Leave a spare for the next shift even when a small album would exactly fill both rows.
        let limit = deck.totalCount >= 3 ? deck.totalCount - 1 : deck.totalCount
        let available = deck.peekSequential(count: min(limit, count * 4), excluding: [])
        var result = [[PhotoItem]]()
        var best = Double.infinity
        // Take a prefix of the deck. Split that prefix between both rows jointly:
        // a run of vertical images should not leave half the first row empty.
        let minimum = count == 1 ? 1 : 4
        for n in minimum...available.count {
            let prefix = Array(available.prefix(n))
            if count == 1 {
                let score = cost(prefix, in: rows[0], gap: gap)
                if score < best {
                    best = score
                    result = [prefix]
                }
                continue
            }
            // Mirror assignments have the same cost. Keep the first item in row one.
            for mask in stride(from: 1, to: 1 << n, by: 2) {
                let k = mask.nonzeroBitCount
                guard (2...4).contains(k), (2...4).contains(n - k) else { continue }
                var top = [PhotoItem]()
                var bottom = [PhotoItem]()
                for (i, item) in prefix.enumerated() {
                    if mask & (1 << i) != 0 { top.append(item) } else { bottom.append(item) }
                }
                let score = cost(top, in: rows[0], gap: gap) + cost(bottom, in: rows[1], gap: gap)
                if score < best {
                    best = score
                    result = [top, bottom]
                }
            }
        }
        deck.consume(Array(available.prefix(result.reduce(0) { $0 + $1.count })))
        return result
    }

    func planNextShift(rows: [[PhotoItem]], deck: PhotoDeck, viewSize: CGSize, gap: CGFloat) -> RowShiftPlan? {
        guard !rows.isEmpty else { return nil }
        let index = nextRow % rows.count
        let old = rows[index]
        let seen = Set(rows.flatMap { $0.map(\.url) })
        let available = deck.peekSequential(count: 3, excluding: seen)
        guard !old.isEmpty, !available.isEmpty else { return nil }
        let frame = Self.rowFrames(in: viewSize, count: rows.count, gap: gap)[index]
        var best: RowShiftPlan?
        var bestCost = Double.infinity
        for retire in 1...old.count {
            let keeping = old.dropFirst(retire)
            for add in 1...available.count {
                let incoming = Array(available.prefix(add))
                let final = Array(keeping) + incoming
                guard final.count <= 4, final.count >= (rows.count == 1 ? 1 : 2) else { continue }
                // Prefer one new image per beat unless the composition really needs more.
                let score = cost(final, in: frame, gap: gap) + 0.055 * Double(retire + add - 2)
                if score < bestCost {
                    bestCost = score
                    best = RowShiftPlan(
                        rowIndex: index, retireCount: retire, incomingPhotos: incoming, finalRowPhotos: final)
                }
            }
        }
        if let plan = best {
            nextRow = (index + 1) % rows.count
            deck.consume(plan.incomingPhotos)
        }
        return best
    }
}
