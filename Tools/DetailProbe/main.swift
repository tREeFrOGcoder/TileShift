import CoreGraphics
import Foundation
import ImageIO

// Capture the central 448 x 300 pixels of two renderings of the same tile.
// The left side deliberately limits resolution. It does not emulate any other product.
func measure(source: URL, destination: URL) throws {
    guard
        let photo = PhotoScanner.inspectHeader(
            at: source, options: [kCGImageSourceShouldCache: false] as CFDictionary),
        let context = CGContext(
            data: nil, width: 900, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let pipeline = ImagePipeline()
    let bounds = CGSize(width: 1920, height: 1440)
    print("Source", photo.pixelWidth, "×", photo.pixelHeight)
    context.interpolationQuality = .medium
    for (i, width) in [256, 1920].enumerated() {
        let request = TileDecodeRequest(
            photo: photo, targetPixelSize: CGSize(width: width, height: width * 3 / 4),
            screenMaxDimension: 3840, enableFaceFraming: false)
        guard let tile = pipeline.decodeSync(request) else { throw CocoaError(.fileReadCorruptFile) }
        let image = tile.image
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let scale = max(bounds.width / w, bounds.height / h)
        let roi = CGRect(x: i * 452, y: 0, width: 448, height: 300)
        context.saveGState()
        context.clip(to: roi)
        context.draw(
            image,
            in: CGRect(
                x: roi.midX - w * scale / 2, y: roi.midY - h * scale / 2,
                width: w * scale, height: h * scale))
        context.restoreGState()
        print(
            i == 0 ? "Low-resolution control" : "Tile-sized request", image.width, "×", image.height,
            "buffer", tile.estimatedBytes, "bytes")
    }
    let data = NSMutableData()
    guard let result = context.makeImage(),
        let output = CGImageDestinationCreateWithData(
            data, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(output, result, nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    try (data as Data).write(to: destination, options: .withoutOverwriting)
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: DetailProbe original.jpg new-comparison.png\n", stderr)
    exit(2)
}
do {
    try measure(
        source: URL(fileURLWithPath: CommandLine.arguments[1]),
        destination: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    fputs("Could not decode the input or write a new image.\n", stderr)
    exit(1)
}
