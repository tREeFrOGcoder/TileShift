import CoreGraphics
import Foundation
import ImageIO

let fm = FileManager.default
let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
    "TileShift-check-" + UUID().uuidString)
func check(_ result: Bool, _ title: String) {
    if !result {
        print("FAIL", title)
        exit(1)
    }
}
if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--reopen" {
    let library = PhotoLibrary(pictures: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
    let config = TileShiftConfig(library: library)
    let folder = config.resolvePhotoDirectory()
    check(config.quality == .economy && config.holdDuration == 12, "fresh process settings")
    check(
        folder.url.lastPathComponent == CommandLine.arguments[3]
            && PhotoScanner.scanDirectory(folder.url).count == 1, "fresh process album")
    folder.stopAccess()
    print("New process reopened saved album and settings")
    exit(0)
}
func verify() throws {
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let pictures = root.appendingPathComponent("Pictures")
    let store = PhotoLibrary(pictures: pictures)
    let folder = root.appendingPathComponent("Input")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let ctx = CGContext(
        data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 2400,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let source = folder.appendingPathComponent("private-name.png")
    let dest = CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    check(CGImageDestinationFinalize(dest), "fixture")
    try fm.createSymbolicLink(at: folder.appendingPathComponent("escape.png"), withDestinationURL: source)
    let files = PhotoScanner.scanDirectory(folder)
    check(files.count == 1 && !fm.fileExists(atPath: store.activeURL.path), "read only until apply")
    try fm.createDirectory(at: store.defaultFolder, withIntermediateDirectories: true)
    try fm.copyItem(at: source, to: store.defaultFolder.appendingPathComponent("unselected.png"))
    let freshSession = TileShiftConfig(library: store)
    check(
        PhotoScanner.scanDirectory(freshSession.resolvePhotoDirectory().url).isEmpty,
        "never show a pre-existing directory before explicit selection")
    var cancel = false
    do {
        _ = try store.importSet(
            name: "Discard", photos: files, cancelled: { cancel }, progress: { _ in cancel = true })
        check(false, "import ignored cancellation")
    } catch LibraryError.cancelled {}
    check(store.sets().isEmpty, "cancelled import appeared in library")
    let album = try store.importSet(name: "Test", photos: files)
    check(store.sets().count == 1, "one new set")
    check(!fm.fileExists(atPath: store.activeURL.path), "import shouldn't apply")
    let imported = try store.folder(album.id)
    let copies = PhotoScanner.scanDirectory(imported)
    check(
        copies.count == 1 && copies[0].url.lastPathComponent != source.lastPathComponent, "no source filenames")
    let original = try Data(contentsOf: source)
    let copy = try Data(contentsOf: copies[0].url)
    check(original == copy, "identical bytes")
    var profile = PlaybackProfile()
    profile.setID = album.id
    profile.hold = 12
    profile.quality = .economy
    try store.apply(profile)
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--reopen", pictures.path, album.id]
    try process.run()
    process.waitUntilExit()
    check(process.terminationStatus == 0, "fresh process")
    let fresh = PhotoLibrary(pictures: pictures)
    let restored = try fresh.load()
    check(restored == profile, "profile restart")
    let config = TileShiftConfig(library: fresh)
    config.refresh()
    let opened = config.resolvePhotoDirectory()
    check(
        opened.url.standardizedFileURL == imported.standardizedFileURL && config.holdDuration == 12
            && config.quality == .economy, "saver picks up app profile")
    opened.stopAccess()
    let attrs = try fm.attributesOfItem(atPath: store.activeURL.path)
    check(attrs[.posixPermissions] as? Int == 0o600, "profile permissions")
    let raw = try String(contentsOf: store.activeURL, encoding: .utf8)
    check(!raw.contains(root.path) && !raw.contains("private-name"), "no personal paths in shared settings")
    do {
        try store.ensureRemovable(album.id)
        check(false, "active set removable")
    } catch {}
    let before = try Data(contentsOf: store.activeURL)
    var bad = profile
    bad.setID = "../Input"
    do {
        try store.apply(bad)
        check(false, "path traversal")
    } catch {}
    bad = profile
    bad.hold = -1
    do {
        try store.apply(bad)
        check(false, "negative timing")
    } catch {}
    let unchanged = try Data(contentsOf: store.activeURL)
    check(before == unchanged, "failed apply changed selected album")
    try fm.moveItem(at: imported, to: root.appendingPathComponent("offline"))
    try fm.createSymbolicLink(at: imported, withDestinationURL: folder)
    config.refresh()
    let missing = config.resolvePhotoDirectory()
    check(
        PhotoScanner.scanDirectory(missing.url).isEmpty && missing.url != store.defaultFolder,
        "unavailable album fallback")
    missing.stopAccess()
    try Data("invalid".utf8).write(to: store.activeURL)
    config.refresh()
    let corrupt = config.resolvePhotoDirectory()
    check(
        PhotoScanner.scanDirectory(corrupt.url).isEmpty && corrupt.url != store.defaultFolder,
        "corrupt profile must fail closed")
    check(fm.fileExists(atPath: source.path), "original removed")
    try fm.removeItem(at: store.activeURL)
    let parent = root.appendingPathComponent("Photos with spaces")
    let inner = parent.appendingPathComponent("旅行/2026")
    try fm.createDirectory(at: inner, withIntermediateDirectories: true)
    let image = inner.appendingPathComponent("nested.png")
    try fm.copyItem(at: source, to: image)
    try fm.createSymbolicLink(
        at: inner.appendingPathComponent("outside"), withDestinationURL: store.defaultFolder)
    try fm.copyItem(at: source, to: inner.appendingPathComponent(".hidden.png"))
    let link = try store.linkFolder(parent)
    let again = try store.linkFolder(parent)
    check(
        link.isLink && again.id == link.id && store.sets().filter { $0.isLink }.count == 1,
        "duplicate reference or wrong type")
    check(!fm.fileExists(atPath: store.activeURL.path), "linking is not Apply")
    let ref = try store.folder(link.id)
    let linkedItems = PhotoScanner.scanDirectory(ref)
    check(
        ref.resolvingSymlinksInPath().path == parent.resolvingSymlinksInPath().path && linkedItems.count == 1
            && linkedItems.first?.url.resolvingSymlinksInPath().path == image.resolvingSymlinksInPath().path,
        "link reads nested originals only")
    check(
        !fm.fileExists(atPath: store.albums.appendingPathComponent(link.id).path),
        "link created a snapshot")
    profile.setID = link.id
    try store.apply(profile)
    let restart = Process()
    restart.executableURL = Bundle.main.executableURL
    restart.arguments = ["--reopen", pictures.path, parent.lastPathComponent]
    try restart.run()
    restart.waitUntilExit()
    check(restart.terminationStatus == 0, "reopen a reference")
    let saved = try String(contentsOf: store.activeURL, encoding: .utf8)
    check(!saved.contains(parent.path), "reference leaked into playback profile")
    do {
        try store.trash(link.id)
        check(false, "removed active reference")
    } catch LibraryError.active {}
    let next = inner.appendingPathComponent("added.png")
    try fm.copyItem(at: source, to: next)
    config.refresh()
    check(config.linkedID == link.id, "saver should offer host authorization")
    try config.validateLinkedFolder(parent)
    do {
        try config.validateLinkedFolder(store.defaultFolder)
        check(false, "authorized a different folder")
    } catch {}
    let frozen = config.folderResolver()
    check(PhotoScanner.scanDirectory(config.resolvePhotoDirectory().url).count == 2, "new file not seen")
    check(PhotoScanner.scanDirectory(ref, firstOnly: true).count == 1, "probe scanned past first photo")
    check(PhotoScanner.scanDirectory(ref, cancelled: { true }).isEmpty, "cancellation ignored")
    try fm.removeItem(at: next)
    check(PhotoScanner.scanDirectory(config.resolvePhotoDirectory().url).count == 1, "deletion not seen")
    let offline = root.appendingPathComponent("detached")
    try fm.moveItem(at: parent, to: offline)
    try fm.createDirectory(at: parent, withIntermediateDirectories: false)
    try fm.copyItem(at: source, to: parent.appendingPathComponent("unrelated.png"))
    check(PhotoScanner.scanDirectory(config.resolvePhotoDirectory().url).isEmpty, "read a replaced folder")
    try fm.removeItem(at: parent)
    try fm.createSymbolicLink(at: parent, withDestinationURL: offline)
    check(PhotoScanner.scanDirectory(config.resolvePhotoDirectory().url).isEmpty, "followed replacement link")
    try fm.removeItem(at: parent)
    try fm.moveItem(at: offline, to: parent)
    profile.setID = "default"
    try store.apply(profile)
    config.refresh()
    check(config.resolvePhotoDirectory().url.path == store.defaultFolder.path, "legacy selection lost")
    check(config.linkedID == nil && frozen().url.path == ref.path, "request changed source after refresh")
    try store.trash(link.id)
    let after = try Data(contentsOf: image)
    check(!store.sets().contains { $0.id == link.id } && after == original, "unlink modified originals")
    print("Direct source, nested changes, removal, recovery and explicit selection passed")
    print("Library import, restart, isolation, settings and failure checks passed")
}
do { try verify() } catch {
    print("Library operation failed", error)
    exit(1)
}
