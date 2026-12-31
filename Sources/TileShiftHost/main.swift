import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import QuartzCore
import ScreenSaver

// MARK: - Process Memory & Thread Diagnostics

func currentPhysFootprintMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return -1.0 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
}

func generateSynthetic(at dir: URL, large: Bool) throws {
    let count = large ? 18 : 10
    let width = large ? 6224 : 1600
    let height = large ? 4672 : 1200
    let cs = CGColorSpaceCreateDeviceRGB()

    for idx in 0..<count {
        let isPortrait = (idx % 5 == 0)
        let w = isPortrait ? height : width
        let h = isPortrait ? width : height
        let fileURL = dir.appendingPathComponent(String(format: "sample_%02d.jpg", idx))
        try autoreleasepool {
            guard
                let ctx = CGContext(
                    data: nil,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            else { throw CocoaError(.fileWriteUnknown) }

            let hue = CGFloat(idx) / CGFloat(max(1, count))
            let c1 = NSColor(calibratedHue: hue, saturation: 0.65, brightness: 0.85, alpha: 1.0).cgColor
            let c2 = NSColor(
                calibratedHue: fmod(hue + 0.35, 1.0), saturation: 0.75, brightness: 0.30, alpha: 1.0
            ).cgColor
            if let grad = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
            }
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
            for stripe in stride(from: 0, to: w, by: 240) {
                ctx.fill(CGRect(x: stripe, y: 0, width: 48, height: h))
            }
            guard let img = ctx.makeImage(),
                let dest = CGImageDestinationCreateWithURL(fileURL as CFURL, "public.jpeg" as CFString, 1, nil)
            else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(
                dest, img, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}

func loadSaverView(bundlePath: String, frame: NSRect, isPreview: Bool) throws -> ScreenSaverView {
    guard let bundle = Bundle(path: bundlePath) else {
        throw NSError(
            domain: "TileShiftHost", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Bundle not found: \(bundlePath)"])
    }
    try bundle.loadAndReturnError()
    guard let cls = bundle.principalClass as? ScreenSaverView.Type else {
        throw NSError(
            domain: "TileShiftHost", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Principal class is not ScreenSaverView in \(bundlePath)"])
    }
    guard let view = cls.init(frame: frame, isPreview: isPreview) else {
        throw NSError(
            domain: "TileShiftHost", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Failed to initialize ScreenSaverView"])
    }
    return view
}

func renderLayerSnapshot(_ view: NSView, scale: CGFloat, to outputURL: URL) -> Bool {
    guard let layer = view.layer else { return false }
    let w = Int(ceil(view.bounds.width * scale))
    let h = Int(ceil(view.bounds.height * scale))
    guard w > 0, h > 0 else { return false }
    let cs = CGColorSpaceCreateDeviceRGB()
    guard
        let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { return false }

    ctx.scaleBy(x: scale, y: scale)
    layer.render(in: ctx)
    let data = NSMutableData()
    guard let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { return false }
    // Opt-in export. Never replace an existing file, even a symlink.
    let fd = open(outputURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return false }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        try file.write(contentsOf: data as Data)
        try file.close()
        return true
    } catch { return false }
}

enum HostError: String, Error {
    case input = "No readable image folder was provided."
    case empty = "No images decoded. Check the folder, its permissions, or the image data."
    case small = "A benchmark requires more photos than fit on one screen."
    case stalled = "The requested transition did not complete."
    case cleanup = "Stopped view retained image layers."
    case export = "Snapshot needs a new, writable PNG path."
    case metrics = "Could not read model or process metrics."
}

func runChecks(bundle: String, benchmark: Bool, directory: String?, snapshot: String?) throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("TileShift-" + UUID().uuidString)
    let folder: URL
    if let directory {
        guard !directory.isEmpty else { throw HostError.input }
        folder = URL(fileURLWithPath: directory, isDirectory: true)
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw HostError.input
        }
    } else {
        try fm.createDirectory(
            at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        folder = temp
    }
    defer { if directory == nil { try? fm.removeItem(at: temp) } }
    if directory == nil { try generateSynthetic(at: temp, large: benchmark) }
    setenv("TILESHIFT_PHOTO_DIR", folder.path, 1)
    setenv("TILESHIFT_TEST_MODE", "1", 1)
    let size =
        benchmark || snapshot != nil ? CGSize(width: 1920, height: 1080) : CGSize(width: 960, height: 540)
    let frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let view = try loadSaverView(bundlePath: bundle, frame: frame, isPreview: false)
    window.contentView?.addSubview(view)
    defer {
        if view.isAnimating { view.stopAnimation() }
        window.orderOut(nil)
    }
    func metric(_ key: String) -> Int {
        guard view.responds(to: NSSelectorFromString(key)) else { return -1 }
        return view.value(forKey: key) as? Int ?? -1
    }
    func wait(_ timeout: Double, until ready: () -> Bool) -> Bool {
        let end = CACurrentMediaTime() + timeout
        while !ready() && CACurrentMediaTime() < end { CFRunLoopRunInMode(.defaultMode, 0.015, false) }
        return ready()
    }
    let before = currentPhysFootprintMiB()
    let start = CACurrentMediaTime()
    view.startAnimation()
    guard
        wait(
            directory == nil ? 8 : 12,
            until: { metric("activeTileCount") > 0 || metric("showsEmptyState") == 1 }),
        metric("activeTileCount") > 0
    else { throw HostError.empty }
    let startup = CACurrentMediaTime() - start
    let total = metric("loadedPhotoCount")
    let active = metric("activeTileCount")
    guard total >= active, metric("imageBufferBytes") > 0 else { throw HostError.metrics }
    if let snapshot {
        let destination = URL(fileURLWithPath: snapshot)
        guard destination.pathExtension.lowercased() == "png",
            renderLayerSnapshot(view, scale: 2, to: destination)
        else { throw HostError.export }
    }
    let label =
        directory != nil
        ? "explicit input" : (benchmark ? "synthetic 6224×4672 JPEGs (including portrait)" : "synthetic test")
    print(
        "\(label) · \(total) files, \(active) initial tiles · \(Int(size.width))×\(Int(size.height)) pt at \(window.backingScaleFactor)×"
    )
    if benchmark {
        guard total > active else { throw HostError.small }
        print(String(format: "View start to first populated model (scan included) %.1f ms", startup * 1000))
        func sample(_ title: String) throws {
            let mem = currentPhysFootprintMiB()
            let storage = metric("imageBufferBytes")
            guard mem > 0, before > 0, storage >= 0 else { throw HostError.metrics }
            print(
                String(
                    format: "%@ · image buffers %.1f MiB · process footprint %.1f MiB (before start %.1f MiB)",
                    title, Double(storage) / 1_048_576, mem, before))
        }
        try sample("Loaded")
        for i in 1...3 {
            let n = metric("totalCompletedTransitions")
            view.perform(NSSelectorFromString("forceAdvanceTransitionForTesting"))
            guard wait(12, until: { metric("totalCompletedTransitions") > n }) else { throw HostError.stalled }
            try sample("After shift \(i)")
        }
        print("Manual shifts in a hidden host window. Samples are not peak memory or display FPS.")
    }
    view.stopAnimation()
    guard metric("imageBufferBytes") == 0, metric("activeTileCount") == 0 else { throw HostError.cleanup }
    print("Host check passed")
}

let app = NSApplication.shared
let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
let root =
    Bundle.main.bundleURL.pathExtension == "app"
    ? Bundle.main.builtInPlugInsURL! : executable.deletingLastPathComponent()
let bundle = root.appendingPathComponent("TileShift.saver").path
let args = Array(CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") })
let mode = args.first ?? "--preview"
if (mode == "--test" && args.count <= 3) || (mode == "--benchmark" && args.count <= 2) {
    app.setActivationPolicy(.prohibited)
    do {
        try runChecks(
            bundle: bundle, benchmark: mode == "--benchmark", directory: args.count > 1 ? args[1] : nil,
            snapshot: args.count > 2 ? args[2] : nil)
    } catch {
        fputs(((error as? HostError)?.rawValue ?? error.localizedDescription) + "\n", stderr)
        exit(1)
    }
} else if (mode == "--preview" && (args.count <= 1 || args == ["--preview", "tileshift"]))
    || mode == "--check-app"
{
    let testing = mode == "--check-app"
    let home: URL
    if testing {
        setenv("TILESHIFT_TEST_MODE", "1", 1)
        home = FileManager.default.temporaryDirectory.appendingPathComponent("studio-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    } else {
        home = PhotoLibrary.home
    }
    let assets =
        Bundle.main.bundleURL.pathExtension == "app"
        ? Bundle.main.resourceURL! : root.appendingPathComponent("Art")
    app.setActivationPolicy(testing ? .prohibited : .regular)
    let delegate = Studio(
        source: URL(fileURLWithPath: bundle), demo: assets.appendingPathComponent("Demo"), home: home,
        testing: testing)
    app.delegate = delegate
    let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.window === delegate.window, delegate.window.attachedSheet == nil,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return event }
        switch event.keyCode {
        case 49: delegate.togglePlay()
        case 124: delegate.nextPhoto()
        case 53 where delegate.immersive: delegate.toggleFull()
        default: return event
        }
        return nil
    }
    withExtendedLifetime(delegate) { app.run() }
    if let keys { NSEvent.removeMonitor(keys) }
} else {
    fputs("Usage: TileShiftHost [--preview | --test [dir [new.png]] | --benchmark [dir]]\n", stderr)
    exit(2)
}
