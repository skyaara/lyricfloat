import AppKit

/// The LyricFloat mark: a speech bubble with a music note cut out of it, the usual sign for lyrics.
/// One colour, so it works as a template image in the menu bar and in white on the app icon.
/// The same shape as website/media/logo.svg; scripts/make-icon.swift carries a copy.
enum BubbleMark {
    /// Draws the mark on the 1024-unit app icon grid, y pointing down. The note is cut out, so
    /// whatever is underneath shows through it.
    static func drawOnIconGrid(_ ctx: CGContext, color: CGColor) {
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

    /// Draws the mark centred in a 24×24 box, y pointing down.
    static func draw(_ ctx: CGContext, color: CGColor) {
        // The bubble spans 222–802 across and 250–806 down on the icon grid.
        let s: CGFloat = 22 / 580
        ctx.saveGState()
        ctx.translateBy(x: 1, y: (24 - 556 * s) / 2)
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -222, y: -250)
        drawOnIconGrid(ctx, color: color)
        ctx.restoreGState()
    }

    /// The menu bar icon: a template image, so macOS tints it for light and dark menu bars.
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / 24, y: rect.height / 24)
            draw(ctx, color: NSColor.black.cgColor)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "LyricFloat"
        return image
    }
}
