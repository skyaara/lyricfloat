import AppKit
import SwiftUI

/// Every size follows the window. Medium is as large as the window holds with the next line shown
/// under the sung one; Small is four-fifths of that; Large drops the next line so the sung line
/// grows into its space.
enum TextSize: String, CaseIterable {
    case small, medium, large
    var title: String { rawValue.capitalized }
    /// Share of the largest size that fits.
    var factor: CGFloat { self == .small ? 0.8 : 1 }
    /// Whether the bar shows the next line under the sung one.
    var showsNext: Bool { self != .large }
    /// The lyric list's scale relative to its design size for the window.
    var cardFactor: CGFloat {
        switch self {
        case .small: return 0.85
        case .medium: return 1
        case .large: return 1.2
        }
    }

    /// A saved setting; "window" (Scale with Window, before 1.0.3) was what Medium is now.
    init(saved: String?) { self = TextSize(rawValue: saved ?? "") ?? .medium }
}

enum FloaterStyle: String, CaseIterable {
    case album, glass
    var title: String { self == .album ? "Album Colors" : "Frosted Glass" }
}

/// Hears Spotify announce each play, pause, seek and track change. AppKit holds distributed
/// notifications back while an app is in the background, which LyricFloat always is, unless the
/// observer asks for immediate delivery; only the selector-based API can ask for that.
private final class SpotifyWatcher: NSObject {
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)),
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    @objc private func playbackChanged(_ note: Notification) {
        let changed = self.changed
        Task { @MainActor in changed() }
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var state: PlaybackState = .notRunning
    @Published private(set) var track: TrackInfo?
    @Published private(set) var lyrics: LyricsState = .idle {
        didSet { scheduleLyricStep() }
    }
    /// Goes up whenever the link between the wall clock and the playback position changes
    /// (play, pause, seek, drift correction, sync nudge). Animations timed against the old link
    /// are re-timed when they see a new value.
    @Published private(set) var clock = 0
    /// Goes up at each moment the lyric on screen has to change (a new line, a break starting),
    /// so views redraw then instead of checking every frame.
    @Published private(set) var lyricStep = 0
    @Published private(set) var art: ArtworkBundle?
    @Published private(set) var needsPermission = false
    @Published var hovering = false

    /// How early a new lyric line appears, so its entrance animation lands on the first sung word.
    static let lineLead = 0.3

    /// Largest sync nudge either way; anything beyond this is a wrong match, not a timing issue.
    static let maxOffset = 10.0

    @Published var offset: Double {
        didSet {
            let c = min(Self.maxOffset, max(-Self.maxOffset, offset.isNaN ? 0 : offset))
            if c != offset { offset = c }   // assigning inside didSet doesn't re-enter it
            defaults.set(c, forKey: "syncOffset")
            clockChanged()
        }
    }
    @Published var karaoke: Bool {
        didSet { defaults.set(karaoke, forKey: "karaoke") }
    }
    /// Live beat bars in instrumental parts (taps Spotify's audio; needs System Audio Recording permission).
    @Published var beats: Bool {
        didSet {
            defaults.set(beats, forKey: "beats")
            if !beats { AudioBeat.shared.stop() }
        }
    }
    /// How large the lyrics are within the window.
    @Published var textSize: TextSize {
        didSet { defaults.set(textSize.rawValue, forKey: "textSize") }
    }

    @Published var style: FloaterStyle {
        didSet { defaults.set(style.rawValue, forKey: "style") }
    }

    /// Set by the app: hides the floater (the close button on the floater calls this).
    var onClose: (() -> Void)?
    func close() { onClose?() }

    private let defaults: UserDefaults
    private let lyricsLoader: (TrackInfo) async -> LyricsState
    private let artworkLoader: (String) async -> ArtworkBundle?
    /// Moves Spotify to a position (seconds); swapped out in tests.
    private let seeker: (Double, @escaping @MainActor () -> Void) -> Void

    init(defaults: UserDefaults = .standard,
         lyricsLoader: @escaping (TrackInfo) async -> LyricsState = { await LyricsService.shared.lyrics(for: $0) },
         artworkLoader: @escaping (String) async -> ArtworkBundle? = { await Artwork.load($0) },
         seeker: @escaping (Double, @escaping @MainActor () -> Void) -> Void = { Spotify.shared.seek(to: $0, $1) }) {
        self.defaults = defaults
        self.seeker = seeker
        self.lyricsLoader = lyricsLoader
        self.artworkLoader = artworkLoader
        let savedOffset = defaults.double(forKey: "syncOffset")
        offset = savedOffset.isNaN ? 0 : min(Self.maxOffset, max(-Self.maxOffset, savedOffset))
        karaoke = defaults.object(forKey: "karaoke") as? Bool ?? true
        beats = defaults.object(forKey: "beats") as? Bool ?? true
        textSize = TextSize(saved: defaults.string(forKey: "textSize"))
        style = FloaterStyle(rawValue: defaults.string(forKey: "style") ?? "") ?? .album
    }

    /// Short description of the lyrics state, for the diagnostics log.
    var lyricsSummary: String {
        switch lyrics {
        case .idle: return "idle"
        case .loading: return "loading"
        case .synced(let lines, let words): return "synced(\(lines.count)\(words ? ",words" : ""))"
        case .plain: return "plain"
        case .instrumental: return "instrumental"
        case .notFound: return "notFound"
        case .failed: return "failed"
        }
    }

    var accent: Color { Color(nsColor: art?.accent ?? NSColor(srgbRed: 0.62, green: 0.52, blue: 1, alpha: 1)) }

    private var anchorPosition = 0.0
    private var anchorDate = Date()
    // Small drift between our clock and Spotify's is eased in over `slewDuration` instead of
    // snapping, so the karaoke fill never visibly jumps.
    private var slew = 0.0
    private var slewStart = Date.distantPast
    private let slewDuration = 0.8
    private var timer: Timer?
    private var artCache: [String: ArtworkBundle] = [:]
    private var artOrder: [String] = []          // least recently used first
    static let artCacheLimit = 8

    /// False while the floater is hidden: nothing is drawn, so Spotify is checked less often
    /// and the audio tap is released. Set by the app.
    var visible = true {
        didSet {
            guard visible != oldValue else { return }
            if visible { pollNow() } else if DemoPlayer.shared == nil { AudioBeat.shared.stop() }
        }
    }

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var spotifyWatcher: SpotifyWatcher?
    /// Diagnostics: how many playback announcements Spotify has sent.
    private(set) var spotifyEvents = 0

    func start() {
        poll()
        // The timer ticks fast, but only polls as often as `pollInterval` says.
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        guard DemoPlayer.shared == nil else { return }

        // Spotify announces every play, pause, seek and track change. Polling right then shows a
        // new song at once instead of at the next timer poll.
        let now: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.pollNow() }
        }
        spotifyWatcher = SpotifyWatcher { [weak self] in
            self?.spotifyEvents += 1
            self?.pollNow()
        }
        // Spotify opening or quitting, and the Mac waking up.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == Spotify.bundleID { now(note) }
            }))
        }
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: now)))
    }

    /// Seconds between polls. Playing needs a steady clock; the last seconds of a song are polled
    /// faster so the next one is picked up almost immediately. Everything else (paused, stopped,
    /// Spotify closed, floater hidden) only waits for a change, which Spotify also announces.
    static func pollInterval(state: PlaybackState, remaining: Double, visible: Bool) -> Double {
        guard visible else { return 2 }
        guard state == .playing else { return 1 }
        return remaining < 3 ? 0.2 : 0.5
    }

    private func tick() {
        let now = Date()
        let interval = Self.pollInterval(state: state, remaining: remaining(at: now), visible: visible)
        if now.timeIntervalSince(pollStarted) >= interval - 0.01 { poll() }
        retryLyricsIfDue(now: now)
        catchUpLyrics()

        // Keep the audio tap attached to Spotify (its audio helper can restart between songs).
        if now.timeIntervalSince(lastTapCheck) > 2 {
            lastTapCheck = now
            if DemoPlayer.shared != nil { /* the demo player feeds the bars itself */ }
            else if beats && visible && state == .playing { AudioBeat.shared.ensureRunning() }
            else if state == .notRunning { AudioBeat.shared.stop() }
        }
    }
    private var lastTapCheck = Date.distantPast

    func remaining(at date: Date) -> Double {
        max(0, (track?.duration ?? 0) - position(at: date))
    }

    /// Playback position, interpolated between polls so the sweep runs at the display's frame rate.
    func position(at date: Date) -> Double {
        rawPosition(at: date) + offset
    }

    private func rawPosition(at date: Date) -> Double {
        guard state == .playing else { return anchorPosition }
        let k = min(1, max(0, date.timeIntervalSince(slewStart) / slewDuration))
        let eased = k * k * (3 - 2 * k)                       // smoothstep: no jump, no sudden speed change
        return anchorPosition + date.timeIntervalSince(anchorDate) + slew * eased
    }

    enum Command { case playPause, next, previous }

    func command(_ c: Command) {
        let done: @MainActor () -> Void = { [weak self] in self?.poll() }
        if let demo = DemoPlayer.shared {
            switch c {
            case .playPause: demo.playPause()
            case .next: demo.next()
            case .previous: demo.previous()
            }
            return done()
        }
        switch c {
        case .playPause: Spotify.shared.playPause(done)
        case .next: Spotify.shared.next(done)
        case .previous: Spotify.shared.previous(done)
        }
    }

    /// How far before a line's first word a click on that line lands, so the word isn't clipped.
    static let seekLead = 0.15

    /// Where a seek went, and until when polls that disagree with it are taken as sampled before
    /// Spotify got there (they would otherwise snap the lyrics back for a moment).
    private var seekTarget: Double?
    private var seekFrom = 0.0
    private var seekGuardUntil = Date.distantPast
    /// Counts seeks. Seeks and polls run on Spotify's one queue, so a poll sent before the latest
    /// seek sampled Spotify before it moved: only its play/pause state is used.
    private var seekGeneration = 0

    /// Jumps to `lyricTime` on the lyrics' clock (the sync nudge is taken off for Spotify).
    func seek(to lyricTime: Double) {
        guard state != .notRunning, let duration = track?.duration, duration > 0 else { return }
        let raw = min(max(0, lyricTime - offset), max(0, duration - 0.5))
        seekFrom = rawPosition(at: Date())
        // Move our own clock at once so the lyrics follow the click without waiting for Spotify.
        anchorPosition = raw
        anchorDate = Date()
        slew = 0
        seekTarget = raw
        seekGeneration &+= 1
        seekGuardUntil = Date().addingTimeInterval(1.5)
        clockChanged()
        lyricStep &+= 1
        let done: @MainActor () -> Void = { [weak self] in self?.pollNow() }
        if let demo = DemoPlayer.shared {
            demo.seek(to: raw)
            return done()
        }
        seeker(raw, done)
    }

    /// Jumps to just before the line's first word.
    func seek(toLine line: LyricLine) {
        seek(to: max(0, line.start - Self.seekLead))
    }

    private var polling = false
    private var pollAgain = false
    private var pollStarted = Date.distantPast

    /// Polls right away; if a poll is already in flight, runs another as soon as it returns
    /// (the one in flight may have sampled Spotify just before the change).
    func pollNow() {
        if polling, Date().timeIntervalSince(pollStarted) <= 5 { pollAgain = true } else { poll() }
    }

    // Diagnostics: when the lyrics last redrew and the last poll finished.
    private(set) var lastFrame = Date.distantPast
    private(set) var lastPollDone = Date.distantPast
    private(set) var lastPollMs = 0.0
    func noteFrame(_ d: Date) {
        // Diagnostics: how far the lyrics clock moved between frames beyond real time passing.
        let p = position(at: d)
        if state == .playing, let lp = lastFramePos, d > lastFrame, d.timeIntervalSince(lastFrame) < 0.25 {
            maxClockJump = max(maxClockJump, abs((p - lp) - d.timeIntervalSince(lastFrame)))
        }
        lastFramePos = p
        lastFrame = d
    }
    private var lastFramePos: Double?
    var maxClockJump = 0.0
    private(set) var drawnLine = -9
    func noteDrawn(_ id: Int) { drawnLine = id }
    /// The line that should be on screen right now (independent of SwiftUI), for diagnostics.
    var expectedLine: Int {
        guard case .synced(let lines, _) = lyrics else { return -9 }
        return lines.frame(at: position(at: Date()), trackDuration: track?.duration ?? 0, lead: Self.lineLead).id
    }
    private(set) var lastProbe = Date.distantPast
    func noteProbe(_ d: Date) { lastProbe = d }

    func poll() {
        // Skip if a poll is in flight, unless it has clearly hung.
        guard !polling || Date().timeIntervalSince(pollStarted) > 5 else { return }
        if let demo = DemoPlayer.shared {
            pollStarted = Date()
            lastPollDone = pollStarted
            return apply(demo.snapshot())
        }
        polling = true
        pollStarted = Date()
        let generation = seekGeneration
        Spotify.shared.poll(knownID: track?.id) { [weak self] snap in
            guard let self else { return }
            self.lastPollDone = Date()
            self.lastPollMs = Date().timeIntervalSince(self.pollStarted) * 1000
            self.polling = false
            if generation == self.seekGeneration {
                self.apply(snap)
            } else if !snap.failed, snap.trackID == self.track?.id, snap.state != self.state {
                withAnimation(.easeInOut(duration: 0.35)) { self.state = snap.state }
            }
            if self.pollAgain {
                self.pollAgain = false
                self.poll()
            }
        }
    }

    /// Folds one Spotify poll into the model. Internal so tests can drive it.
    func apply(_ snap: SpotifySnapshot) {
        if needsPermission != snap.permissionDenied { needsPermission = snap.permissionDenied }
        if snap.failed { return }   // Spotify was busy; don't flash "Nothing playing"

        if snap.trackID != track?.id {
            // Track changed; metadata comes with the snapshot (nil when stopped).
            if snap.trackID == nil || snap.track != nil { trackChanged(to: snap.track) }
        }

        let at = snap.sampledAt
        if let target = seekTarget {
            // Stale if it's nearer where playback was than where it went (both move on while playing).
            let moved = snap.state == .playing ? max(0, at.timeIntervalSince(anchorDate)) : 0
            if at < seekGuardUntil, snap.trackID == track?.id,
               abs(snap.position - (seekFrom + moved)) < abs(snap.position - (target + moved)) {
                // Sampled before Spotify reached the new spot: keep our clock, take only the state.
                if snap.state != state { withAnimation(.easeInOut(duration: 0.35)) { state = snap.state } }
                return
            }
            seekTarget = nil
        }
        let predicted = rawPosition(at: at)
        let error = snap.position - predicted
        var retimed = false
        if snap.state != state || abs(error) > 1.0 {
            // Play/pause, seek or new song: jump straight there.
            anchorPosition = snap.position
            anchorDate = at
            slew = 0
            retimed = true
        } else if abs(error) > 0.03 {
            // Ordinary drift: continue from where we are and ease the difference in.
            anchorPosition = predicted
            anchorDate = at
            slew = error
            slewStart = at
            retimed = true
        }
        if snap.state != state {
            withAnimation(.easeInOut(duration: 0.35)) { state = snap.state }
        }
        if retimed { clockChanged() }
    }

    // MARK: Lyric steps

    private var stepTimer: Timer?

    /// Safety net for the step timer: if the line on screen isn't the one that should be (a timer
    /// that fired late or was lost, say across sleep), redraw now and re-arm. Internal for tests.
    func catchUpLyrics() {
        guard visible, state == .playing, case .synced = lyrics, drawnLine != expectedLine else { return }
        lyricStep &+= 1
        scheduleLyricStep()
    }

    private func clockChanged() {
        clock &+= 1
        scheduleLyricStep()
    }

    /// Arms a one-shot timer for the next moment the lyric on screen changes. Re-armed whenever
    /// the lyrics, the playback state or the clock change, and after each time it fires.
    private func scheduleLyricStep() {
        stepTimer?.invalidate()
        stepTimer = nil
        guard state == .playing, case .synced(let lines, _) = lyrics else { return }
        let pos = position(at: Date())
        guard let target = lines.nextChange(after: pos, trackDuration: track?.duration ?? 0, lead: Self.lineLead) else { return }
        // A drift correction can leave us a few ms short when the timer fires; it is then simply
        // armed again for the same change.
        let t = Timer(timeInterval: max(0.004, target - pos), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lyricStep &+= 1
                self.scheduleLyricStep()
            }
        }
        t.tolerance = 0
        RunLoop.main.add(t, forMode: .common)
        stepTimer = t
    }

    private func trackChanged(to newTrack: TrackInfo?) {
        let demo = DemoSong.current
        let newTrack = demo.flatMap { d in newTrack.map { d.applied(to: $0) } } ?? newTrack
        track = newTrack
        // The song that was skipped no longer needs its lyrics: stop that lookup.
        lyricsTask?.cancel()
        lyricsTask = nil
        lyricsAttempts = 0
        nextLyricsRetry = .distantFuture
        guard let t = newTrack else {
            lyrics = .idle
            return
        }
        if demo == nil, !t.isSong {
            lyrics = .notFound      // an ad or a podcast episode: nothing to look up
        } else {
            lyrics = .loading
            loadLyrics(for: t)
        }
        if let cached = artCache[t.id] {
            touchArt(t.id)
            withAnimation(.easeInOut(duration: 0.6)) { art = cached }
        } else if t.artworkURL.isEmpty {
            withAnimation(.easeInOut(duration: 0.6)) { art = nil }   // local file: don't keep the last cover
        } else {
            let loadArt = artworkLoader
            Task { [weak self] in
                let bundle = await loadArt(t.artworkURL)
                guard let self, let bundle else { return }
                self.remember(bundle, for: t.id)
                guard self.track?.id == t.id else { return }
                withAnimation(.easeInOut(duration: 0.8)) { self.art = bundle }
            }
        }
    }

    // MARK: Lyrics

    private var lyricsTask: Task<Void, Never>?
    private var lyricsAttempts = 0
    private var nextLyricsRetry = Date.distantFuture
    /// Waits between tries when the lyrics service can't be reached, then once a minute.
    static let lyricsRetryDelays: [Double] = [3, 8, 20, 45]
    static func lyricsRetryDelay(afterAttempt n: Int) -> Double {
        n >= 1 && n <= lyricsRetryDelays.count ? lyricsRetryDelays[n - 1] : 60
    }

    private func loadLyrics(for t: TrackInfo) {
        let demo = DemoSong.current
        let load = lyricsLoader
        nextLyricsRetry = .distantFuture        // nothing to retry while this lookup runs
        lyricsTask = Task { [weak self] in
            var result = if let demo { demo.state } else { await load(t) }
            guard let self, !Task.isCancelled, self.track?.id == t.id else { return }
            // Dev aids for screenshots.
            let env = ProcessInfo.processInfo.environment
            if env["LYRICFLOAT_FORCE_NOLYRICS"] == "1" { result = .notFound }
            if env["LYRICFLOAT_FORCE_GAP"] == "1" {
                result = .synced([LyricLine(index: 0, start: 0, end: nil, text: "", words: []),
                                  LyricLine(index: 1, start: t.duration - 1, end: nil, text: "Outro", words: [])],
                                 wordSynced: false)
            }
            if result == .failed {
                self.lyricsAttempts += 1
                self.nextLyricsRetry = Date().addingTimeInterval(Self.lyricsRetryDelay(afterAttempt: self.lyricsAttempts))
            }
            guard self.lyrics != result else { return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { self.lyrics = result }
        }
    }

    /// The lookup failed (offline, service down): try again while the same song is still on,
    /// keeping the "offline" message up meanwhile. Internal so tests can drive it.
    func retryLyricsIfDue(now: Date = Date()) {
        guard lyrics == .failed, let t = track, now >= nextLyricsRetry else { return }
        loadLyrics(for: t)
    }

    private func remember(_ bundle: ArtworkBundle, for id: String) {
        artCache[id] = bundle
        touchArt(id)
        while artOrder.count > Self.artCacheLimit, let drop = artOrder.first(where: { $0 != track?.id }) {
            artOrder.removeAll { $0 == drop }
            artCache[drop] = nil
        }
    }

    private func touchArt(_ id: String) {
        artOrder.removeAll { $0 == id }
        artOrder.append(id)
    }

    var cachedArtCount: Int { artCache.count }
}
