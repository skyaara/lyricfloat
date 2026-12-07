import AppKit
import CoreText
import QuartzCore
import SwiftUI

/// The line being sung. The text is drawn once into a layer; the karaoke fill is a gradient mask
/// that Core Animation moves across it, timed against the player's clock. Nothing is redrawn per
/// frame, so a sung line costs the app no CPU: the window server does the moving.
///
/// A line wider than the space wraps onto more rows where it is given room for them (each row has
/// its own fill, and they fill one after the other). Otherwise it slides left as it is sung, so
/// the sung position stays in view, with soft fades on the clipped edges.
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
    var maxRows = 1             // rows a long line may wrap onto before it slides instead
    var wrapWidth: CGFloat = 0  // width to wrap at; 0 = the view's own width

    func makeNSView(context: Context) -> SweepLineView { SweepLineView() }

    func updateNSView(_ view: SweepLineView, context: Context) {
        let s = context.environment.ui
        view.apply(.init(text: text, fontSize: size * s, tracking: -0.2 * s, edge: 26 * s, fadeWidth: 24 * s,
                         karaoke: karaoke, lineIndex: lineIndex, clock: clock, playing: playing, follows: follows,
                         maxRows: maxRows, wrapWidth: wrapWidth),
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
        var maxRows = 1
        var wrapWidth: CGFloat = 0
    }

    /// Unsung text is this opaque; sung text is fully opaque.
    static let unsungAlpha: CGFloat = 0.38
    /// Spacing of the animation's key frames. The fill is a smooth curve, so straight segments
    /// this short are indistinguishable from it.
    static let step = 1.0 / 30
    static let maxSeconds = 60.0
    /// Height of one wrapped row, as a multiple of the font size.
    nonisolated static let rowHeight: CGFloat = 1.2
    /// Space above and below the rows together, as a multiple of the font size.
    nonisolated static let rowPad: CGFloat = 0.15
    /// Height each wrapped row is drawn in (more than the row spacing, so tall accents and emoji
    /// aren't cut off), as a multiple of the font size.
    nonisolated static let rowInk: CGFloat = 1.6

    /// One row of text with its own fill.
    private final class Row {
        let glyphs = GlyphLayer()
        let sweep = CAGradientLayer()
        var charStart = 0           // characters of the line before this row
        var charCount = 0           // characters in it, less any trailing space
        var width: CGFloat = 0      // width it is drawn at

        init() {
            sweep.startPoint = CGPoint(x: 0, y: 0.5)
            sweep.endPoint = CGPoint(x: 1, y: 0.5)
            glyphs.mask = sweep
        }
    }

    private struct Layout: Equatable {
        var text: String
        var fontSize, tracking, scale, height, wrapWidth: CGFloat
        var maxRows: Int
    }

    private let viewport = CALayer()
    private var rows = [Row()]
    private let fade = CAGradientLayer()

    private var config = Config()
    private var lines: [LyricLine] = []
    private weak var model: PlayerModel?
    private var laidOut: Layout?
    private var lineWidth: CGFloat = 0      // the whole line on one row
    private var charTotal = 0               // characters in the line, as the progress counts them
    private var wrapped = false
    private var lastProgress = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        viewport.addSublayer(rows[0].glyphs)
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
        laidOut = nil   // redraw the text at the new pixel density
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

    /// Fill of one wrapped row once `p` of the whole line is sung: rows fill one after another.
    /// The line's progress counts characters (see WordCurve), so a row starts filling when the
    /// sung position reaches its first character, however wide the rows before it are.
    static func rowFill(progress p: Double, total: Int, rowStart: Int, rowCount: Int) -> Double {
        guard rowCount > 0 else { return p >= 1 ? 1 : 0 }
        return min(1, max(0, (p * Double(total) - Double(rowStart)) / Double(rowCount)))
    }

    nonisolated static func attributed(_ text: String, fontSize: CGFloat, tracking: CGFloat) -> NSAttributedString {
        let font = NSFont(name: Helvetica.medium.rawValue, size: fontSize) ?? .systemFont(ofSize: fontSize, weight: .medium)
        // `.tracking` is what SwiftUI's tracking() sets, so glyphs land where Text puts them.
        return NSAttributedString(string: text, attributes: [.font: font, .tracking: tracking, .foregroundColor: NSColor.white])
    }

    /// First-fit line breaks at `width`, at most `limit + 1` rows (enough to tell it needs more).
    nonisolated private static func breaks(_ setter: CTTypesetter, length: Int, width: CGFloat, limit: Int) -> [CFRange] {
        var out: [CFRange] = []
        var at = 0
        while at < length, out.count <= limit {
            let n = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(width)))
            out.append(CFRange(location: at, length: n))
            at += n
        }
        return out
    }

    /// Rows a string takes when broken to `width` (more than `limit` means it needs more).
    nonisolated static func greedyRows(_ string: NSAttributedString, width: CGFloat, limit: Int) -> Int {
        guard string.length > 1, width > 0 else { return 1 }
        return breaks(CTTypesetterCreateWithAttributedString(string), length: string.length, width: width, limit: limit).count
    }

    /// Where to break a line that is too wide for `width`: at most `maxRows` rows, evened out so
    /// the last one isn't a single stranded word. nil when the line fits on one row, or would
    /// need more rows than allowed (it then stays on one row and slides).
    nonisolated static func wrap(_ string: NSAttributedString, width: CGFloat, maxRows: Int) -> [CFRange]? {
        let length = string.length
        guard maxRows > 1, width > 0, length > 1 else { return nil }
        let setter = CTTypesetterCreateWithAttributedString(string)
        let text = string.string as NSString
        func breaksBetweenWords(_ rows: [CFRange]) -> Bool {
            rows.dropLast().allSatisfy { r in
                guard let last = Unicode.Scalar(text.character(at: r.location + r.length - 1)) else { return false }
                return CharacterSet.whitespacesAndNewlines.contains(last) || last == "-"
            }
        }
        let greedy = breaks(setter, length: length, width: width, limit: maxRows)
        guard greedy.count > 1, greedy.count <= maxRows else { return nil }
        // The narrowest width that needs no more rows gives rows of about the same length.
        var best = greedy
        var low = width / CGFloat(greedy.count), high = width
        for _ in 0..<7 {
            let mid = (low + high) / 2
            let r = breaks(setter, length: length, width: mid, limit: greedy.count)
            if r.count <= greedy.count, breaksBetweenWords(r) { best = r; high = mid } else { low = mid }
        }
        return best
    }

    private static var lastCount: (text: String, fontSize: CGFloat, tracking: CGFloat, width: CGFloat, maxRows: Int, rows: Int)?

    /// Rows a line takes at a size and width, so the layout can give it exactly that much height.
    static func rowCount(text: String, fontSize: CGFloat, tracking: CGFloat, width: CGFloat, maxRows: Int) -> Int {
        guard maxRows > 1, !text.isEmpty else { return 1 }
        if let c = lastCount, c.text == text, c.fontSize == fontSize, c.tracking == tracking, c.width == width,
           c.maxRows == maxRows { return c.rows }
        let n = wrap(attributed(text, fontSize: fontSize, tracking: tracking), width: width, maxRows: maxRows)?.count ?? 1
        lastCount = (text, fontSize, tracking, width, maxRows, n)
        return n
    }

    // MARK: Diagnostics

    /// The line on screen now (the last one to be set up).
    private(set) static weak var current: SweepLineView?

    /// How far, in points, the fill on screen is from where the player's clock puts it right now.
    /// Read from the presentation layer, i.e. what Core Animation is actually showing.
    func sweepError() -> Double? {
        guard window != nil, lineWidth > 0, let p = progress(at: Date()) else { return nil }
        // The row being sung: the first one that isn't full yet.
        let row = rows.first { fill($0, p) < 1 } ?? rows[rows.count - 1]
        let shown = row.sweep.presentation()?.position.x ?? row.sweep.position.x
        return Double(abs(shown - maskX(row, p)))
    }

    // MARK: Animation

    /// Fill of this view's line at a moment, or nil once another line (or a break) is on screen.
    private func progress(at date: Date) -> Double? {
        guard let model else { return nil }
        let f = lines.frame(at: model.position(at: date), trackDuration: model.track?.duration ?? 0,
                            lead: PlayerModel.lineLead)
        return f.lineIndex == config.lineIndex && !f.isGap ? f.progress : nil
    }

    private func fill(_ row: Row, _ p: Double) -> Double {
        wrapped ? Self.rowFill(progress: p, total: charTotal, rowStart: row.charStart, rowCount: row.charCount) : p
    }
    private func maskX(_ row: Row, _ p: Double) -> CGFloat {
        Self.maskCenter(progress: config.karaoke ? fill(row, p) : 1, textWidth: row.width, edge: config.edge)
    }

    private func setRowCount(_ n: Int) {
        while rows.count < n {
            let row = Row()
            viewport.addSublayer(row.glyphs)
            rows.append(row)
        }
        while rows.count > n { rows.removeLast().glyphs.removeFromSuperlayer() }
    }

    /// Draws the text: on one row, or wrapped onto several when it is allowed to and needs it.
    private func layOut(_ wanted: Layout) {
        let string = Self.attributed(config.text, fontSize: config.fontSize, tracking: config.tracking)
        let whole = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        lineWidth = CGFloat(CTLineGetTypographicBounds(whole, &ascent, &descent, &leading))
        charTotal = config.text.count

        func draw(_ row: Row, _ line: CTLine, ascent: CGFloat, descent: CGFloat, size: CGSize) {
            row.glyphs.line = line
            row.glyphs.ascent = ascent
            row.glyphs.descent = descent
            row.glyphs.contentsScale = wanted.scale
            row.glyphs.bounds = CGRect(origin: .zero, size: size)
            row.glyphs.setNeedsDisplay()
        }

        if let ranges = Self.wrap(string, width: wanted.wrapWidth, maxRows: wanted.maxRows) {
            wrapped = true
            setRowCount(ranges.count)
            let setter = CTTypesetterCreateWithAttributedString(string)
            let rowHeight = config.fontSize * Self.rowHeight
            let inkHeight = config.fontSize * Self.rowInk
            let text = config.text as NSString
            for (i, range) in ranges.enumerated() {
                let row = rows[i]
                let line = CTTypesetterCreateLine(setter, range)
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l) - CTLineGetTrailingWhitespaceWidth(line))
                // Ranges count UTF-16 units; the progress counts characters.
                let rowText = text.substring(with: NSRange(location: range.location, length: range.length))
                row.charStart = text.substring(to: range.location).count
                row.charCount = rowText.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression).count
                row.width = ceil(w) + 2
                draw(row, line, ascent: a, descent: d, size: CGSize(width: row.width, height: inkHeight))
                // Layer coordinates run upwards: the first row is the top one.
                let y = wanted.height / 2 + (CGFloat(ranges.count - 1) / 2 - CGFloat(i)) * rowHeight
                row.glyphs.position = CGPoint(x: row.width / 2, y: y)
            }
        } else {
            wrapped = false
            setRowCount(1)
            let row = rows[0]
            row.charStart = 0
            row.charCount = charTotal
            row.width = ceil(lineWidth) + 2
            draw(row, whole, ascent: ascent, descent: descent, size: CGSize(width: row.width, height: wanted.height))
        }
        laidOut = wanted
    }

    private func install() {
        // Not on screen (yet, or any more: a line that has been swapped out): nothing to time.
        guard window != nil, bounds.width > 0, bounds.height > 0, !config.text.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let width = bounds.width, height = bounds.height
        // Only a line that may wrap depends on the width; others aren't redrawn as the window resizes.
        let wanted = Layout(text: config.text, fontSize: config.fontSize, tracking: config.tracking, scale: scale,
                            height: height,
                            wrapWidth: config.maxRows > 1 ? (config.wrapWidth > 0 ? config.wrapWidth : width) : 0,
                            maxRows: config.maxRows)
        if laidOut != wanted { layOut(wanted) }

        let natural = rows[0].width
        let follows = !wrapped && config.follows && natural > width
        let viewWidth = follows ? width : natural
        viewport.frame = bounds

        // Mask: opaque (sung) | soft edge | unsungAlpha (unsung).
        let edge = config.edge
        for row in rows {
            let maskWidth = Self.maskWidth(textWidth: row.width, edge: edge)
            row.sweep.bounds = CGRect(x: 0, y: 0, width: maskWidth, height: row.glyphs.bounds.height)
            row.sweep.colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1),
                                CGColor(gray: 1, alpha: Self.unsungAlpha), CGColor(gray: 1, alpha: Self.unsungAlpha)]
            row.sweep.locations = [0, NSNumber(value: Double((row.width + edge) / maskWidth)),
                                   NSNumber(value: Double((row.width + 2 * edge) / maskWidth)), 1]
        }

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
        for row in rows {
            row.sweep.position = CGPoint(x: maskX(row, last), y: row.glyphs.bounds.height / 2)
        }
        if !wrapped { rows[0].glyphs.position = CGPoint(x: textX(last), y: height / 2) }
        if follows { fade.colors = fadeColors(last) }

        Self.current = self
        let duration = Double(samples.count - 1) * Self.step
        let begin = rows[0].glyphs.convertTime(CACurrentMediaTime(), from: nil)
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
        for row in rows {
            run(row.sweep, "position.x", samples.map { maskX(row, $0) })
            if wrapped { row.glyphs.removeAnimation(forKey: "position.x") }
        }
        if !wrapped { run(rows[0].glyphs, "position.x", samples.map(textX)) }
        if follows { run(fade, "colors", samples.map(fadeColors)) } else { fade.removeAnimation(forKey: "colors") }
    }
}
