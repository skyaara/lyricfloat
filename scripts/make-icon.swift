// Draws the LyricFloat app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
import AppKit

// A copy of MicMark.draw in Sources/LyricFloat/MicMark.swift: the mark in a 24×24 box, y down.
func drawMic(_ ctx: CGContext, color: CGColor, cableAlpha: CGFloat, cableWidth: CGFloat) {
    let cable = CGMutablePath()
    cable.move(to: CGPoint(x: 4.85, y: 20.1))
    cable.addCurve(to: CGPoint(x: 11.2, y: 21.8), control1: CGPoint(x: 5.2, y: 22.7), control2: CGPoint(x: 8.6, y: 23.4))
    cable.addCurve(to: CGPoint(x: 17.6, y: 21.7), control1: CGPoint(x: 13.4, y: 20.4), control2: CGPoint(x: 15.6, y: 20.3))
    ctx.saveGState()
    ctx.setStrokeColor(color.copy(alpha: color.alpha * cableAlpha) ?? color)
    ctx.setLineWidth(cableWidth)
    ctx.setLineCap(.round)
    ctx.addPath(cable)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.saveGState()
    let clip = CGMutablePath()
    clip.addRect(CGRect(x: -50, y: -50, width: 124, height: 124))
    clip.addLines(between: [CGPoint(x: -10, y: -11.21), CGPoint(x: 40, y: 38.79), CGPoint(x: 40, y: 36.81), CGPoint(x: -10, y: -13.19)])
    clip.closeSubpath()
    ctx.addPath(clip)
    ctx.clip(using: .evenOdd)
    ctx.setFillColor(color)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.fillEllipse(in: CGRect(x: 10, y: 3, width: 11, height: 11))
    let handle = CGMutablePath()
    handle.addLines(between: [CGPoint(x: 10.83, y: 10.2), CGPoint(x: 4.04, y: 18.26), CGPoint(x: 5.74, y: 19.96), CGPoint(x: 13.8, y: 13.17)])
    handle.closeSubpath()
    ctx.addPath(handle)
    ctx.fillPath()
    ctx.fillEllipse(in: CGRect(x: 4.89 - 1.2, y: 19.11 - 1.2, width: 2.4, height: 2.4))
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824pt squircle centred in 1024.
    let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let path = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 28 * s,
                  color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); path.fill()
    ctx.restoreGState()

    ctx.saveGState()
    path.addClip()
    // A warm tile, marigold to rose to plum, the colours of the demo cover and the website's favicon.
    let tile = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(srgbRed: 0.957, green: 0.694, blue: 0.290, alpha: 1),
        CGColor(srgbRed: 0.878, green: 0.278, blue: 0.373, alpha: 1),
        CGColor(srgbRed: 0.478, green: 0.141, blue: 0.400, alpha: 1)] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(tile, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    // The mark in white, placed as on the favicon (a 32-unit tile, the mic at 4.4, 3.6 and 1.02×).
    let k = body.width / 32
    ctx.translateBy(x: body.minX, y: body.maxY)
    ctx.scaleBy(x: k, y: -k)
    ctx.translateBy(x: 4.4, y: 3.6)
    ctx.scaleBy(x: 1.02, y: 1.02)
    ctx.setShadow(offset: CGSize(width: 0, height: 0.35), blur: 1.1, color: CGColor(gray: 0, alpha: 0.18))
    drawMic(ctx, color: CGColor(gray: 1, alpha: 1), cableAlpha: 0.7, cableWidth: 1.1)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let set = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! draw(1024).write(to: root.appendingPathComponent("build/AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print("wrote Resources/AppIcon.icns")
