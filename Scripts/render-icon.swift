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

// Plain black: the icon is the split itself, a browser half and a
// terminal half, with only the two glyphs in color.
func drawTile(_ context: CGContext) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * context.ctm.a), blur: 22 * context.ctm.a,
                      color: color(0x000000, alpha: 0.35))
    context.setFillColor(color(0x000000))
    context.addPath(tile(inset: 0))
    context.fillPath()
    context.restoreGState()

    // A faint rim so the icon doesn't disappear on a dark Dock.
    context.saveGState()
    context.addPath(tile(inset: 0))
    context.clip()
    context.setStrokeColor(color(0xffffff, alpha: 0.14))
    context.setLineWidth(4)
    context.addPath(tile(inset: 3))
    context.strokePath()
    context.restoreGState()
}

func drawMark(_ context: CGContext, pixels: Int) {
    let small = pixels <= 32

    // The pane divider.
    context.setStrokeColor(color(0xffffff, alpha: small ? 0.35 : 0.22))
    context.setLineWidth(small ? 22 : 8)
    context.setLineCap(.round)
    context.move(to: CGPoint(x: 512, y: small ? 250 : 270))
    context.addLine(to: CGPoint(x: 512, y: small ? 774 : 754))
    context.strokePath()

    // Browser half: a globe.
    let globe = CGPoint(x: small ? 312 : 312, y: 512)
    let globeRadius: CGFloat = small ? 132 : 116
    context.saveGState()
    context.setStrokeColor(color(0x6f8bff))
    context.setLineWidth(pixels == 16 ? 60 : small ? 44 : 26)
    context.strokeEllipse(in: CGRect(x: globe.x - globeRadius, y: globe.y - globeRadius,
                                     width: globeRadius * 2, height: globeRadius * 2))
    if pixels > 16 {
        context.setLineWidth(small ? 34 : 20)
        context.strokeEllipse(in: CGRect(x: globe.x - globeRadius * 0.45, y: globe.y - globeRadius,
                                         width: globeRadius * 0.9, height: globeRadius * 2))
        context.move(to: CGPoint(x: globe.x - globeRadius, y: globe.y))
        context.addLine(to: CGPoint(x: globe.x + globeRadius, y: globe.y))
        context.strokePath()
    }
    context.restoreGState()

    // Terminal half: a prompt.
    context.saveGState()
    let arm: CGFloat = small ? 84 : 70
    let start: CGFloat = small ? 608 : 618
    context.setStrokeColor(color(0x6ff5c2))
    context.setLineWidth(pixels == 16 ? 64 : small ? 50 : 36)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: start, y: 512 - arm))
    context.addLine(to: CGPoint(x: start + arm, y: 512))
    context.addLine(to: CGPoint(x: start, y: 512 + arm))
    context.strokePath()
    if pixels > 16 {
        context.setStrokeColor(color(0xf4f6ff))
        context.move(to: CGPoint(x: start + arm + (small ? 48 : 40), y: 512 + arm))
        context.addLine(to: CGPoint(x: start + arm + (small ? 104 : 96), y: 512 + arm))
        context.strokePath()
    }
    context.restoreGState()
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
