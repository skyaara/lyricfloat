import SwiftUI

// MARK: - Layout

/// The floater picks a layout from its window shape:
/// compact (thin strip, one line) · bar (art + line + next) · card (tall, scrolling lyrics).
/// A window that is tall but still much wider than tall stays a bar: there the sung line wraps
/// onto more rows and grows, which uses the space better than a short list of small lines.
enum FloaterLayout: Equatable {
    case compact, bar, card

    init(_ size: CGSize) {
        if size.height < 78 { self = .compact }
        else if size.height >= 190 && size.width / size.height < 2.6 { self = .card }
        else { self = .bar }
    }

    /// Design scale relative to the 600×112 bar the sizes were drawn at.
    func scale(_ size: CGSize) -> CGFloat {
        switch self {
        case .compact: return min(1.0, max(0.62, size.height / 76))
        case .bar: return min(1.8, max(0.75, size.height / 112))
        case .card: return min(1.6, max(0.8, min(size.width / 420, size.height / 300)))
        }
    }
}

/// All spacing comes from one inset `p`, and corners are concentric (outer radius = art radius + p),
/// so every layout and size has the same rhythm.
struct Metrics {
    var p: CGFloat           // edge inset, same on every side
    var thumb: CGFloat       // artwork size
    var thumbRadius: CGFloat
    var outer: CGFloat       // window corner radius
    var gap: CGFloat         // space between art and text
    var control: CGFloat     // play/skip button diameter
    var textInset: CGFloat   // extra inset where text meets a fully rounded end
    var room: CGFloat        // height the bar's text has

    init(_ layout: FloaterLayout, _ size: CGSize, _ s: CGFloat, fixedText: Bool = false) {
        let h = size.height
        switch layout {
        case .compact:
            p = max(6, (h * 0.14).rounded())
            thumb = h - 2 * p
            outer = h / 2
            thumbRadius = max(4, outer - p)
            gap = p
            control = thumb - 6
            textInset = max(p, (outer * 0.55).rounded())
        case .bar:
            if fixedText {
                // Text is pinned, so let the artwork and insets follow the window height instead,
                // but never let the cover take more than a third of a narrow window's width.
                p = min(28, max(8, (h * 0.205).rounded()))
                thumb = min(h - 2 * p, max(24, (size.width * 0.34).rounded()))
            } else {
                thumb = min((66 * s).rounded(), h - 16)
                p = max(8, ((h - thumb) / 2).rounded())
            }
            thumbRadius = fixedText ? (thumb * 0.227).rounded() : 15 * s
            outer = min(h / 2, thumbRadius + p)
            gap = max(12, (p * 0.7).rounded())
            control = min(34 * s, thumb - 8)
            textInset = p
        case .card:
            p = (22 * s).rounded()
            thumb = (56 * s).rounded()
            thumbRadius = 13 * s
            outer = thumbRadius + p
            gap = (p * 0.65).rounded()
            control = 34 * s
            textInset = p
        }
        room = layout == .card ? thumb : h - 2 * p
        // Narrow windows: shrink the buttons so transport + close never cover more than 80% of the
        // width (controlsWidth ≈ 4.43 × control + 4 + p).
        let fit = ((size.width * 0.8 - 4 - p) / 4.43).rounded(.down)
        if control > fit { control = max(16, fit) }
    }

    var controlPadding: CGFloat { 5 * control / 34 }
    var controlsHeight: CGFloat { control + controlPadding * 2 }
    /// The close (hide) button that sits after the transport capsule.
    var closeSize: CGFloat { (controlsHeight * 0.74).rounded() }
    var closeGap: CGFloat { max(4, (6 * control / 34).rounded()) }
    /// Horizontal space the hover controls take, including their trailing inset.
    var controlsWidth: CGFloat { control * 3 + 4 + controlPadding * 2 + closeGap + closeSize + p }
}

/// Helvetica Neue faces, by PostScript name. Fixed sizes so text renders at exact point sizes.
enum Helvetica: String {
    case light = "HelveticaNeue-Light"
    case regular = "HelveticaNeue"
    case medium = "HelveticaNeue-Medium"
    case bold = "HelveticaNeue-Bold"
}

extension Font {
    static func helvetica(_ size: CGFloat, _ face: Helvetica = .regular) -> Font {
        .custom(face.rawValue, fixedSize: size)
    }
}

private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
private struct MetricsKey: EnvironmentKey { static let defaultValue = Metrics(.bar, FloaterView.baseSize, 1) }
private struct LineRowsKey: EnvironmentKey { static let defaultValue = 1 }
extension EnvironmentValues {
    var ui: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
    var metrics: Metrics {
        get { self[MetricsKey.self] }
        set { self[MetricsKey.self] = newValue }
    }
    /// Rows the bar's sung line may wrap onto.
    var lineRows: Int {
        get { self[LineRowsKey.self] }
        set { self[LineRowsKey.self] = newValue }
    }

}

struct FloaterView: View {
    @ObservedObject var model: PlayerModel

    /// The text scale, and the rows the bar's sung line may wrap onto at it. The largest size is
    /// as large as the window can hold for the current song: every line has to fit the width, on
    /// one row or wrapped onto up to three where the height has room (one size per song, so lines
    /// are never individually squeezed). Small takes a share of that (see `TextSize`). The card
    /// keeps its own proportional scale, and only the bar wraps.
    @MainActor
    static func textFit(model: PlayerModel, layout: FloaterLayout, size: CGSize) -> (scale: CGFloat, rows: Int) {
        let choice = model.textSize
        if layout == .card { return (min(maxScale, max(minScale, layout.scale(size) * choice.cardFactor)), 1) }
        let base = Metrics(layout, size, 1, fixedText: true)
        let textWidth = barTextWidth(layout: layout, size: size, metrics: base)
        let next = choice.showsNext ? nextHeight : 0
        let largest: (scale: CGFloat, rows: Int)
        if case .synced(let lines, _) = model.lyrics, let id = model.track?.id {
            largest = layout == .compact
                ? (compactFit(textWidth: textWidth, room: base.room, widest: LineMeasure.widest(lines, song: id, size: 24)), 1)
                : SongFit.fit(lines, song: id, textWidth: textWidth, room: base.room, next: next)
        } else {
            // Messages and songs without lyrics: one row, as large as it fits.
            largest = layout == .compact
                ? (compactFit(textWidth: textWidth, room: base.room, widest: 420), 1)
                : (barFit(textWidth: textWidth, room: base.room, widest: 420, maxRows: 1).scale, 1)
        }
        guard choice.factor < 1 else { return largest }
        // Smaller text always fits where larger text did, with as many rows or more.
        let scale = max(minScale, largest.scale * choice.factor)
        return (scale, layout == .bar && largest.rows > 1 ? lineRows(room: base.room, scale: scale, next: next) : largest.rows)
    }

