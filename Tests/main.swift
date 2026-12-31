import AppKit
import ImageIO
import QuartzCore
import ScreenSaver

// Black-box checks against the compiled release bundle. No assert() or private library.
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("ts-tests-" + UUID().uuidString)
let bundleURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("FAIL", message)
    }
}
func tick(_ seconds: Double) { CFRunLoopRunInMode(.defaultMode, seconds, false) }
func wait(_ timeout: Double, _ predicate: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !predicate() && Date() < end { tick(0.015) }
    return predicate()
}
func descendants(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(descendants) }
func photos(_ v: ScreenSaverView) -> [CALayer] {
    descendants(v.layer!).filter { l in
        guard let content = l.contents else { return false }
        return CFGetTypeID(content as CFTypeRef) == CGImage.typeID
    }
}
func count(_ v: ScreenSaverView) -> Int { v.value(forKey: "totalCompletedTransitions") as? Int ?? -1 }
func next(_ v: ScreenSaverView) { v.perform(NSSelectorFromString("forceAdvanceTransitionForTesting")) }
func makePhotos(_ path: URL, _ sizes: [(Int, Int)], _ count: Int) throws {
    try fm.createDirectory(at: path, withIntermediateDirectories: false)
    for i in 0..<count {
        let (w, h) = sizes[i % sizes.count]
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(
            NSColor(calibratedHue: CGFloat(i) / CGFloat(count), saturation: 0.62, brightness: 0.85, alpha: 1)
                .cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let file = path.appendingPathComponent("image-\(i).jpg")
        let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        if !CGImageDestinationFinalize(dest) { throw CocoaError(.fileWriteUnknown) }
    }
}
func verifyLayout(_ v: ScreenSaverView, _ profile: String, _ available: Int) {
    let tiles = photos(v)
    var frames = [CGRect]()
    var worst = 0.0
    for tile in tiles {
        let image = tile.contents as! CGImage
        let r = tile.convert(tile.bounds, to: v.layer)
        check(
            r.width > 0 && r.height > 0 && v.bounds.insetBy(dx: -1, dy: -1).contains(r),
            "\(profile) tile outside bounds")
        check(
            !frames.contains(where: { $0.intersects(r.insetBy(dx: 1, dy: 1)) }), "\(profile) overlapping tiles")
        frames.append(r)
        let a = Double(image.width) / Double(image.height)
        let b = r.width / r.height
        worst = max(worst, 1 - min(a / b, b / a))
        check(b >= 0.54 && b <= 1.91, "\(profile) extreme slot \(b)")
        if tile.contentsGravity == .resize {
            let rendered = a * tile.contentsRect.width / tile.contentsRect.height
            check(abs(rendered / b - 1) < 0.008, "\(profile) stretched photo")
        }
    }
    let fractions = frames.map { $0.width * $0.height / (v.bounds.width * v.bounds.height) }
    check(tiles.count > 0 && tiles.count <= available, "\(profile) too many or zero photos: \(tiles.count)")
    check(worst < 0.165, "\(profile) crop beyond budget: \(worst)")
    if let lo = fractions.min(), let hi = fractions.max() {
        check(hi / lo <= 2.65, "\(profile) uneven tile area \(hi/lo)")
        if available >= 6 { check(fractions.reduce(0, +) > 0.68, "\(profile) wasted screen area") }
    }
}
func run() throws {
    setenv("TILESHIFT_TEST_MODE", "1", 1)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let bundle = Bundle(url: bundleURL)!
    try bundle.loadAndReturnError()
    let cls = bundle.principalClass as! ScreenSaverView.Type
    let wide = (1600, 900)
    let standard = (1600, 1200)
    let upright = (900, 1600)
    let portrait = (1200, 1600)
    let sets = [
        ("small", [standard], 6), ("mixed", [standard, wide, portrait, upright, standard], 18),
        ("portrait", [portrait, upright], 12), ("landscape", [standard], 14),
        ("wide", [wide], 10), ("single", [standard], 1), ("pair", [portrait, wide], 2),
    ]
    for (name, sz, n) in sets {
        let path = root.appendingPathComponent(name)
        try makePhotos(path, sz, n)
        setenv("TILESHIFT_PHOTO_DIR", path.path, 1)
        let size = NSSize(width: name == "mixed" ? 864 : 960, height: name == "mixed" ? 559 : 540)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
            defer: false)
        let view = cls.init(frame: .zero, isPreview: false)!
        window.contentView!.addSubview(view)
        view.setFrameSize(size)
        view.startAnimation()
        check(wait(4) { !photos(view).isEmpty }, "\(name) no start")
        view.layer?.speed = 24
        verifyLayout(view, name, n)
        if name == "wide" {
            let occupied = photos(view).reduce(0.0) { $0 + $1.bounds.width * $1.bounds.height }
            check(occupied / (size.width * size.height) > 0.90, "uniform wide photos leave margins")
        }
        if name == "mixed" {
            check(
                view.hasConfigureSheet && view.configureSheet != nil && view.configureSheet != nil,
                "could not reopen settings")
        }
        if n >= 6 {
            for _ in 0..<(name == "small" ? 3 : 10) {
                let before = count(view)
                next(view)
                if !wait(2, { count(view) > before }) {
                    check(false, "\(name) stalled")
                    break
                }
                verifyLayout(view, name, n)
            }
        }
        if name == "mixed" {
            view.layer?.speed = 1
            next(view)
            let moving = wait(2) {
                photos(view).contains { ($0.animationKeys() ?? []).contains(where: { $0.contains("glide") }) }
            }
            check(moving, "no glide in progress")
            let glides = photos(view).compactMap {
                $0.animation(forKey: "tileshift.glide") as? CAAnimationGroup
            }
            check(
                !glides.isEmpty
                    && glides.allSatisfy {
                        abs($0.duration - 2.4) < 0.001
                            && ($0.animations ?? []).allSatisfy { abs($0.duration - 2.4) < 0.001 }
                    }, "default glide duration")
            view.stopAnimation()
            tick(0.08)
            check(photos(view).isEmpty, "old image layers after stop during glide")
            view.startAnimation()
            check(wait(4) { !photos(view).isEmpty }, "restart failed")
            let old = root.appendingPathComponent("temporarily-away")
            try fm.moveItem(at: path, to: old)
            let before = count(view)
            next(view)
            tick(0.6)
            try fm.moveItem(at: old, to: path)
            check(wait(6) { count(view) > before }, "did not recover after temporary folder loss")
            let bigger = CGSize(width: 1280, height: 720)
            view.setFrameSize(bigger)
            tick(0.3)
            check(
                wait(4) {
                    !photos(view).isEmpty
                        && photos(view).contains {
                            $0.convert($0.bounds, to: view.layer).maxX > 1000
                        }
                }, "resize did not repopulate")
            verifyLayout(view, "resized", n)
        }
        view.stopAnimation()
        check(photos(view).isEmpty, "\(name) layer contents after stop")
        window.orderOut(nil)
        print("checked", name, "cumulative failures", failures)
    }
}
try run()
exit(failures == 0 ? 0 : 1)
