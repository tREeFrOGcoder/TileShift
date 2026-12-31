import AppKit
import Darwin
import QuartzCore
import ScreenSaver

// Invoke only with an explicit folder. No screenshots or paths in the output.
func footprint() -> Double {
    var stats = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    let ok = withUnsafeMutablePointer(to: &stats) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard ok == KERN_SUCCESS else { exit(2) }
    return Double(stats.phys_footprint) / 1_048_576
}
func cpu() -> Double {
    var time = timespec()
    guard clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time) == 0 else { exit(3) }
    return Double(time.tv_sec) + Double(time.tv_nsec) * 1e-9
}
func tick(_ n: Double) { CFRunLoopRunInMode(.defaultMode, n, false) }
let args = CommandLine.arguments
guard args.count >= 3, !args[2].isEmpty else { exit(4) }
setenv("TILESHIFT_TEST_MODE", "1", 1)
setenv("TILESHIFT_PHOTO_DIR", args[2], 1)
let duration = max(12, Double(args.dropFirst(3).first ?? "42") ?? 42)
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let bundle = Bundle(url: URL(fileURLWithPath: args[1]).standardizedFileURL)!
try bundle.loadAndReturnError()
let cls = bundle.principalClass as! ScreenSaverView.Type
var windows = [NSWindow]()
var views = [ScreenSaverView]()
for size in [CGSize(width: 1920, height: 1080), CGSize(width: 1728, height: 1117)] {
    let rect = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    let view = cls.init(frame: rect, isPreview: false)!
    window.contentView?.addSubview(view)
    windows.append(window)
    views.append(view)
}
func metric(_ key: String) -> [Int] { views.map { $0.value(forKey: key) as? Int ?? -1 } }
let before = footprint()
let initial = cpu()
let start = CACurrentMediaTime()
views.forEach { $0.startAnimation() }
while metric("activeTileCount").contains(where: { $0 < 1 }) && CACurrentMediaTime() - start < 25 { tick(0.02) }
let ready = CACurrentMediaTime()
let warmCPU = cpu()
guard metric("activeTileCount").allSatisfy({ $0 > 0 }) else {
    print("No first frame")
    exit(5)
}
print(
    "loaded", metric("loadedPhotoCount"), "scale", windows.map { $0.backingScaleFactor }, "tiles",
    metric("activeTileCount"))
print(String(format: "base %.1f MiB ready %.3f s startup CPU %.3f s", before, ready - start, warmCPU - initial))
var footprints = [Double]()
var buffers = [Double]()
var idle = 0.0
var shifts = [0, 0]
repeat {
    let elapsed = CACurrentMediaTime() - ready
    let mem = footprint()
    let bitmap = Double(metric("imageBufferBytes").reduce(0, +)) / 1_048_576
    footprints.append(mem)
    buffers.append(bitmap)
    if elapsed < 3.1 { idle = (cpu() - warmCPU) / max(0.001, elapsed) * 100 }
    if shifts != metric("totalCompletedTransitions") {
        shifts = metric("totalCompletedTransitions")
        print("t", Int(elapsed), "shifts", shifts, "footprint", Int(mem), "image", Int(bitmap))
    }
    tick(0.20)
} while CACurrentMediaTime() - ready < duration
let elapsed = CACurrentMediaTime() - ready
let cpuPercent = (cpu() - warmCPU) / elapsed * 100
views.forEach { $0.stopAnimation() }
tick(1.0)
print(
    String(
        format:
            "%.1f s auto CPU %.2f%% first 3s %.2f%% footprint median %.1f sampled max %.1f MiB image median %.1f max %.1f MiB after stop %.1f MiB",
        elapsed, cpuPercent, idle, footprints.sorted()[footprints.count / 2], footprints.max()!,
        buffers.sorted()[buffers.count / 2], buffers.max()!, footprint()))
print("completed", shifts, "remaining buffers", metric("imageBufferBytes"))
guard shifts.min()! >= 1, metric("imageBufferBytes") == [0, 0] else { exit(6) }