    nonisolated static func compactFit(textWidth: CGFloat, room: CGFloat, widest: CGFloat) -> CGFloat {
        min(maxScale, max(minScale, min(textWidth / max(widest, 1), room / 30)))
    }

    /// Width the bar's text has: the window less the cover and the insets.
    static func barTextWidth(layout: FloaterLayout, size: CGSize, metrics m: Metrics) -> CGFloat {
        max(40, size.width - (showsCover(size) ? m.p + m.thumb + m.gap : m.textInset) - m.textInset)
    }

    /// The strip and the bar show the cover only when the window is wide enough that it doesn't
    /// crowd out the lyrics.
    static func showsCover(_ size: CGSize) -> Bool { size.width >= 340 }

    /// Most rows the sung line wraps onto in the bar.
    nonisolated static let maxLineRows = 3
    /// Text scale limits: below the smallest, a line too long to fit slides instead.
    nonisolated static let minScale: CGFloat = 0.6
    nonisolated static let maxScale: CGFloat = 2.6
    /// Heights in the bar at scale 1: one row of the sung line, the space around its rows, and
    /// the next line under them with its gap (Large leaves the next line out).
    nonisolated static let rowHeight = 24 * SweepLineView.rowHeight
    nonisolated static let rowPad = 24 * SweepLineView.rowPad
    nonisolated static let nextHeight: CGFloat = 21.6

    /// The largest text scale a bar can hold for a line `widest` wide, estimated, and the rows
    /// it takes: its width has to fit on that many rows (a tenth spare, since rows break between
    /// words), and the rows plus the next line have to fit the height. Takes whichever row count
    /// gives the largest text, so the text only grows as the window grows.
    nonisolated static func barFit(textWidth: CGFloat, room: CGFloat, widest: CGFloat, maxRows: Int,
                                   next: CGFloat = nextHeight) -> (scale: CGFloat, rows: Int) {
        var best: (scale: CGFloat, rows: Int) = (0, 1)
        for n in 1...max(1, maxRows) {
            let byWidth = textWidth * (n == 1 ? 1 : CGFloat(n) * 0.9) / max(widest, 1)
            let byHeight = room / (rowHeight * CGFloat(n) + rowPad + next)
            if n > 1, byHeight < minScale { break }          // no room for this many rows
            let scale = min(maxScale, max(minScale, min(byWidth, byHeight)))
            if scale > best.scale { best = (scale, n) }
        }
        return best
    }

    /// The largest text scale at which every line of a song fits a bar, checked against its real
    /// line breaks: on one row, or wrapped between words onto the rows the height has room for.
    /// `lines` are the song's lines with their widths at scale 1, widest first. Returns the scale
    /// and the rows a line may take at it.
    nonisolated static func songFit(_ lines: [(text: String, width: CGFloat)], textWidth: CGFloat,
                                    room: CGFloat, next: CGFloat = nextHeight) -> (scale: CGFloat, rows: Int) {
        let widest = (lines.first?.width ?? 0) + 8
        let estimate = barFit(textWidth: textWidth, room: room, widest: widest, maxRows: maxLineRows, next: next).scale
        func fits(_ s: CGFloat) -> Bool {
            let rows = lineRows(room: room, scale: s, next: next)
            for line in lines {
                if line.width * s <= textWidth { return true }   // this and every shorter line fit one row
                let string = SweepLineView.attributed(line.text, fontSize: 24 * s, tracking: -0.2 * s)
                if SweepLineView.greedyRows(string, width: textWidth, limit: rows) > rows { return false }
            }
            return true
        }
        var scale = estimate
        if !fits(scale) {
            // Smaller text only ever fits more easily, so search down for the largest that fits.
            // If even the smallest doesn't, the lines that can't wrap slide.
            var low = minScale, high = estimate
            if fits(low) {
                for _ in 0..<8 {
                    let mid = (low + high) / 2
                    if fits(mid) { low = mid } else { high = mid }
                }
            }
            scale = low
        }
        return (scale, lineRows(room: room, scale: scale, next: next))
    }

    /// Rows the sung line may take at a text scale, by what the height holds above the next line
    /// (`next` is the next line's height at scale 1, 0 when it isn't shown).
    nonisolated static func lineRows(room: CGFloat, scale: CGFloat, next: CGFloat = nextHeight) -> Int {
        max(1, min(maxLineRows, Int((room / max(scale, 0.01) - rowPad - next) / rowHeight + 1e-6)))
    }

    /// Shortest time between lyric redraws. Redrawing at a 120 or 144 Hz display's full rate
    /// costs twice the CPU for no visible gain on a slow sweep, so every second refresh is used
    /// there: 60 fps on 60 and 120 Hz displays, 72 fps on 144 Hz.
    static let frameInterval = 1.0 / 75
    static let baseSize = CGSize(width: 600, height: 92)
    static let minSize = CGSize(width: 260, height: 36)
    static let maxSize = CGSize(width: 2000, height: 1400)

    var body: some View {
        GeometryReader { geo in
            let layout = FloaterLayout(geo.size)
            let fit = Self.textFit(model: model, layout: layout, size: geo.size)
            let s = fit.scale
            // Bar layouts: the cover always follows the window height; only the text uses `s`.
            let m = Metrics(layout, geo.size, s, fixedText: true)
            let shape = RoundedRectangle(cornerRadius: m.outer, style: .continuous)
            ZStack {
                BackgroundLayer(model: model)

                switch layout {
                case .compact, .bar:
                    BarLayout(model: model, compact: layout == .compact, size: geo.size)
                case .card:
                    CardLayout(model: model, size: geo.size)
                }

                // Under the hover controls, so they stay on top where the two meet.
                SeekBar(model: model, inset: max(m.outer * 0.7, 14))

                HoverControls(model: model, layout: layout)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06), .white.opacity(0.12)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            )
            .contentShape(shape)
            .gesture(WindowDragGesture())
            .environment(\.ui, s)
            .environment(\.metrics, m)
            .environment(\.lineRows, fit.rows)
        }
        // Nearly invisible fill so the rounded-off corners still catch clicks for resizing.
        .background(Color.white.opacity(0.004))
        // Dev probe: an always-running TimelineView, to test whether SwiftUI's frame clock keeps
        // ticking while a menu is open. Only present with LYRICFLOAT_PROBE=1.
        .background {
            if ProcessInfo.processInfo.environment["LYRICFLOAT_PROBE"] == "1" {
                TimelineView(.animation) { ctx in
                    let _ = model.noteProbe(ctx.date)
                    Color.clear
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Fades content out on the trailing side while the hover controls are showing.
private struct HoverFade: ViewModifier {
    let hovering: Bool
    let width: CGFloat
    let reserved: CGFloat
    let feather: CGFloat

    func body(content: Content) -> some View {
        let end = max(0, 1 - reserved / max(width, 1))
        let start = max(0, end - feather / max(width, 1))
        content.mask(
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: hovering ? start : 1),
                .init(color: .black.opacity(hovering ? 0 : 1), location: hovering ? end : 1),
            ], startPoint: .leading, endPoint: .trailing)
            .animation(.easeOut(duration: 0.25), value: hovering)
        )
    }
}

// MARK: - What to show

private enum FloaterContent {
    case message(StatusMessage)
    case synced([LyricLine])
    case noLyrics(TrackInfo, reason: String)

