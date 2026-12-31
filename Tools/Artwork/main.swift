import CoreGraphics
import Foundation
import ImageIO

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let palettes: [[Int]] = [
    [0x306285, 0xf0b688, 0xffedbd, 0x7e8693, 0x47596e, 0x24384a, 0x112331],
    [0x78adba, 0xf6dfaa, 0xfff4db, 0x759c8b, 0x407671, 0x214f52, 0x163536],
    [0x643e68, 0xef8b6e, 0xffc987, 0xb35d64, 0x8a435c, 0x582f50, 0x321f36],
    [0x91b0b7, 0xf1e7cf, 0xfffee8, 0x97aabe, 0x688297, 0x365267, 0x172d43],
    [0x425869, 0xf4af79, 0xffedc5, 0xd7865d, 0xb4553b, 0x773930, 0x432629],
    [0x171c3c, 0x537e9d, 0xffeee2, 0x405e83, 0x254060, 0x1b2a4a, 0x0b132c],
    [0x4c7083, 0xf3d9ae, 0xfff9e4, 0x83997d, 0x62754e, 0x374e3f, 0x1d362e],
    [0x73739b, 0xf9b891, 0xfff7dd, 0x967a8e, 0x765673, 0x46385b, 0x272343],
]
func color(_ x: Int, _ a: Double = 1) -> CGColor {
    CGColor(
        red: Double(x >> 16) / 255, green: Double(x >> 8 & 255) / 255, blue: Double(x & 255) / 255, alpha: a)
}
func paint(_ index: Int) throws {
    let n = index % 8
    var p = palettes[n]
    if index >= 8 {
        p[0] = palettes[(n + 2) % 8][0]
        p[1] = palettes[(n + 3) % 8][1]
    }
    let (w, h) = (index % 5 == 1 ? (1050, 1400) : (1400, 1050))
    let cs = CGColorSpaceCreateDeviceRGB()
    let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let W = Double(w)
    let H = Double(h)
    c.drawLinearGradient(
        CGGradient(colorsSpace: cs, colors: [color(p[1]), color(p[0])] as CFArray, locations: nil)!,
        start: CGPoint(x: 0, y: 0.33 * H), end: CGPoint(x: 0, y: H), options: [.drawsBeforeStartLocation])
    var seed = UInt64(index + 29)
    func random() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 32) / 4294967296.0
    }
    let sx = (0.23 + random() * 0.54) * W
    let sy = (0.58 + random() * 0.16) * H
    let radius = (0.04 + 0.1 * random()) * min(W, H)
    c.setFillColor(color(p[2], 0.1))
    c.fillEllipse(
        in: CGRect(x: sx - 1.23 * radius, y: sy - 1.23 * radius, width: 2.46 * radius, height: 2.46 * radius))
    c.setFillColor(color(p[2]))
    c.fillEllipse(in: CGRect(x: sx - radius, y: sy - radius, width: 2 * radius, height: 2 * radius))
    if n == 5 {
        for _ in 0..<240 {
            c.setFillColor(color(0xffffff, 0.35 + random() * 0.6))
            let r = 1 + random() * 2
            c.fillEllipse(in: CGRect(x: W * random(), y: (0.53 + random() * 0.47) * H, width: r, height: r))
        }
    } else {
        c.setFillColor(color(0xfff3df, 0.19))
        for _ in 0..<17 {
            let wid = W * (0.04 + random() * 0.38)
            let rect = CGRect(
                x: W * random() - 0.18 * W, y: H * (0.46 + random() * 0.42), width: wid,
                height: 3 + random() * 8)
            c.fillEllipse(in: rect)
        }
    }
    for j in 0...3 {
        let phase = random() * 9.0
        let freq = 1.3 + random() * 1.4
        let base = 0.466 - 0.104 * Double(j)
        var trace = [CGPoint]()
        var wander = 0.0
        for x in stride(from: 0, through: w + 5, by: 4) {
            let x0 = Double(x) / W
            let shape = cos((x0 * freq + phase) * 3.14159) * 0.105 + cos((x0 * 9.5 + phase) * 2.4) * 0.023
            wander = 0.94 * wander + (random() - 0.5) * 0.016
            let y = (base + shape + wander) * H
            trace.append(CGPoint(x: Double(x), y: y))
        }
        c.beginPath()
        c.addLines(between: trace)
        c.addLine(to: CGPoint(x: w + 1, y: 0))
        c.addLine(to: .zero)
        c.closePath()
        c.setFillColor(color(p[3 + j]))
        c.fillPath()
        if j >= 2 && n % 3 != 1 {
            c.setFillColor(color(p[3 + j]))
            for point in trace where random() > 0.27 {
                let x = point.x
                let y = point.y - 4
                let length = (random() * random() * 0.12 + 0.012) * H
                c.beginPath()
                c.move(to: CGPoint(x: x - 0.18 * length, y: y))
                for step in 0..<14 {
                    let t = Double(step) / 14
                    c.addLine(
                        to: CGPoint(x: x - length * (1 - t) * (0.09 + random() * 0.16), y: y + t * length))
                }
                c.addLine(to: CGPoint(x: x, y: y + length))
                for step in (0..<14).reversed() {
                    let t = Double(step) / 14
                    c.addLine(
                        to: CGPoint(x: x + length * (1 - t) * (0.09 + random() * 0.15), y: y + t * length))
                }
                c.closePath()
                c.fillPath()
            }
        }
        if j == 1 && n % 3 == 1 {
            let sea = H * 0.285
            c.setFillColor(color(p[4]))
            c.fill(CGRect(x: 0, y: 0, width: W, height: sea))
            for _ in 0..<620 {
                let length = random() * W * 0.08
                let x = random() * W
                let y = random() * sea
                c.setFillColor(
                    color(p[2], abs(x - sx) < radius * (1 - y / sea + 0.12) ? 0.75 : random() * 0.21))
                c.fill(CGRect(x: x, y: y, width: length, height: 1 + random() * 3))
            }
            break
        }
    }
    let dir = output.appendingPathComponent("Demo")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(
        dir.appendingPathComponent(String(format: "scene%02d.jpg", index)) as CFURL, "public.jpeg" as CFString,
        1, nil)!
    CGImageDestinationAddImage(
        dest, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { exit(2) }
}
for i in 0..<14 { try autoreleasepool { try paint(i) } }

