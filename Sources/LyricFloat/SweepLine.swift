import AppKit
import CoreText
import QuartzCore
import SwiftUI

/// The line being sung. The text is drawn once into a layer; the karaoke fill is a gradient mask
/// that Core Animation moves across it, timed against the player's clock. Nothing is redrawn per
/// frame, so a sung line costs the app no CPU: the window server does the moving.
///
/// A line wider than the space slides left as it is sung, so the sung position stays in view,
/// with soft fades on the clipped edges.
struct SweepLine: NSViewRepresentable {
    let text: String
    let lineIndex: Int
    let lines: [LyricLine]
    let model: PlayerModel
    /// Passed as values so SwiftUI calls `updateNSView` when they change.
    let clock: Int
    let playing: Bool
    let karaoke: Bool
    var size: CGFloat = 24      // design size; multiplied by the UI scale
    var follows = true          // slide long lines (off where the line is known to fit)

    func makeNSView(context: Context) -> SweepLineView { SweepLineView() }

    func updateNSView(_ view: SweepLineView, context: Context) {
        let s = context.environment.ui
        view.apply(.init(text: text, fontSize: size * s, tracking: -0.2 * s, edge: 26 * s, fadeWidth: 24 * s,
                         karaoke: karaoke, lineIndex: lineIndex, clock: clock, playing: playing, follows: follows),
                   lines: lines, model: model)
    }
}

/// Draws one line of text, vertically centred, the way SwiftUI's `Text` does with tracking.
private final class GlyphLayer: CALayer {
    var line: CTLine?
    var ascent: CGFloat = 0
    var descent: CGFloat = 0

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(in ctx: CGContext) {
        guard let line else { return }
        let scale = max(1, contentsScale)
        // Baseline on a whole pixel keeps the horizontal strokes crisp.
        let baseline = (((bounds.height - (ascent + descent)) / 2 + descent) * scale).rounded() / scale
        // Same glyph weight as SwiftUI's Text beside it (smoothing thickens the stems a little).
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 0, y: baseline)
        CTLineDraw(line, ctx)
    }
}

@MainActor
final class SweepLineView: NSView {
    struct Config: Equatable {
        var text = ""
        var fontSize: CGFloat = 0
        var tracking: CGFloat = 0
        var edge: CGFloat = 26          // width of the soft edge between sung and unsung
        var fadeWidth: CGFloat = 24     // fade on a clipped end of a long line
        var karaoke = true
        var lineIndex = -1
        var clock = -1
        var playing = false
        var follows = true
    }

    /// Unsung text is this opaque; sung text is fully opaque.
    static let unsungAlpha: CGFloat = 0.38
    /// Spacing of the animation's key frames. The fill is a smooth curve, so straight segments
    /// this short are indistinguishable from it.
    static let step = 1.0 / 30
    static let maxSeconds = 60.0

    private let viewport = CALayer()
    private let glyphs = GlyphLayer()
    private let sweep = CAGradientLayer()
    private let fade = CAGradientLayer()

    private var config = Config()
    private var lines: [LyricLine] = []
    private weak var model: PlayerModel?
    private var drawn: (text: String, fontSize: CGFloat, tracking: CGFloat)?
    private var natural: CGFloat = 0
    private var lastProgress = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for g in [sweep, fade] {
            g.startPoint = CGPoint(x: 0, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 0.5)
        }
        glyphs.mask = sweep
        viewport.addSublayer(glyphs)
        layer?.addSublayer(viewport)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Clicks and drags belong to the floater, not to this view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(_ new: Config, lines: [LyricLine], model: PlayerModel) {
        self.lines = lines
        self.model = model
        guard new != config else { return }
        config = new
        install()
    }

