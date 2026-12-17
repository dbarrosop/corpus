#!/usr/bin/env swift
// Run from the repository root with: swift Scripts/render-icon.swift
import AppKit

let root = URL(fileURLWithPath: "Corpus/Assets.xcassets", isDirectory: true)
let output = root.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
        CGFloat(hex & 255) / 255, alpha
    ])!
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}

// Continuous corners, with a transparent macOS icon margin.
func tile(inset: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let low = 100 + inset, high = 1024 - low
    let radius = 272 - inset, control = radius * 0.79
    path.move(to: CGPoint(x: low + radius, y: low))
    path.addLine(to: CGPoint(x: high - radius, y: low))
    path.addCurve(to: CGPoint(x: high, y: low + radius),
                  control1: CGPoint(x: high - radius + control, y: low), control2: CGPoint(x: high, y: low + radius - control))
    path.addLine(to: CGPoint(x: high, y: high - radius))
    path.addCurve(to: CGPoint(x: high - radius, y: high),
                  control1: CGPoint(x: high, y: high - radius + control), control2: CGPoint(x: high - radius + control, y: high))
    path.addLine(to: CGPoint(x: low + radius, y: high))
    path.addCurve(to: CGPoint(x: low, y: high - radius),
                  control1: CGPoint(x: low + radius - control, y: high), control2: CGPoint(x: low, y: high - radius + control))
    path.addLine(to: CGPoint(x: low, y: low + radius))
    path.addCurve(to: CGPoint(x: low + radius, y: low),
                  control1: CGPoint(x: low, y: low + radius - control), control2: CGPoint(x: low + radius - control, y: low))
    path.closeSubpath()
    return path
}

func drawTile(_ context: CGContext) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * context.ctm.a), blur: 20 * context.ctm.a, color: color(0x00150f, alpha: 0.32))
    context.setFillColor(color(0x041a14))
    context.addPath(tile(inset: 0))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile(inset: 0))
    context.clip()
    context.drawLinearGradient(gradient([color(0x103f31), color(0x07271e), color(0x031712)]),
                         start: CGPoint(x: 380, y: 100), end: CGPoint(x: 640, y: 924),
                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.setStrokeColor(color(0x87ffcc, alpha: 0.18))
    context.setLineWidth(4)
    context.addPath(tile(inset: 3))
    context.strokePath()
    context.restoreGState()
}

// A wide, squared-off C with cut corners, like a bitmap console glyph.
func letter() -> CGPath {
    let points: [(CGFloat, CGFloat)] = [
        (776,397), (669,397), (669,361), (617,309), (411,309), (336,384),
        (336,640), (411,715), (617,715), (669,663), (669,627), (776,627),
        (776,714), (662,828), (361,828), (224,691), (224,333), (361,196),
        (662,196), (776,310)
    ]
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 776, y: 356))
    for (index, point) in points.enumerated() {
        let next = points[(index + 1) % points.count]
        path.addArc(tangent1End: CGPoint(x: point.0, y: point.1),
                    tangent2End: CGPoint(x: next.0, y: next.1), radius: [0,1,10,11].contains(index) ? 8 : 26)
    }
    path.closeSubpath()
    return path
}

func drawMark(_ context: CGContext, pixels: Int) {
    let small = pixels <= 32
    context.saveGState()
    context.setShadow(offset: .zero, blur: 34 * context.ctm.a, color: color(0x32fc94, alpha: 0.24))
    context.setFillColor(color(0x22ed80))
    context.addPath(letter())
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(letter())
    context.clip()
    context.drawLinearGradient(gradient([color(0x74ffbd), color(0x3dff91), color(0x17d776)]),
                         start: CGPoint(x: 450, y: 194), end: CGPoint(x: 450, y: 830), options: [])
    context.restoreGState()

    // The globe is tilted on its axis. Remove the finer parallels at Dock sizes.
    context.saveGState()
    context.translateBy(x: 522, y: 512)
    context.rotate(by: -CGFloat.pi / 8)
    let radius: CGFloat = 136
    context.setStrokeColor(color(0xf4fff9))
    context.setLineWidth(pixels == 16 ? 47 : small ? 33 : 25)
    context.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
    context.setLineWidth(pixels == 16 ? 36 : small ? 25 : 18)
    if pixels == 16 {
        context.move(to: CGPoint(x: 0, y: -radius))
        context.addLine(to: CGPoint(x: 0, y: radius))
    } else {
        context.addEllipse(in: CGRect(x: -radius * 0.43, y: -radius, width: radius * 0.86, height: radius * 2))
    }
    context.move(to: CGPoint(x: -radius, y: 0))
    context.addLine(to: CGPoint(x: radius, y: 0))
    if !small {
        for sign: CGFloat in [-1, 1] {
            context.move(to: CGPoint(x: -111, y: sign * 81))
            context.addQuadCurve(to: CGPoint(x: 111, y: sign * 81), control: CGPoint(x: 0, y: sign * 54))
        }
    }
    context.strokePath()
    context.restoreGState()

    // A shell prompt in the counter opening, simplified at small sizes.
    guard pixels > 16 else { return }
    if small { context.translateBy(x: 24, y: 0) }
    context.setLineWidth(small ? 50 : 36)
    context.setLineJoin(.round)
    context.setStrokeColor(color(0x45ff97))
    context.move(to: CGPoint(x: 708, y: 453))
    context.addLine(to: CGPoint(x: 767, y: 512))
    context.addLine(to: CGPoint(x: 708, y: 571))
    context.strokePath()
    if !small {
        context.setFillColor(color(0xf4fff9))
        context.fill(CGRect(x: 776, y: 551, width: 64, height: 30))
    }
}

func image(pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)
    drawTile(context)
    drawMark(context, pixels: pixels)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let info: [String: Any] = ["version": 1, "author": "xcode"]
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let dimensions = "\(size)x\(size)"
        let file = "icon_\(dimensions)\(scale == 1 ? "" : "@2x").png"
        try image(pixels: size * scale).write(to: output.appendingPathComponent(file))
        images.append(["size": dimensions, "scale": "\(scale)x", "idiom": "mac", "filename": file])
    }
}
for (folder, contents) in [(root, ["info": info]), (output, ["images": images, "info": info])] {
    let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    try (json + Data([10])).write(to: folder.appendingPathComponent("Contents.json"))
}