// An original icon and landscapes for offline demos. No input files.
let icons = output.appendingPathComponent("TileShift.iconset")
try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
func icon(_ size: Int, scale: Int) throws {
    let side = size * scale
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(side) / 1000, y: CGFloat(side) / 1000)
    func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> CGPath {
        CGPath(
            roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r,
            transform: nil)
    }
    func fill(_ path: CGPath, _ c: Int) {
        ctx.addPath(path)
        ctx.setFillColor(color(c))
        ctx.fillPath()
    }
    let edge = rounded(72, 72, 856, 856, 196)
    ctx.addPath(edge)
    ctx.clip()
    ctx.drawLinearGradient(
        CGGradient(colorsSpace: cs, colors: [color(0x142230), color(0x32485d)] as CFArray, locations: nil)!,
        start: CGPoint(x: 500, y: 80), end: CGPoint(x: 500, y: 928), options: [.drawsBeforeStartLocation])
    ctx.saveGState()
    for shape in [
        rounded(141, 520, 434, 338, 55), rounded(614, 520, 245, 338, 55), rounded(141, 142, 245, 339, 55),
        rounded(425, 142, 434, 339, 55),
    ] { ctx.addPath(shape) }
    ctx.clip()
    ctx.drawLinearGradient(
        CGGradient(colorsSpace: cs, colors: [color(0xfa8c62), color(0xffd08a)] as CFArray, locations: nil)!,
        start: CGPoint(x: 500, y: 870), end: CGPoint(x: 500, y: 415),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    fill(CGPath(ellipseIn: CGRect(x: 261, y: 601, width: 179, height: 179), transform: nil), 0xfff2c7)
    let ridge = CGMutablePath()
    ridge.move(to: CGPoint(x: 75, y: 327))
    ridge.addLine(to: CGPoint(x: 370, y: 570))
    ridge.addLine(to: CGPoint(x: 478, y: 536))
    ridge.addLine(to: CGPoint(x: 697, y: 739))
    ridge.addLine(to: CGPoint(x: 935, y: 510))
    ridge.addLine(to: CGPoint(x: 935, y: 76))
    ridge.addLine(to: CGPoint(x: 75, y: 76))
    ridge.closeSubpath()
    fill(ridge, 0x65ccbd)
    let hill = CGMutablePath()
    hill.move(to: CGPoint(x: 80, y: 415))
    hill.addCurve(
        to: CGPoint(x: 941, y: 424), control1: CGPoint(x: 465, y: 552), control2: CGPoint(x: 520, y: 182))
    hill.addLine(to: CGPoint(x: 940, y: 80))
    hill.addLine(to: CGPoint(x: 80, y: 80))
    hill.closeSubpath()
    fill(hill, 0x26838c)
    let wave = CGMutablePath()
    wave.move(to: CGPoint(x: 80, y: 160))
    wave.addCurve(
        to: CGPoint(x: 940, y: 232), control1: CGPoint(x: 555, y: 114), control2: CGPoint(x: 665, y: 460))
    wave.addLine(to: CGPoint(x: 940, y: 90))
    wave.addLine(to: CGPoint(x: 80, y: 90))
    wave.closeSubpath()
    fill(wave, 0x165468)
    ctx.restoreGState()
    let url = icons.appendingPathComponent("icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}
for size in [16, 32, 128, 256, 512] { for scale in 1...2 { try icon(size, scale: scale) } }
