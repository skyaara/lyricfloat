import AppKit

/// The LyricFloat mark: a handheld karaoke microphone, tilted as if in use, with a light cable
/// trailing below. The same shape as website/media/logo.svg; scripts/make-icon.swift carries a copy.
enum MicMark {
    /// Draws the mark in a 24×24 box with y pointing down.
    static func draw(_ ctx: CGContext, color: CGColor, cableAlpha: CGFloat, cableWidth: CGFloat) {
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

        // Head and handle, with a band cut across the head where the grille meets the collar.
        ctx.saveGState()
        let clip = CGMutablePath()
        clip.addRect(CGRect(x: -50, y: -50, width: 124, height: 124))
        clip.addLines(between: [CGPoint(x: -10, y: -11.21), CGPoint(x: 40, y: 38.79),
                                CGPoint(x: 40, y: 36.81), CGPoint(x: -10, y: -13.19)])
        clip.closeSubpath()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: 10, y: 3, width: 11, height: 11))
        let handle = CGMutablePath()
        handle.addLines(between: [CGPoint(x: 10.83, y: 10.2), CGPoint(x: 4.04, y: 18.26),
                                  CGPoint(x: 5.74, y: 19.96), CGPoint(x: 13.8, y: 13.17)])
        handle.closeSubpath()
        ctx.addPath(handle)
        ctx.fillPath()
        ctx.fillEllipse(in: CGRect(x: 4.89 - 1.2, y: 19.11 - 1.2, width: 2.4, height: 2.4))
        ctx.restoreGState()
    }

    /// The menu bar icon: a template image, so macOS tints it for light and dark menu bars.
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / 24, y: rect.height / 24)
            draw(ctx, color: NSColor.black.cgColor, cableAlpha: 0.75, cableWidth: 1.4)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "LyricFloat"
        return image
    }
}
