import CoreGraphics
import Foundation

// Repeatable shuffled-looking input. Exercise the planner without AppKit timing.
let formats = [4.0 / 3, 16.0 / 9, 3.0 / 4, 9.0 / 16]
var seed: UInt64 = 8342
var failures = [String: Int]()
var worst = 1.0
var minCoverage = 1.0
var screenCount = 0
func check(_ passed: Bool, _ label: String) {
    if !passed { failures[label, default: 0] += 1 }
}
func verify(_ rows: [[PhotoItem]], _ size: CGSize, _ gap: CGFloat) {
    let rowFrames = LayoutChoreographer.rowFrames(in: size, count: rows.count, gap: gap)
    var area = [Double]()
    var seen = Set<URL>()
    for (i, photos) in rows.enumerated() {
        let row = rowFrames[i]
        let frames = LayoutChoreographer.justifiedTileFrames(
            for: photos, rowWidth: row.width,
            rowHeight: row.height, gap: gap, scale: 2, maxTileAspect: 1.62)
        check(frames.count == photos.count, "missing slots")
        for (item, slot) in zip(photos, frames) {
            check(seen.insert(item.url).inserted, "duplicate")
            let ratio = slot.width / slot.height
            check(min(item.aspect / ratio, ratio / item.aspect) >= 0.837, "crop")
            area.append(slot.width * slot.height)
        }
    }
    let extent = area.max()! / area.min()!
    let coverage = area.reduce(0, +) / (size.width * size.height)
    worst = max(worst, extent)
    minCoverage = min(minCoverage, coverage)
    check(extent <= 2.65, "area ratio")
    check(coverage > 0.68, "coverage")
    screenCount += 1
}
for size in [
    CGSize(width: 864, height: 559), CGSize(width: 960, height: 540), CGSize(width: 1728, height: 1117),
    CGSize(width: 1920, height: 1080),
] {
    for seq in 0..<120 {
        let items: [PhotoItem] = (0..<24).map { n in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let a = seq == 0 ? formats[(n / 6) % 4] : seq == 1 ? formats[n % 2 + 2] : formats[Int(seed >> 62)]
            return PhotoItem(
                url: URL(fileURLWithPath: "/sample/\(n)"), pixelWidth: Int(1440 * a), pixelHeight: 1440,
                aspect: a)
        }
        let deck = PhotoDeck(items: items, shuffle: false)
        let planner = LayoutChoreographer()
        var rows = planner.planInitialRows(deck: deck, viewSize: size, gap: 10)
        var seen = Set(rows.flatMap { $0.map(\.url) })
        for _ in 0..<80 {
            verify(rows, size, 10)
            guard let next = planner.planNextShift(rows: rows, deck: deck, viewSize: size, gap: 10) else {
                check(false, "stalled")
                break
            }
            seen.formUnion(next.incomingPhotos.map(\.url))
            rows[next.rowIndex] = next.finalRowPhotos
        }
        check(seen.count == items.count, "skipped image")
    }
}
print(
    "Layout", screenCount, "frames, worst area ratio", worst, "minimum coverage", minCoverage, "failures",
    failures)
exit(failures.isEmpty ? 0 : 1)
