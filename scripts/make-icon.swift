// Draws the LyricFloat app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
import AppKit

// A copy of BubbleMark.drawOnIconGrid in Sources/LyricFloat/BubbleMark.swift: a speech bubble with a
// note cut out, on the 1024-unit icon grid, y down.
func drawMark(_ ctx: CGContext, color: CGColor) {
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(color)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 222, y: 250, width: 580, height: 440),
                       cornerWidth: 150, cornerHeight: 150, transform: nil))
    ctx.fillPath()   // filled apart from the tail, so where they overlap stays filled
    let tail = CGMutablePath()
    tail.addLines(between: [CGPoint(x: 318, y: 640), CGPoint(x: 282, y: 806), CGPoint(x: 470, y: 676)])
    tail.closeSubpath()
    ctx.addPath(tail)
    ctx.fillPath()

    // The note, a slanted quaver, centred in the bubble.
    ctx.setBlendMode(.destinationOut)
    // Centred by its outline: slanting moves the note's box, so it sits at (520, 459), not the bubble's (512, 470).
    ctx.translateBy(x: 520, y: 459)
    ctx.scaleBy(x: 0.56, y: 0.56)
    // Slanted 16° like italic, to match the script wordmark (same as skewX(-16) in the website's logo.svg).
    ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: tan(-16 * .pi / 180), d: 1, tx: 0, ty: 0))
    ctx.translateBy(x: -513, y: -489)
    ctx.saveGState()
    ctx.translateBy(x: 440, y: 640)
    ctx.rotate(by: -24 * .pi / 180)
    ctx.fillEllipse(in: CGRect(x: -118, y: -88, width: 236, height: 176))
    ctx.restoreGState()
    let stem = CGMutablePath()
    stem.move(to: CGPoint(x: 510, y: 262))
    stem.addQuadCurve(to: CGPoint(x: 522, y: 250), control: CGPoint(x: 510, y: 250))
    stem.addLine(to: CGPoint(x: 548, y: 250))
    stem.addQuadCurve(to: CGPoint(x: 560, y: 262), control: CGPoint(x: 558, y: 250))
    stem.addCurve(to: CGPoint(x: 712, y: 486), control1: CGPoint(x: 568, y: 336), control2: CGPoint(x: 704, y: 368))
    stem.addCurve(to: CGPoint(x: 664, y: 616), control1: CGPoint(x: 716, y: 544), control2: CGPoint(x: 694, y: 588))
    stem.addCurve(to: CGPoint(x: 560, y: 444), control1: CGPoint(x: 678, y: 548), control2: CGPoint(x: 650, y: 470))
    stem.addLine(to: CGPoint(x: 560, y: 630))
    stem.addLine(to: CGPoint(x: 510, y: 630))
    stem.closeSubpath()
    ctx.addPath(stem)
    ctx.fillPath()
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
    // A graphite tile, lighter at the top, with a soft sheen across the upper half.
    let tile = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(srgbRed: 0.235, green: 0.235, blue: 0.259, alpha: 1),
        CGColor(srgbRed: 0.051, green: 0.051, blue: 0.063, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(tile, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(gray: 1, alpha: 0.10), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.midY), options: [])
    // The mark in white, on the icon grid (y down), with a soft shadow beneath; the note shows the tile.
    ctx.translateBy(x: 0, y: CGFloat(px))
    ctx.scaleBy(x: s, y: -s)
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 30 * s, color: CGColor(gray: 0, alpha: 0.45))
    drawMark(ctx, color: CGColor(gray: 1, alpha: 1))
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