    // AppKit doesn't call layout() for a leaf view like this one, so follow the frame directly.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { install() }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        drawn = nil     // redraw the text at the new pixel density
        install()
    }

    // MARK: Geometry (pure, so tests can check it)

    /// Centre of the fill mask, in the text's coordinates, for a fill of `p` (0...1). The mask is
    /// solid for sung text, then a soft edge `edge` wide, then `unsungAlpha` for the rest.
    static func maskCenter(progress p: Double, textWidth w: CGFloat, edge: CGFloat) -> CGFloat {
        (w + edge) * CGFloat(p - 1) - edge + maskWidth(textWidth: w, edge: edge) / 2
    }
    static func maskWidth(textWidth w: CGFloat, edge: CGFloat) -> CGFloat { 2 * (w + edge) + edge }

    /// How far a long line has slid left once `p` of it is sung: nothing until the sung position
    /// passes 65% of the view, then it follows, stopping when the end of the line is in view.
    static func slide(progress p: Double, textWidth w: CGFloat, viewWidth: CGFloat) -> CGFloat {
        let overflow = max(0, w - viewWidth)
        guard overflow > 0 else { return 0 }
        return -min(overflow, max(0, CGFloat(p) * w - viewWidth * 0.65))
    }

    // MARK: Diagnostics

    /// The line on screen now (the last one to be set up).
    private(set) static weak var current: SweepLineView?

    /// How far, in points, the fill on screen is from where the player's clock puts it right now.
    /// Read from the presentation layer, i.e. what Core Animation is actually showing.
    func sweepError() -> Double? {
        guard window != nil, natural > 0, let p = progress(at: Date()) else { return nil }
        let shown = sweep.presentation()?.position.x ?? sweep.position.x
        let wanted = Self.maskCenter(progress: config.karaoke ? p : 1, textWidth: natural, edge: config.edge)
        return Double(abs(shown - wanted))
    }

    // MARK: Animation

    /// Fill of this view's line at a moment, or nil once another line (or a break) is on screen.
    private func progress(at date: Date) -> Double? {
        guard let model else { return nil }
        let f = lines.frame(at: model.position(at: date), trackDuration: model.track?.duration ?? 0,
                            lead: PlayerModel.lineLead)
        return f.lineIndex == config.lineIndex && !f.isGap ? f.progress : nil
    }

    private func install() {
        // Not on screen (yet, or any more: a line that has been swapped out): nothing to time.
        guard window != nil, bounds.width > 0, bounds.height > 0, !config.text.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let width = bounds.width, height = bounds.height

        if drawn?.text != config.text || drawn?.fontSize != config.fontSize || drawn?.tracking != config.tracking
            || glyphs.contentsScale != scale || glyphs.bounds.height != height {
            let font = NSFont(name: Helvetica.medium.rawValue, size: config.fontSize)
                ?? .systemFont(ofSize: config.fontSize, weight: .medium)
            // `.tracking` is what SwiftUI's tracking() sets, so glyphs land where Text puts them.
            let string = NSAttributedString(string: config.text, attributes: [
                .font: font, .tracking: config.tracking, .foregroundColor: NSColor.white,
            ])
            let line = CTLineCreateWithAttributedString(string)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            natural = ceil(w) + 2
            glyphs.line = line
            glyphs.ascent = ascent
            glyphs.descent = descent
            glyphs.contentsScale = scale
            glyphs.bounds = CGRect(x: 0, y: 0, width: natural, height: height)
            glyphs.setNeedsDisplay()
            drawn = (config.text, config.fontSize, config.tracking)
        }

        let follows = config.follows && natural > width
        let viewWidth = follows ? width : natural
        viewport.frame = bounds

        // Mask: opaque (sung) | soft edge | unsungAlpha (unsung).
        let edge = config.edge
        let maskWidth = Self.maskWidth(textWidth: natural, edge: edge)
        sweep.bounds = CGRect(x: 0, y: 0, width: maskWidth, height: height)
        sweep.colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1),
                        CGColor(gray: 1, alpha: Self.unsungAlpha), CGColor(gray: 1, alpha: Self.unsungAlpha)]
        sweep.locations = [0, NSNumber(value: Double((natural + edge) / maskWidth)),
                           NSNumber(value: Double((natural + 2 * edge) / maskWidth)), 1]

        // Edge fades for a line that doesn't fit.
        let solid = CGColor(gray: 0, alpha: 1), clear = CGColor(gray: 0, alpha: 0)
        if follows {
            let f = Double(min(0.08, config.fadeWidth / max(width, 1)))
            fade.frame = viewport.bounds
            fade.locations = [0, NSNumber(value: f), NSNumber(value: 1 - f), 1]
            if viewport.mask !== fade { viewport.mask = fade }
        } else if viewport.mask != nil {
            viewport.mask = nil
        }

        // Sample the fill from now until the line is fully sung (or leaves the screen).
        let now = Date()
        let first = progress(at: now) ?? lastProgress
        var samples = [first]
        if config.playing, model != nil {
            let limit = Int(Self.maxSeconds / Self.step)
            for k in 1...limit {
                guard let p = progress(at: now.addingTimeInterval(Double(k) * Self.step)) else { break }
                samples.append(p)
                if p >= 1 { break }
            }
        }
        lastProgress = samples[samples.count - 1]

        func maskX(_ p: Double) -> CGFloat {
            Self.maskCenter(progress: config.karaoke ? p : 1, textWidth: natural, edge: edge)
        }
        func textX(_ p: Double) -> CGFloat {
            natural / 2 + Self.slide(progress: p, textWidth: natural, viewWidth: viewWidth)
        }
        func fadeColors(_ p: Double) -> [CGColor] {
            let x = Self.slide(progress: p, textWidth: natural, viewWidth: viewWidth)
            let overflow = natural - viewWidth
            return [x < -0.5 ? clear : solid, solid, solid, overflow + x > 0.5 ? clear : solid]
        }

        // Model values are where the animations end, so the line rests there afterwards.
        let last = samples[samples.count - 1]
        sweep.position = CGPoint(x: maskX(last), y: height / 2)
        glyphs.position = CGPoint(x: textX(last), y: height / 2)
        if follows { fade.colors = fadeColors(last) }

        Self.current = self
        let duration = Double(samples.count - 1) * Self.step
        let begin = glyphs.convertTime(CACurrentMediaTime(), from: nil)
        func run(_ layer: CALayer, _ keyPath: String, _ values: [Any]) {
            guard samples.count > 1 else { layer.removeAnimation(forKey: keyPath); return }
            let a = CAKeyframeAnimation(keyPath: keyPath)
            a.values = values
            a.calculationMode = .linear
            a.duration = duration
            a.beginTime = begin
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            layer.add(a, forKey: keyPath)      // replaces the one timed against the old clock
        }
        run(sweep, "position.x", samples.map(maskX))
        run(glyphs, "position.x", samples.map(textX))
        if follows { run(fade, "colors", samples.map(fadeColors)) } else { fade.removeAnimation(forKey: "colors") }
    }
}
