import CoreGraphics
import Foundation
import ImageIO

var errors = [String]()
func check(_ ok: Bool, _ label: String) { if !ok { errors.append(label) } }
func checkServices() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let missing = root.appendingPathComponent("offline")
    setenv("TILESHIFT_PHOTO_DIR", missing.path, 1)
    let resolved = TileShiftConfig().resolvePhotoDirectory()
    check(resolved.url.lastPathComponent == "offline", "invalid override switched to another folder")
    resolved.stopAccess()
    let source = root.appendingPathComponent("source.png")
    let ctx = CGContext(
        data: nil, width: 1200, height: 900, bitsPerComponent: 8, bytesPerRow: 4800,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let dest = CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    check(CGImageDestinationFinalize(dest), "fixture failed")
    try fm.createDirectory(at: missing, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: missing.appendingPathComponent("outside.png"), withDestinationURL: source)
    check(PhotoScanner.scanDirectory(missing).isEmpty, "followed link to outside photo")
    let items = PhotoScanner.scanDirectory(root)
    check(items.count == 1, "symlink counted as another image")
    guard let first = items.first else { return }
    let deck = PhotoDeck(items: [first], shuffle: false)
    check(deck.peekSequential(count: 4, excluding: []).count == 1, "repeated only photo")
    let pipe = ImagePipeline(maxConcurrency: 1)
    let request = TileDecodeRequest(
        photo: first, targetPixelSize: CGSize(width: 600, height: 450), screenMaxDimension: 1920,
        enableFaceFraming: false)
    // Simulate a file being replaced between header scan and decode.
    let moved = root.appendingPathComponent("moved.png")
    try fm.moveItem(at: source, to: moved)
    try fm.createSymbolicLink(at: source, withDestinationURL: moved)
    check(pipe.decodeSync(request) == nil, "decoded a symlink after scan")
    try fm.removeItem(at: source)
    try fm.moveItem(at: moved, to: source)
    let portrait = missing.appendingPathComponent("exif.jpg")
    let out = CGImageDestinationCreateWithURL(portrait as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, ctx.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
    check(CGImageDestinationFinalize(out), "EXIF fixture")
    if let photo = PhotoScanner.scanDirectory(missing).first {
        check(photo.pixelWidth == 900 && photo.pixelHeight == 1200, "EXIF header size")
        let rotate = TileDecodeRequest(
            photo: photo, targetPixelSize: CGSize(width: 225, height: 300),
            screenMaxDimension: 1920, enableFaceFraming: false)
        let image = pipe.decodeSync(rotate)?.image
        check(image?.width == 225 && image?.height == 300, "EXIF rotation during thumbnail decode")
    } else {
        check(false, "missing EXIF image")
    }
    var done = 0
    for _ in 0..<3 {
        pipe.decodeBatch(Array(repeating: request, count: 18)) { _ in done += 1 }
        pipe.cancelAll()
    }
    let end = Date().addingTimeInterval(3)
    while done < 3 && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    check(done == 3, "cancelled batches failed to complete")
    let crop = ImagePipeline.aspectFillContentsRect(
        imageSize: CGSize(width: 1600, height: 900), slotSize: CGSize(width: 900, height: 900),
        normalizedFocusTopLeft: CGPoint(x: 0, y: 0))
    check(crop.origin.x == 0 && abs(crop.width - 0.5625) < 0.001, "portrait focal crop")
}
try checkServices()
print("Services", errors.isEmpty ? "passed" : errors.joined(separator: ", "))
exit(errors.isEmpty ? 0 : 1)