    @MainActor init(_ model: PlayerModel) {
        if let t = model.track, model.state != .notRunning, !model.needsPermission {
            switch model.lyrics {
            case .synced(let lines, _): self = .synced(lines); return
            case .notFound: self = .noLyrics(t, reason: "No lyrics"); return
            case .instrumental: self = .noLyrics(t, reason: "Instrumental"); return
            case .plain: self = .noLyrics(t, reason: "Lyrics aren’t synced"); return
            case .failed: self = .noLyrics(t, reason: "Lyrics offline"); return
            case .loading, .idle: break
            }
        }
        self = .message(StatusMessage(model)!)
    }
}

/// The bar's text size for a song, found once per song and window size (see `songFit`).
@MainActor
enum SongFit {
    private static var cache: [String: (scale: CGFloat, rows: Int)] = [:]
    private static var widths: (song: String, lines: [(text: String, width: CGFloat)])?

    static func fit(_ lines: [LyricLine], song: String, textWidth: CGFloat, room: CGFloat,
                    next: CGFloat) -> (scale: CGFloat, rows: Int) {
        let w = textWidth.rounded(.down), r = room.rounded(.down)
        let key = "\(song)|\(w)|\(r)|\(next)"
        if let hit = cache[key] { return hit }
        if widths?.song != song {
            let texts = Set(lines.map(\.text).filter { !$0.isEmpty })
            let measured = texts.map { ($0, SweepLineView.attributed($0, fontSize: 24, tracking: -0.2).size().width) }
            widths = (song, measured.sorted { $0.1 > $1.1 }.map { (text: $0.0, width: $0.1) })
        }
        let fit = FloaterView.songFit(widths?.lines ?? [], textWidth: w, room: r, next: next)
        if cache.count > 256 { cache.removeAll() }
        cache[key] = fit
        return fit
    }
}

/// Width of a song's longest lyric line at a given size, measured once per song and size.
/// Used as the content width so a wide window centres the song's real text, and the block
/// stays the same width for the whole song (the cover doesn't shift as lines change).
@MainActor
enum LineMeasure {
    private static var cache: [String: CGFloat] = [:]

    static func widest(_ lines: [LyricLine], song: String, size: CGFloat) -> CGFloat {
        let key = "\(song)|\(size)"
        if let hit = cache[key] { return hit }
        let font = NSFont(name: Helvetica.medium.rawValue, size: size) ?? .systemFont(ofSize: size, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: -size / 120]   // matches .tracking(-0.2 * s)
        var widest: CGFloat = 0
        for line in lines where !line.text.isEmpty {
            widest = max(widest, (line.text as NSString).size(withAttributes: attrs).width)
        }
        if cache.count > 64 { cache.removeAll() }
        let width = ceil(widest) + 8
        cache[key] = width
        return width
    }

    private static var last: (text: String, size: CGFloat, width: CGFloat)?

    /// Natural width of one line at a size. Asked for every frame (long-line following), so the
    /// last answer is kept: the line and size only change a few times a minute.
    static func width(_ text: String, size: CGFloat) -> CGFloat {
        if let last, last.size == size, last.text == text { return last.width }
        let font = NSFont(name: Helvetica.medium.rawValue, size: size) ?? .systemFont(ofSize: size, weight: .medium)
        let width = ceil((text as NSString).size(withAttributes: [.font: font, .kern: -size / 120]).width) + 2
        last = (text, size, width)
        return width
    }
}

private func clock(_ t: Double) -> String {
    let s = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Bar / compact

private struct BarLayout: View {
    @ObservedObject var model: PlayerModel
    let compact: Bool
    let size: CGSize
    @Environment(\.ui) private var s
    @Environment(\.metrics) private var m

    /// Content width: the current song's longest line, so the block centres on real text.
    private var textColumnWidth: CGFloat {
        if case .synced(let lines, _) = model.lyrics, let id = model.track?.id {
            return max(260 * s, LineMeasure.widest(lines, song: id, size: 24 * s))
        }
        return 520 * s
    }

    var body: some View {
        let showThumb = FloaterView.showsCover(size)
        let column = min(textColumnWidth, FloaterView.barTextWidth(layout: compact ? .compact : .bar, size: size, metrics: m))
        HStack(spacing: m.gap) {
            if showThumb {
                Thumb(art: model.art?.image, playing: model.state == .playing, size: m.thumb, radius: m.thumbRadius)
            }
            Group {
                switch FloaterContent(model) {
                case .message(let msg):
                    Message(title: msg.title, subtitle: compact ? nil : msg.subtitle, shimmer: msg.shimmer)
                case .synced(let lines):
                    BarLyrics(lines: lines, model: model, showNext: !compact && model.textSize.showsNext,
                              wraps: !compact, width: column)
                case .noLyrics(let t, let reason):
                    NoLyricsBar(model: model, track: t, reason: reason, compact: compact)
                }
            }
            .opacity(model.state == .paused ? 0.6 : 1)
            // A readable maximum line width. Past it, the art + text block centres in the window
            // (fixed width, so the cover doesn't shift as lines change length).
            .frame(maxWidth: textColumnWidth, alignment: .leading)
        }
        .padding(.leading, showThumb ? m.p : m.textInset)
        .padding(.trailing, m.textInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)   // mask must cover the art's shadow too
        .modifier(HoverFade(hovering: model.hovering, width: size.width,
                            reserved: m.controlsWidth + m.gap / 2, feather: 50 * s))
    }
}

private struct BarLyrics: View {
    let lines: [LyricLine]
    @ObservedObject var model: PlayerModel
    /// The next line under the sung one (left out in the strip, and at the Large text size).
    let showNext: Bool
    /// Whether a long line may wrap onto more rows (not in the strip).
    let wraps: Bool
    /// Width of the text column, which a long line wraps to.
    let width: CGFloat
    @Environment(\.ui) private var s
    @Environment(\.lineRows) private var lineRows

    @Environment(\.metrics) private var m

    var body: some View {
        // A sung line animates itself (see SweepLine) and the model's lyricStep redraws this view
        // when the line changes, so only instrumental breaks, with their beat bars, are redrawn
        // every frame.
        let now = Date()
        let duration = model.track?.duration ?? 0
        let live = model.state == .playing
            && lines.frame(at: model.position(at: now), trackDuration: duration, lead: PlayerModel.lineLead).isGap
        TimelineView(.animation(minimumInterval: FloaterView.frameInterval, paused: !live)) { ctx in
            // A timeline that was paused still holds its last date; never go back to it.
            let date = live ? max(ctx.date, now) : now
            let _ = model.noteFrame(date)
            let f = lines.frame(at: model.position(at: date), trackDuration: duration, lead: PlayerModel.lineLead)
            let _ = model.noteDrawn(f.id)
            let showBeats = BeatGate.open(f, enabled: model.beats)
            // A line too long for the width wraps, where the bar has the height for more rows.
            let maxRows = wraps ? lineRows : 1
            let rows = SweepLineView.rowCount(text: f.text, fontSize: 24 * s, tracking: -0.2 * s,
                                              width: width, maxRows: maxRows)
            let block: CGFloat = f.isGap ? 32 * s : 24 * s * (SweepLineView.rowHeight * CGFloat(rows) + SweepLineView.rowPad)
            // With the next line on show, the new line grows up out of it; without, it rises from
            // just below.
            let scroll = AnyTransition.lyricScroll(rise: showNext ? block / 2 + 14.4 * s : block * 0.6,
                                                   from: showNext ? 14.0 / 24 : 0.9, fade: showNext ? 0.42 : 0, leave: block + 6 * s)
            // The old next line becomes the sung one: the new sung line starts as it, in its place
            // and shade, so it goes at once. The new next line follows it up from below.
            let nextIn = AnyTransition.opacity.combined(with: .offset(y: 10 * s)).animation(.smooth(duration: 0.45).delay(0.12))
            let nextSwap = AnyTransition.asymmetric(insertion: nextIn, removal: .identity)
            let enter = AnyTransition.asymmetric(insertion: AnyTransition.opacity.combined(with: .offset(y: 12 * s)), removal: .opacity)

            ZStack(alignment: .leading) {
                if showBeats {
                    // Instrumental break: the bars take over the whole text area.
                    BeatBars(levels: AudioBeat.shared.levels(), barWidth: max(2, 2.5 * s), spacing: max(2.5, 3.5 * s),
                             date: date)
                        .frame(maxWidth: .infinity)
                        .frame(height: m.room)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                     .init(color: .black, location: 0.82),
                                                     .init(color: .clear, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                        .transition(.beatExpand)
                } else {
                VStack(alignment: .leading, spacing: 6 * s) {
                    ZStack(alignment: .leading) {
                        Group {
                            if f.isGap {
                                GapDots(progress: f.gapProgress, accent: model.accent)
                            } else {
                                SweepLine(text: f.text, lineIndex: f.lineIndex, lines: lines, model: model,
                                          clock: model.clock, playing: model.state == .playing,
                                          karaoke: model.karaoke, maxRows: maxRows, wrapWidth: width)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: block)
                                    .allowsHitTesting(false)
                                    .accessibilityElement()
                                    .accessibilityLabel(f.text)
                            }
                        }
                        .id(f.id)
                        .transition(scroll)
                    }
                    // The new line's height, set outright: a line on its way out would otherwise
                    // hold the slot at its own height until it had gone, then let everything
                    // below jump when a line on more or fewer rows came in.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: max(32 * s, block), alignment: .leading)

                    if showNext {
                        Group {
                            if model.hovering, let t = model.track {
                                Text("\(t.name) · \(t.artist)")
                                    .font(.helvetica(14 * s, .regular))
                                    .foregroundStyle(.white.opacity(0.42))
                            } else {
                                Text(f.next ?? " ")
                                    .font(.helvetica(14 * s, .regular))
                                    .foregroundStyle(.white.opacity(0.42))
                            }
                        }
                        .lineLimit(1)
                        .id("next-\(f.id)-\(model.hovering)")
                        .transition(nextSwap)
                    }
                }
                    .animation(.smooth(duration: 0.5), value: f.id)
                    .animation(.easeOut(duration: 0.2), value: model.hovering)
                    .transition(enter)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: m.room)
            .animation(.smooth(duration: 0.55), value: showBeats)
        }
    }
}

/// A song with nothing to sing along to: progress, time left, and a Skip button.
private struct NoLyricsBar: View {
    @ObservedObject var model: PlayerModel
    let track: TrackInfo
    let reason: String
    let compact: Bool
    @Environment(\.ui) private var s
    @Environment(\.metrics) private var m

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let left = model.remaining(at: ctx.date)
            let progress = track.duration > 0 ? 1 - left / track.duration : 0

            HStack(spacing: m.gap) {
                VStack(alignment: .leading, spacing: 5 * s) {
                    if compact {
                        (Text(track.name).foregroundStyle(.white)
                         + Text("  \(reason)").foregroundStyle(.white.opacity(0.5)))
                            .font(.helvetica(16 * s, .medium))
                            .lineLimit(1)
                    } else {
                        Text(track.name)
                            .font(.helvetica(20 * s, .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 8 * s) {
                            LiveBeat(model: model, barWidth: 1.75 * s, spacing: 2 * s)
                                .frame(width: 64 * s, height: 13 * s)
                            Text("\(track.artist) · \(reason) · \(clock(left)) left")
                                .font(.helvetica(13 * s, .regular))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                        ProgressLine(progress: progress)
                            .frame(height: 3 * s)
                            .padding(.top, 2 * s)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !model.hovering {
                    SkipChip(model: model, small: compact)
                        .transition(.opacity)
                }
            }
        }
    }
}

// MARK: - Card

private struct CardLayout: View {
    @ObservedObject var model: PlayerModel
    let size: CGSize
    @Environment(\.ui) private var s
    @Environment(\.metrics) private var m

    private var contentWidth: CGFloat {
        if case .synced(let lines, _) = model.lyrics, let id = model.track?.id {
            return max(340 * s, LineMeasure.widest(lines, song: id, size: 22 * s))
        }
        return 520 * s
    }

    var body: some View {
        // Column width: full width, up to a readable maximum; wider cards centre the column.
        let column = min(size.width - 2 * m.p, contentWidth)
        // How far the hover controls (pinned to the window's right edge) reach into the header.
        let headerRight = (size.width + column) / 2 + m.p
        let overlap = max(0, headerRight - (size.width - m.controlsWidth - m.gap / 2))
        VStack(alignment: .leading, spacing: (m.p * 0.8).rounded()) {
            header
                // Pad out before masking so the artwork's shadow isn't clipped.
                .padding(m.p)
                .modifier(HoverFade(hovering: model.hovering, width: column + 2 * m.p,
                                    reserved: overlap, feather: 40 * s))
                .padding(-m.p)

            Group {
                switch FloaterContent(model) {
                case .message(let msg):
                    if model.track != nil {
                        Text(msg.subtitle)
                            .font(.helvetica(18 * s, .regular))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        Message(title: msg.title, subtitle: msg.subtitle, shimmer: msg.shimmer)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                case .synced(let lines):
                    GeometryReader { g in
                        CardLyrics(lines: lines, model: model, width: g.size.width, height: g.size.height)
                    }
                case .noLyrics(let t, let reason):
                    NoLyricsCard(model: model, track: t, reason: reason)
                }
            }
            .opacity(model.state == .paused ? 0.6 : 1)
        }
        .frame(width: column)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.vertical, m.p)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: m.gap) {
            Thumb(art: model.art?.image, playing: model.state == .playing, size: m.thumb, radius: m.thumbRadius)
            VStack(alignment: .leading, spacing: 3 * s) {
                Text(model.track?.name ?? "LyricFloat")
                    .font(.helvetica(17 * s, .medium))
                    .foregroundStyle(.white)
                Text(model.track?.artist ?? "Spotify")
                    .font(.helvetica(13 * s, .regular))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

private struct NoLyricsCard: View {
    @ObservedObject var model: PlayerModel
    let track: TrackInfo
    let reason: String
    @Environment(\.ui) private var s
    @Environment(\.metrics) private var m

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let left = model.remaining(at: ctx.date)
            let elapsed = max(0, track.duration - left)
            VStack(alignment: .leading, spacing: 10 * s) {
                Text(reason)
                    .font(.helvetica(22 * s, .medium))
                    .foregroundStyle(.white.opacity(0.85))
                ProgressLine(progress: track.duration > 0 ? elapsed / track.duration : 0)
                    .frame(height: 4 * s)
                HStack {
                    Text(clock(elapsed))
                    Spacer()
                    Text("-\(clock(left))")
                }
                .font(.helvetica(12 * s, .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))

                LiveBeat(model: model, barWidth: 3 * s, spacing: 4 * s)
                    .frame(maxWidth: .infinity, maxHeight: 150 * s)
                    .frame(maxHeight: .infinity)

                HStack { Spacer(); SkipChip(model: model, small: false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Apple Music-style list: sung lines above, current line lit, upcoming lines below.
private struct CardLyrics: View {
    let lines: [LyricLine]
    @ObservedObject var model: PlayerModel
    let width: CGFloat
    let height: CGFloat
    @Environment(\.ui) private var s

    private enum Kind { case past, current, future, dots }
    private struct Row: Identifiable {
        let id: String
        let index: Int       // the line's place in `lines` (-1 for the dots)
        let text: String
        let kind: Kind
        let distance: Int
    }

    var body: some View {
        let sung = lines.filter { !$0.text.isEmpty }
        let rowHeight = 22 * s * 1.35 + 14 * s
        // Fixed-size fades (not a % of the height) so the first line always sits fully clear of the top one.
        let topFade = 14 * s
        let bottomFade = min(height * 0.3, 70 * s)
        // Over-provision a little: extra lines just run under the bottom fade.
        let count = max(3, Int((height - topFade) / rowHeight) + 2)
        let before = max(1, Int(Double(count) * 0.28))
        let after = max(1, count - before - 1)

        // As in the bar: only instrumental breaks are redrawn every frame.
        let now = Date()
        let duration = model.track?.duration ?? 0
        let live = model.state == .playing
            && lines.frame(at: model.position(at: now), trackDuration: duration, lead: PlayerModel.lineLead).isGap
        TimelineView(.animation(minimumInterval: FloaterView.frameInterval, paused: !live)) { ctx in
            let date = live ? max(ctx.date, now) : now
            let _ = model.noteFrame(date)
            let f = lines.frame(at: model.position(at: date), trackDuration: duration, lead: PlayerModel.lineLead)
            let _ = model.noteDrawn(f.id)
            let rows = Self.rows(sung: sung, frame: f, before: before, after: after)

            VStack(alignment: .leading, spacing: 14 * s) {
                ForEach(rows) { row in
                    rowView(row, frame: f, date: date)
                        // The list scrolls: lines leave over the top and arrive from below.
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: rowHeight * 0.6)),
                                                removal: .opacity.combined(with: .offset(y: -rowHeight * 0.8))))
                }
            }
            .padding(.top, topFade)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.smooth(duration: 0.55), value: f.id)
        }
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: min(0.3, topFade / max(height, 1))),
                .init(color: .black, location: max(0.5, 1 - bottomFade / max(height, 1))),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
    }

    @ViewBuilder
    private func rowView(_ row: Row, frame f: LyricFrame, date: Date) -> some View {
        let font = Font.helvetica(22 * s, .medium)
        switch row.kind {
        case .dots:
            if BeatGate.open(f, enabled: model.beats) {
                BeatBars(levels: AudioBeat.shared.levels(), barWidth: max(2, 3 * s), spacing: max(2.5, 4 * s), date: date)
                    .frame(maxWidth: .infinity)
                    .frame(height: 22 * s * 1.35 * 2)   // two lines of text tall, whatever the window size
                    .transition(.beatExpand)
            } else {
                GapDots(progress: f.gapProgress, accent: model.accent)
            }
        case .past, .current, .future:
            // Every line is one Text, which moves with the list as it scrolls; the sung line's
            // fill is drawn over it in SwiftUI too. (The bar's Core Animation sweep is an AppKit
            // view, which SwiftUI doesn't move smoothly with a scrolling list: it left the old
            // line behind and dropped the new one into place.)
            let fills = row.kind == .current && LineMeasure.width(row.text, size: 22 * s) <= width
            let opacity: Double = switch row.kind {
            case .current: fills ? Double(SweepLineView.unsungAlpha) : 1
            case .past: 0.3
            default: max(0.22, 0.5 - 0.07 * Double(row.distance))
            }
            CardLine(text: row.text, lineIndex: row.index, lines: lines, model: model, font: font,
                     opacity: opacity, fills: fills, lineLimit: row.kind == .current ? 3 : 2)
                .modifier(SeekOnClick(line: lines.indices.contains(row.index) ? lines[row.index] : nil, model: model))
                .accessibilityElement()
                .accessibilityLabel(row.text)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Plays from this line")
        }
    }

    private static func rows(sung: [LyricLine], frame f: LyricFrame, before: Int, after: Int) -> [Row] {
        // Number of sung lines that have started.
        let started = sung.firstIndex { $0.index > f.lineIndex } ?? sung.count
        var rows: [Row] = []
        func line(_ i: Int, _ kind: Kind, _ d: Int) -> Row {
            Row(id: "l\(sung[i].index)", index: sung[i].index, text: sung[i].text, kind: kind, distance: d)
        }

        if f.isGap {
            for i in max(0, started - before)..<started { rows.append(line(i, .past, started - i)) }
            rows.append(Row(id: "dots-\(f.id)", index: -1, text: "", kind: .dots, distance: 0))
            for i in started..<min(sung.count, started + after) { rows.append(line(i, .future, i - started + 1)) }
        } else {
            let cur = max(0, started - 1)
            for i in max(0, cur - before)..<cur { rows.append(line(i, .past, cur - i)) }
            if cur < sung.count { rows.append(line(cur, .current, 0)) }
            for i in (cur + 1)..<max(cur + 1, min(sung.count, cur + 1 + after)) { rows.append(line(i, .future, i - cur)) }
        }
        return rows
    }
}

/// A line of the card's list. The sung line's karaoke fill is the text's own colour, a gradient
/// from white to dim at the sung position, so it moves with the line as the list scrolls (a
/// separate layer over the text stayed put while the row moved).
private struct CardLine: View {
    let text: String
    let lineIndex: Int
    let lines: [LyricLine]
    @ObservedObject var model: PlayerModel
    let font: Font
    let opacity: Double
    /// Whether this line shows the fill (the sung line, where it fits on one row).
    let fills: Bool
    let lineLimit: Int
    @Environment(\.ui) private var s

    var body: some View {
        TimelineView(.animation(minimumInterval: FloaterView.frameInterval, paused: !fills || model.state != .playing)) { ctx in
            Text(text)
                .font(font)
                .tracking(-0.2 * s)
                .foregroundStyle(style(at: ctx.date))
                // Dimming is the view's opacity, which animates as a line changes role (a
                // gradient's colours don't). A sung line ends fully filled, white, so it fades
                // smoothly to the sung lines' grey.
                .opacity(fills ? 1 : opacity)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func style(at date: Date) -> LinearGradient {
        guard fills else { return LinearGradient(colors: [.white, .white], startPoint: .leading, endPoint: .trailing) }
        let f = lines.frame(at: model.position(at: date), trackDuration: model.track?.duration ?? 0, lead: PlayerModel.lineLead)
        let p = !model.karaoke ? 1 : f.lineIndex == lineIndex && !f.isGap ? f.progress : f.lineIndex > lineIndex ? 1 : 0
        // A soft edge 26 pt wide that starts before the text and ends after it.
        let e = Double(26 * s / max(1, LineMeasure.width(text, size: 22 * s)))
        let a = min(1, max(0, p * (1 + e) - e)), b = min(1, max(a, p * (1 + e)))
        let sung = Color.white, unsung = Color.white.opacity(Double(SweepLineView.unsungAlpha))
        return LinearGradient(stops: [.init(color: sung, location: 0), .init(color: sung, location: a),
                                      .init(color: unsung, location: b), .init(color: unsung, location: 1)],
                              startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - Seeking

/// Click a lyric line to play from it. The line brightens under the pointer so it reads as clickable.
private struct SeekOnClick: ViewModifier {
    let line: LyricLine?
    @ObservedObject var model: PlayerModel
    @State private var hover = false
    @Environment(\.ui) private var s

    func body(content: Content) -> some View {
        if let line {
            content
                .brightness(hover ? 0.25 : 0)
                .padding(.horizontal, 6 * s)
                .padding(.vertical, 2 * s)
                .background(RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                    .fill(.white.opacity(hover ? 0.08 : 0)))
                .padding(.horizontal, -6 * s)
                .padding(.vertical, -2 * s)
                .contentShape(Rectangle())
                .onTapGesture { model.seek(toLine: line) }
                .onHover { hover = $0 }
                .pointerStyle(.link)
                .onDisappear { hover = false }
                .animation(.easeOut(duration: 0.15), value: hover)
        } else {
            content
        }
    }
}

/// A thin timeline along the bottom of the floater, shown on hover. Click or drag to move
/// through the song; the time under the pointer shows while dragging.
private struct SeekBar: View {
    @ObservedObject var model: PlayerModel
    let inset: CGFloat
    @Environment(\.ui) private var s
    @State private var hover = false
    @State private var dragging: Double?     // fraction while the pointer is down

    var body: some View {
        let duration = model.track?.duration ?? 0
        let shown = model.hovering && duration > 0 && model.state != .notRunning && model.state != .stopped
        GeometryReader { g in
            let width = max(1, g.size.width - 2 * inset)
            TimelineView(.animation(minimumInterval: 0.25, paused: !(shown || dragging != nil))) { ctx in
                let played = duration > 0 ? (model.position(at: ctx.date) - model.offset) / duration : 0
                let p = (dragging ?? played).clamped
                let thick: CGFloat = hover || dragging != nil ? 5 : 3
                ZStack(alignment: .bottomLeading) {
                    if let d = dragging {
                        Text(clock(d * duration))
                            .font(.helvetica(11, .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.45), in: Capsule())
                            .fixedSize()
                            .offset(x: min(max(0, width * d - 18), width - 36), y: -thick - 6)
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(.white.opacity(0.9))
                            .frame(width: max(thick, width * p))
                    }
                    .frame(width: width, height: thick)
                    .padding(.bottom, 5)
                }
                .frame(width: width, height: 22, alignment: .bottomLeading)
                .contentShape(Rectangle().path(in: CGRect(x: 0, y: 10, width: width, height: 12)))
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in dragging = (v.location.x / width).clamped }
                        .onEnded { v in
                            let f = (v.location.x / width).clamped
                            dragging = nil
                            model.seek(to: f * duration + model.offset)
                        }
                )
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.15), value: thick)
                .padding(.leading, inset)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .opacity(shown || dragging != nil ? 1 : 0)
        .allowsHitTesting(shown)
        .animation(.smooth(duration: 0.3), value: shown)
        .accessibilityElement()
        .accessibilityLabel("Song position")
        .accessibilityValue(clock(model.position(at: Date()) - model.offset))
        .accessibilityAdjustableAction { dir in
            let now = model.position(at: Date())
            model.seek(to: now + (dir == .increment ? 10 : -10))
        }
    }
}

// MARK: - Skip / progress

private struct SkipChip: View {
    @ObservedObject var model: PlayerModel
    let small: Bool
    @Environment(\.ui) private var s
    @State private var hover = false

    var body: some View {
        let k: CGFloat = small ? 0.85 : 1
        Button { model.command(.next) } label: {
            HStack(spacing: 4 * s * k) {
                Text("Skip").font(.helvetica(12 * s * k, .medium))
                Image(systemName: "forward.fill").font(.system(size: 10 * s * k, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12 * s * k)
            .padding(.vertical, 7 * s * k)
            .background(.white.opacity(hover ? 0.24 : 0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct ProgressLine: View {
    let progress: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule().fill(.white.opacity(0.85))
                    .frame(width: max(g.size.height, g.size.width * progress.clamped))
            }
        }
        .animation(.linear(duration: 0.5), value: progress)
    }
}

// MARK: - Status text

@MainActor
private struct StatusMessage {
    let title: String
    let subtitle: String
    var shimmer = false

    /// nil when synced lyrics are ready to show.
    init?(_ model: PlayerModel) {
        if model.needsPermission {
            title = "Let LyricFloat see Spotify"; subtitle = "System Settings › Privacy & Security › Automation"
        } else if model.state == .notRunning {
            title = "Spotify isn’t open"; subtitle = "Lyrics show up as soon as something plays"
        } else if let t = model.track {
            title = t.name
            switch model.lyrics {
            case .synced: return nil
            case .loading, .idle: subtitle = "Finding lyrics…"; shimmer = true
            case .instrumental: subtitle = "\(t.artist) · Instrumental"
            case .plain: subtitle = "\(t.artist) · lyrics aren’t time-synced"
            case .notFound: subtitle = "\(t.artist) · no lyrics found"
            case .failed: subtitle = "Couldn’t reach the lyrics service"
            }
        } else {
            title = "Nothing playing"; subtitle = "Press play in Spotify"
        }
    }
}

// MARK: - Background

private struct BackgroundLayer: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        ZStack {
            if model.style == .glass {
                VisualEffectBlur()
                model.accent.opacity(0.10)
                LinearGradient(colors: [.black.opacity(0.10), .black.opacity(0.30)], startPoint: .leading, endPoint: .trailing)
            } else {
                Color.black
                model.accent.opacity(0.35)
                DriftingArt(image: model.art?.blurred)
                // Keep text legible: darken more when the cover is bright.
                let light = model.art?.brightness ?? 0.3
                Color.black.opacity(0.12 + 0.45 * light)
                LinearGradient(colors: [.black.opacity(0.18), .black.opacity(0.40)], startPoint: .leading, endPoint: .trailing)
                // Sheen in the cover's own colour: a white one turned dark covers flat grey.
                RadialGradient(colors: [model.accent.opacity(0.22), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
            }
        }
    }
}

/// Blurred cover that slowly drifts. Animated by Core Animation in the render server,
/// so it costs the app nothing per frame (a SwiftUI repeatForever re-renders every frame).
private struct DriftingArt: NSViewRepresentable {
    let image: NSImage?
    var animate = true

    final class View: NSView {
        let art = CALayer()
        var current: NSImage?
        var animate = true {
            didSet {
                guard animate != oldValue else { return }
                if animate { startDrift() } else { art.removeAnimation(forKey: "drift") }
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            art.contentsGravity = .resizeAspectFill
            art.opacity = 0
            layer?.addSublayer(art)
        }
        required init?(coder: NSCoder) { fatalError() }

        // AppKit doesn't call layout() for a leaf view like this one, so size the art layer
        // whenever the frame changes (and when it joins a window).
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            layoutArt()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            layoutArt()
        }
        override func layout() {
            super.layout()
            layoutArt()
        }

        private func layoutArt() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let side = max(bounds.width, bounds.height) * 1.2
            art.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            art.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
            if animate, art.animation(forKey: "drift") == nil { startDrift() }
        }

        func set(_ image: NSImage?) {
            guard image !== current else { return }
            current = image
            let fade = CABasicAnimation(keyPath: "contents")
            fade.duration = 0.8
            art.add(fade, forKey: "fade")
            art.contents = image
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = art.presentation()?.opacity ?? art.opacity
            o.duration = 0.8
            art.opacity = image == nil ? 0 : 1
            art.add(o, forKey: "opacity")
        }

        private func startDrift() {
            let from = CATransform3DRotate(CATransform3DMakeScale(1.05, 1.05, 1), -0.17, 0, 0, 1)
            var to = CATransform3DRotate(CATransform3DMakeScale(1.35, 1.35, 1), 0.24, 0, 0, 1)
            to = CATransform3DTranslate(to, 50, -10, 0)
            let a = CABasicAnimation(keyPath: "transform")
            // Core Animation needs transforms boxed as NSValue; a bare Swift struct is silently ignored.
            a.fromValue = NSValue(caTransform3D: from)
            a.toValue = NSValue(caTransform3D: to)
            a.duration = 14
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.isRemovedOnCompletion = false
            art.add(a, forKey: "drift")
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ v: View, context: Context) {
        v.animate = animate
        v.set(image)
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Pieces

private struct Thumb: View {
    let art: NSImage?
    let playing: Bool
    let size: CGFloat
    var radius: CGFloat? = nil

    var body: some View {
        let radius = self.radius ?? size * 0.23
        ZStack {
            if let art {
                Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Color.white.opacity(0.08)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.33, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        // A tight shadow: a wide one spread over the window's end and read as a dark frame.
        .shadow(color: .black.opacity(0.3), radius: min(6, size * 0.05), y: min(2, size * 0.02))
        .scaleEffect(playing ? 1 : 0.86)
        .animation(.smooth(duration: 0.45), value: playing)
    }
}

/// When the beat bars fill an instrumental break, from the intro to the moment the next line comes
/// in: whenever the visualizer is on. Until sound arrives they rest in a slow wave.
enum BeatGate {
    static func open(_ f: LyricFrame, enabled: Bool) -> Bool { enabled && f.isGap }
}

private struct Expand: ViewModifier {
    let sx: CGFloat
    let sy: CGFloat
    let opacity: Double
    func body(content: Content) -> some View {
        content.scaleEffect(x: sx, y: sy, anchor: .leading).opacity(opacity)
    }
}

extension AnyTransition {
    /// Bars grow out from the start of the line, sideways and up/down, then fold back.
    static var beatExpand: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: Expand(sx: 0.08, sy: 0.15, opacity: 0), identity: Expand(sx: 1, sy: 1, opacity: 1)),
            removal: .modifier(active: Expand(sx: 1, sy: 0.1, opacity: 0), identity: Expand(sx: 1, sy: 1, opacity: 1))
        )
    }
}

/// Bars that redraw every frame while playing (for places without their own timeline).
private struct LiveBeat: View {
    @ObservedObject var model: PlayerModel
    let barWidth: CGFloat
    let spacing: CGFloat

    var body: some View {
        if model.beats {
            TimelineView(.animation(minimumInterval: FloaterView.frameInterval, paused: model.state != .playing)) { _ in
                let levels = AudioBeat.shared.levels()
                BeatBars(levels: levels.hasSignal ? levels : AudioBeat.Levels(), barWidth: barWidth, spacing: spacing)
            }
        }
    }
}

/// Frequency bars, lows on the left, drawn in one Canvas pass so they stay crisp and cheap.
/// Bars grow from the centre line and kick taller and brighter on each detected beat.
private struct BeatBars: View {
    let levels: AudioBeat.Levels
    let barWidth: CGFloat
    let spacing: CGFloat
    /// The frame's time, for the resting wave; nil draws silence flat.
    var date: Date? = nil
    var kick = true

    var body: some View {
        Canvas { ctx, size in
            let count = max(4, Int((size.width + spacing) / (barWidth + spacing)))
            let bands = levels.bands
            let last = Float(bands.count - 1)
            let live = levels.hasSignal
            let beat = live && self.kick ? CGFloat(levels.beat) : 0
            let kick = 1 + 0.3 * beat
            let t = date?.timeIntervalSinceReferenceDate ?? 0
            for i in 0..<count {
                let v: CGFloat
                if live {
                    let fb = Float(i) / Float(max(1, count - 1)) * last
                    let b0 = Int(fb), b1 = min(b0 + 1, bands.count - 1)
                    v = CGFloat(bands[b0] + (bands[b1] - bands[b0]) * (fb - Float(b0)))
                } else {
                    // No sound yet (or paused): a low, slow wave rather than dead dots.
                    v = date == nil ? 0 : 0.07 * CGFloat(0.5 + 0.5 * sin(t * 2.4 - Double(i) * 0.38))
                }
                let h = min(size.height, max(barWidth, size.height * (0.1 + 0.9 * v) * kick))
                let rect = CGRect(x: CGFloat(i) * (barWidth + spacing), y: (size.height - h) / 2,
                                  width: barWidth, height: h)
                // Each kick also brightens the bars for a moment, so the beat reads at a glance.
                ctx.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                         with: .color(.white.opacity(min(1, 0.32 + 0.68 * Double(v) + 0.25 * Double(beat)))))
            }
        }
    }
}

/// Instrumental break: three dots that fill and breathe.
private struct GapDots: View {
    let progress: Double
    let accent: Color
    @Environment(\.ui) private var s

    var body: some View {
        let breath = 1 + 0.08 * sin(progress * .pi * 10)
        HStack(spacing: 9 * s) {
            ForEach(0..<3, id: \.self) { i in
                let fill = (progress * 3 - Double(i)).clamped
                Circle()
                    .fill(.white.opacity(0.25 + 0.75 * fill))
                    .frame(width: 10 * s, height: 10 * s)
                    .scaleEffect(0.8 + 0.3 * fill)
                    .shadow(color: accent.opacity(fill * 0.9), radius: 6 * s)
            }
        }
        .scaleEffect(breath, anchor: .leading)
        .frame(height: 32 * s)
    }
}

private struct Message: View {
    let title: String
    let subtitle: String?
    var shimmer = false
    @State private var pulse = false
    @Environment(\.ui) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            Text(title)
                .font(.helvetica(20 * s, .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.helvetica(13 * s, .regular))
                    .foregroundStyle(.white.opacity(shimmer && pulse ? 0.3 : 0.55))
                    .lineLimit(1)
            }
        }
        .onAppear {
            if shimmer { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } }
        }
    }
}

// MARK: - Controls

private struct HoverControls: View {
    @ObservedObject var model: PlayerModel
    let layout: FloaterLayout
    @Environment(\.ui) private var s
    @Environment(\.metrics) private var m

    var body: some View {
        let k = m.control / 34
        let transport = HStack(spacing: 2) {
            ControlButton(symbol: "backward.fill", size: 13 * k, diameter: m.control, label: "Previous track") {
                model.command(.previous)
            }
            ControlButton(symbol: model.state == .playing ? "pause.fill" : "play.fill", size: 17 * k, diameter: m.control,
                          label: model.state == .playing ? "Pause" : "Play") {
                model.command(.playPause)
            }
            ControlButton(symbol: "forward.fill", size: 13 * k, diameter: m.control, label: "Next track") {
                model.command(.next)
            }
        }
        .padding(m.controlPadding)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
        // Spotify closed: nothing to play, but the window can still be closed.
        .opacity(model.state == .notRunning ? 0 : 1)
        .allowsHitTesting(model.state != .notRunning)

        let controls = HStack(spacing: m.closeGap) {
            transport
            CloseButton(diameter: m.closeSize) { model.close() }
        }

        Group {
            if layout == .card {
                // Vertically centred on the header artwork.
                controls
                    .padding(.top, m.p + (m.thumb - m.controlsHeight) / 2)
                    .padding(.trailing, m.p)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else {
                controls
                    .padding(.trailing, layout == .compact ? m.p : m.p)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
        .opacity(model.hovering ? 1 : 0)
        .offset(x: model.hovering ? 0 : 8)
        .allowsHitTesting(model.hovering)
        .animation(.smooth(duration: 0.3), value: model.hovering)
    }
}

private struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let diameter: CGFloat
    var label: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(.white.opacity(hover ? 0.16 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

/// Hides the floater (same as ⌥⌘L or Hide Lyrics in the menu bar; either brings it back).
/// Its own small glass circle, apart from the transport, so it's never hit by mistake.
private struct CloseButton: View {
    let diameter: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: diameter * 0.36, weight: .bold))
                .foregroundStyle(.white.opacity(hover ? 1 : 0.8))
                .frame(width: diameter, height: diameter)
                .background(.ultraThinMaterial, in: Circle())
                .background(Circle().fill(.white.opacity(hover ? 0.18 : 0)))
                .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Hide lyrics. Press ⌥⌘L or use the menu bar icon to bring them back.")
        .accessibilityLabel("Hide lyrics")
        .onHover { hover = $0 }
    }
}

// MARK: - Transitions

/// One step of a scroll, `p` of the way from in place (0) to `y` away (1). The fade runs ahead of
/// the motion by `fadeLead` (1 = together), so a line moving off clears before the next one
/// reaches it.
private struct ScrollStep: ViewModifier, Animatable {
    var p: CGFloat
    let y: CGFloat
    let scale: CGFloat
    let opacity: Double
    let blur: CGFloat
    let fadeLead: Double
    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }
    func body(content: Content) -> some View {
        let t = min(1, max(0, Double(p)))
        let fade = 1 - pow(1 - t, fadeLead)
        content
            .scaleEffect(1 - (1 - scale) * p, anchor: .leading)
            .offset(y: y * p)
            .blur(radius: blur * p)
            .opacity(1 - (1 - opacity) * fade)
    }
}

extension AnyTransition {
    /// A line change as one scroll: the new line comes up from `rise` below, growing from `from`
    /// of its size and `fade` of its opacity, while the old one rises its whole height (`leave`) and is gone within the
    /// first part of the move, so lines on several rows never show through each other.
    static func lyricScroll(rise: CGFloat, from: CGFloat, fade: Double, leave: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: ScrollStep(p: 1, y: rise, scale: from, opacity: fade, blur: 0, fadeLead: 1),
                                 identity: ScrollStep(p: 0, y: rise, scale: from, opacity: fade, blur: 0, fadeLead: 1)),
            removal: .modifier(active: ScrollStep(p: 1, y: -leave, scale: 0.94, opacity: 0, blur: 0, fadeLead: 7),
                               identity: ScrollStep(p: 0, y: -leave, scale: 0.94, opacity: 0, blur: 0, fadeLead: 7))
        )
    }
}
