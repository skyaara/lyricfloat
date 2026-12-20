import AppKit
import Foundation
import Testing
@testable import LyricFloat

// MARK: - Spotify AppleScript results

@Suite struct SpotifyParsingTests {
    func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let l = NSAppleEventDescriptor.list()
        for (i, d) in items.enumerated() { l.insert(d, at: i + 1) }
        return l
    }
    func str(_ s: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: s) }
    func num(_ d: Double) -> NSAppleEventDescriptor { NSAppleEventDescriptor(double: d) }
    func int(_ i: Int32) -> NSAppleEventDescriptor { NSAppleEventDescriptor(int32: i) }
    let now = Date(timeIntervalSince1970: 1000)

    @Test func playing() {
        let s = Spotify.snapshot(quick: list([str("playing"), num(42.5), str("spotify:track:1")]), sampledAt: now)
        #expect(s.state == .playing && s.position == 42.5 && s.trackID == "spotify:track:1")
        #expect(s.sampledAt == now && !s.failed && !s.permissionDenied && s.track == nil)
    }

    @Test func paused() {
        let s = Spotify.snapshot(quick: list([str("paused"), int(7), str("spotify:track:1")]), sampledAt: now)
        #expect(s.state == .paused && s.position == 7)
    }

    @Test func stoppedAndMalformed() {
        #expect(Spotify.snapshot(quick: list([str("stopped")]), sampledAt: now).state == .stopped)
        #expect(Spotify.snapshot(quick: list([]), sampledAt: now).state == .stopped)
        #expect(Spotify.snapshot(quick: list([str("playing"), num(1)]), sampledAt: now).state == .stopped)
        #expect(Spotify.snapshot(quick: list([str("playing"), num(1), str("")]), sampledAt: now).state == .stopped)
        #expect(Spotify.snapshot(quick: str("garbage"), sampledAt: now).state == .stopped)
    }

    @Test func badPositionsAreClamped() {
        #expect(Spotify.snapshot(quick: list([str("playing"), num(-3), str("id")]), sampledAt: now).position == 0)
        #expect(Spotify.snapshot(quick: list([str("playing"), num(.nan), str("id")]), sampledAt: now).position == 0)
    }

    @Test func errors() {
        let denied = Spotify.snapshot(errorCode: -1743)
        #expect(denied.permissionDenied && !denied.failed)
        for code in [-600, -1712, -1728, 0] {
            let s = Spotify.snapshot(errorCode: code)
            #expect(s.failed && !s.permissionDenied, "code \(code)")
        }
    }

    @Test func trackMetadata() {
        let t = Spotify.track(from: list([str("spotify:track:9"), str("Name"), str("Artist"), str("Album"),
                                          int(215_000), str("https://i.scdn.co/x")]))
        #expect(t == TrackInfo(id: "spotify:track:9", name: "Name", artist: "Artist", album: "Album",
                               duration: 215, artworkURL: "https://i.scdn.co/x"))
        // Duration as a real, empty artwork (local files).
        let local = Spotify.track(from: list([str("spotify:local:a:b:c:1"), str("c"), str("a"), str("b"), num(61_500), str("")]))
        #expect(local?.duration == 61.5 && local?.artworkURL == "")
        #expect(Spotify.track(from: list([str("id"), str("only two")])) == nil)
        #expect(Spotify.track(from: list([str(""), str(""), str(""), str(""), int(0), str("")])) == nil)
    }
}

// MARK: - Player model

@MainActor
@Suite(.serialized) struct PlayerModelTests {
    let defaults: UserDefaults
    init() {
        let name = "LyricFloatTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    static let track = TrackInfo(id: "spotify:track:a", name: "A", artist: "X", album: "Y", duration: 180, artworkURL: "")
    static let other = TrackInfo(id: "spotify:track:b", name: "B", artist: "X", album: "Y", duration: 120, artworkURL: "")
    static let synced = LyricsState.synced([LyricLine(index: 0, start: 0, end: nil, text: "hi", words: [])], wordSynced: false)

    func model(lyrics: @escaping (TrackInfo) async -> LyricsState = { _ in PlayerModelTests.synced },
               seeker: @escaping (Double, @escaping @MainActor () -> Void) -> Void = { _, _ in }) -> PlayerModel {
        PlayerModel(defaults: defaults, lyricsLoader: lyrics, artworkLoader: { _ in nil }, seeker: seeker)
    }

    func snap(_ state: PlaybackState, _ pos: Double, _ track: TrackInfo? = track, at: Date, withMeta: Bool = true) -> SpotifySnapshot {
        SpotifySnapshot(state: state, position: pos, trackID: track?.id, track: withMeta ? track : nil, sampledAt: at)
    }

    func waitFor(_ cond: @MainActor () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func startsIdle() {
        let m = model()
        #expect(m.state == .notRunning && m.track == nil && m.lyrics == .idle && !m.needsPermission)
    }

    @Test func newTrackLoadsLyrics() async {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        #expect(m.state == .playing && m.track == Self.track && m.lyrics == .loading)
        await waitFor { m.lyrics == Self.synced }
        #expect(m.lyrics == Self.synced)
    }

    @Test func positionRunsBetweenPolls() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        #expect(abs(m.position(at: t0.addingTimeInterval(1.5)) - 11.5) < 1e-6)
        #expect(abs(m.remaining(at: t0) - 170) < 1e-6)
    }

    @Test func seekMovesClockAtOnceAndAsksSpotify() {
        var asked: [Double] = []
        let m = model(seeker: { t, _ in asked.append(t) })
        m.offset = 0.5                       // lyrics run half a second ahead of Spotify
        let t0 = Date()
        m.apply(snap(.paused, 10, at: t0))
        m.seek(to: 60.5)
        #expect(asked == [60])               // the nudge is taken off for Spotify
        #expect(abs(m.position(at: Date()) - 60.5) < 1e-6)
    }

    @Test func seekToLineLandsJustBeforeItsFirstWord() {
        var asked: [Double] = []
        let m = model(seeker: { t, _ in asked.append(t) })
        m.apply(snap(.paused, 10, at: Date()))
        m.seek(toLine: LyricLine(index: 3, start: 42, end: nil, text: "x", words: []))
        #expect(asked.count == 1 && abs(asked[0] - (42 - PlayerModel.seekLead)) < 1e-9)
    }

    @Test func seekIsClampedToTheSong() {
        var asked: [Double] = []
        let m = model(seeker: { t, _ in asked.append(t) })
        m.apply(snap(.paused, 10, at: Date()))
        m.seek(to: -5)
        m.seek(to: 9999)
        #expect(asked.first == 0)
        #expect(asked.last == Self.track.duration - 0.5)
    }

    @Test func pollFromBeforeSeekDoesNotSnapBack() {
        let m = model()
        m.apply(snap(.paused, 10, at: Date()))
        m.seek(to: 90)
        m.apply(snap(.paused, 10, at: Date()))    // sampled before Spotify moved
        #expect(abs(m.position(at: Date()) - 90) < 1e-6)
        m.apply(snap(.paused, 92, at: Date()))    // Spotify got there (and moved on)
        #expect(abs(m.position(at: Date()) - 92) < 1e-6)
    }

    @Test func pollFromBeforeSeekDoesNotSnapBackWhilePlaying() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        m.seek(to: 90)
        m.apply(snap(.playing, 10.2, at: Date()))   // sampled before Spotify moved
        #expect(abs(m.position(at: Date()) - 90) < 0.5)
        m.apply(snap(.playing, 92, at: Date()))     // Spotify got there (and moved on)
        #expect(abs(m.position(at: Date()) - 92) < 0.1)
    }

    @Test func seekDoesNothingWithoutASong() {
        var asked: [Double] = []
        let m = model(seeker: { t, _ in asked.append(t) })
        m.seek(to: 30)
        #expect(asked.isEmpty)
    }

    @Test func pauseFreezesPosition() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        m.apply(snap(.paused, 12, at: t0.addingTimeInterval(2)))
        #expect(m.state == .paused)
        #expect(m.position(at: t0.addingTimeInterval(60)) == 12)
    }

    @Test func seekJumpsImmediately() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        m.apply(snap(.playing, 90, at: t0.addingTimeInterval(0.5)))
        #expect(abs(m.position(at: t0.addingTimeInterval(0.5)) - 90) < 1e-6)
    }

    @Test func smallDriftIsEasedInNotSnapped() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        let t1 = t0.addingTimeInterval(1)
        m.apply(snap(.playing, 11.3, at: t1))                       // 0.3 s ahead of our clock
        #expect(abs(m.position(at: t1) - 11) < 1e-6)               // no jump at the poll
        #expect(abs(m.position(at: t1.addingTimeInterval(2)) - 13.3) < 1e-6)   // fully caught up later
        // Monotone while catching up.
        var last = m.position(at: t1)
        for k in 1...100 {
            let p = m.position(at: t1.addingTimeInterval(Double(k) * 0.01))
            #expect(p >= last)
            last = p
        }
    }

    @Test func tinyDriftIsIgnored() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        m.apply(snap(.playing, 11.01, at: t0.addingTimeInterval(1)))
        #expect(abs(m.position(at: t0.addingTimeInterval(1)) - 11) < 1e-6)
    }

    @Test func busySpotifyKeepsTheLastState() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        m.apply(Spotify.snapshot(errorCode: -1712))
        #expect(m.state == .playing && m.track == Self.track)
    }

    @Test func permissionDeniedIsReported() {
        let m = model()
        m.apply(Spotify.snapshot(errorCode: -1743))
        #expect(m.needsPermission)
        m.apply(snap(.playing, 1, at: Date()))
        #expect(!m.needsPermission)
    }

    @Test func stoppingClearsTheTrack() {
        let m = model()
        m.apply(snap(.playing, 10, at: Date()))
        m.apply(SpotifySnapshot(state: .stopped, position: 0))
        #expect(m.state == .stopped && m.track == nil && m.lyrics == .idle)
        m.apply(SpotifySnapshot(state: .notRunning, position: 0))
        #expect(m.state == .notRunning)
    }

    @Test func missingMetadataWaitsForTheNextPoll() {
        let m = model()
        m.apply(snap(.playing, 1, at: Date(), withMeta: false))
        #expect(m.track == nil)
        m.apply(snap(.playing, 1.5, at: Date()))
        #expect(m.track == Self.track)
    }

    @Test func lyricsForASkippedTrackAreDropped() async {
        // The first track's lyrics arrive after the user already skipped to the next one.
        let gate = Gate()
        let m = model(lyrics: { t in
            if t.id == PlayerModelTests.track.id { await gate.wait(); return PlayerModelTests.synced }
            return .notFound
        })
        m.apply(snap(.playing, 1, Self.track, at: Date()))
        m.apply(snap(.playing, 0, Self.other, at: Date()))
        await waitFor { m.lyrics == .notFound }
        await gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(m.track == Self.other && m.lyrics == .notFound)
    }

    @Test func offsetIsClampedAndSaved() {
        let m = model()
        m.offset = 0.25
        #expect(defaults.double(forKey: "syncOffset") == 0.25)
        m.offset = 99
        #expect(m.offset == PlayerModel.maxOffset && defaults.double(forKey: "syncOffset") == PlayerModel.maxOffset)
        m.offset = -.infinity
        #expect(m.offset == -PlayerModel.maxOffset)
        m.offset = .nan
        #expect(m.offset == 0)
    }

    @Test func offsetShiftsPosition() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.paused, 10, at: t0))
        m.offset = 0.5
        #expect(m.position(at: t0) == 10.5)
    }

    @Test func settingsPersistAcrossLaunches() {
        let m = model()
        m.karaoke = false; m.beats = false; m.textSize = .large; m.style = .glass; m.offset = -1.25
        let again = model()
        #expect(!again.karaoke && !again.beats && again.textSize == .large && again.style == .glass && again.offset == -1.25)
    }

    @Test func badSavedSettingsFallBackToDefaults() {
        defaults.set("nonsense", forKey: "textSize")
        defaults.set("nonsense", forKey: "style")
        defaults.set(500.0, forKey: "syncOffset")
        let m = model()
        #expect(m.textSize == .medium && m.style == .album && m.offset == PlayerModel.maxOffset && m.karaoke && m.beats)
    }

    @Test func closeButtonCallsTheApp() {
        let m = model()
        var closed = 0
        m.onClose = { closed += 1 }
        m.close()
        #expect(closed == 1)
        let unwired = model()
        unwired.close()   // no handler: must not crash
    }

    @Test func artCacheStaysBounded() async {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        let bundle = ArtworkBundle(image: image, blurred: image, accent: .red, brightness: 0.5)
        let m = PlayerModel(defaults: defaults, lyricsLoader: { _ in .notFound }, artworkLoader: { _ in bundle })
        for i in 0..<20 {
            let t = TrackInfo(id: "t\(i)", name: "\(i)", artist: "", album: "", duration: 100, artworkURL: "https://x/\(i)")
            m.apply(SpotifySnapshot(state: .playing, position: 0, trackID: t.id, track: t, sampledAt: Date()))
            await waitFor { m.art != nil && m.cachedArtCount > 0 }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(m.cachedArtCount <= PlayerModel.artCacheLimit)
        #expect(m.art != nil)
    }

    @Test func localFileClearsThePreviousCover() async {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        let bundle = ArtworkBundle(image: image, blurred: image, accent: .red, brightness: 0.5)
        let m = PlayerModel(defaults: defaults, lyricsLoader: { _ in .notFound }, artworkLoader: { _ in bundle })
        let withArt = TrackInfo(id: "a", name: "a", artist: "", album: "", duration: 100, artworkURL: "https://x")
        m.apply(SpotifySnapshot(state: .playing, position: 0, trackID: "a", track: withArt, sampledAt: Date()))
        await waitFor { m.art != nil }
        let local = TrackInfo(id: "spotify:local:x", name: "x", artist: "", album: "", duration: 100, artworkURL: "")
        m.apply(SpotifySnapshot(state: .playing, position: 0, trackID: local.id, track: local, sampledAt: Date()))
        #expect(m.art == nil)
    }

    @Test func adsAndPodcastsAreNotLookedUp() async {
        let calls = Counter()
        let m = model(lyrics: { _ in await calls.bump(); return PlayerModelTests.synced })
        let ad = TrackInfo(id: "spotify:ad:000", name: "Advertisement", artist: "", album: "", duration: 30, artworkURL: "")
        m.apply(snap(.playing, 0, ad, at: Date()))
        #expect(m.lyrics == .notFound)
        let episode = TrackInfo(id: "spotify:episode:1", name: "Episode 1", artist: "A Show", album: "", duration: 3000, artworkURL: "")
        m.apply(snap(.playing, 0, episode, at: Date()))
        #expect(m.lyrics == .notFound)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await calls.value == 0)
        #expect(Self.track.isSong && !ad.isSong && !episode.isSong)
        #expect(TrackInfo(id: "spotify:local:a:b:c:1", name: "c", artist: "a", album: "b", duration: 1, artworkURL: "").isSong)
    }

    @Test func failedLookupIsRetriedWhileTheSongPlays() async {
        let calls = Counter()
        let m = model(lyrics: { _ in await calls.bump() < 2 ? .failed : PlayerModelTests.synced })
        m.apply(snap(.playing, 0, at: Date()))
        await waitFor { m.lyrics == .failed }
        #expect(m.lyrics == .failed)
        // Not due yet: nothing happens.
        m.retryLyricsIfDue(now: Date())
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await calls.value == 1)
        // Due: looked up again, and the "offline" message stays up until the answer arrives.
        m.retryLyricsIfDue(now: Date().addingTimeInterval(PlayerModel.lyricsRetryDelay(afterAttempt: 1) + 0.1))
        #expect(m.lyrics == .failed)
        await waitFor { m.lyrics == Self.synced }
        #expect(m.lyrics == Self.synced)
        #expect(await calls.value == 2)
        // Found lyrics are never looked up again.
        m.retryLyricsIfDue(now: .distantFuture)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await calls.value == 2)
    }

    @Test func retriesBackOff() {
        let delays = (1...7).map { PlayerModel.lyricsRetryDelay(afterAttempt: $0) }
        #expect(delays == delays.sorted() && delays.first == 3 && delays.last == 60)
        #expect(PlayerModel.lyricsRetryDelay(afterAttempt: 0) == 60)
    }

    @Test func skippingCancelsTheOldLookup() async {
        let cancelled = Counter()
        let m = model(lyrics: { t in
            guard t.id == PlayerModelTests.track.id else { return .notFound }
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { await cancelled.bump() }
            return PlayerModelTests.synced
        })
        m.apply(snap(.playing, 1, Self.track, at: Date()))
        try? await Task.sleep(for: .milliseconds(20))
        m.apply(snap(.playing, 0, Self.other, at: Date()))
        await waitFor { m.lyrics == .notFound }
        for _ in 0..<100 where await cancelled.value == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await cancelled.value == 1)
        #expect(m.track == Self.other && m.lyrics == .notFound)
    }

    @Test func clockMovesOnlyWhenTheTimingChanges() {
        let m = model()
        let t0 = Date()
        m.apply(snap(.playing, 10, at: t0))
        let started = m.clock
        // On time: nothing to re-time.
        m.apply(snap(.playing, 10.5, at: t0.addingTimeInterval(0.5), withMeta: false))
        #expect(m.clock == started)
        // Drift, a seek, a pause and a sync nudge each re-time the animations.
        m.apply(snap(.playing, 11.2, at: t0.addingTimeInterval(1), withMeta: false))
        #expect(m.clock == started + 1)
        m.apply(snap(.playing, 90, at: t0.addingTimeInterval(1.5), withMeta: false))
        #expect(m.clock == started + 2)
        m.apply(snap(.paused, 90.5, at: t0.addingTimeInterval(2), withMeta: false))
        #expect(m.clock == started + 3)
        // A seek while paused moves the lyrics too (it used to wait for the next play).
        m.apply(snap(.paused, 30, at: t0.addingTimeInterval(3), withMeta: false))
        #expect(m.clock == started + 4 && m.position(at: Date()) == 30)
        m.offset = 0.5
        #expect(m.clock == started + 5)
    }

    @Test func aStaleLineOnScreenIsCaughtUp() async {
        let lines = [LyricLine(index: 0, start: 0, end: nil, text: "one", words: []),
                     LyricLine(index: 1, start: 5, end: nil, text: "two", words: [])]
        let m = model(lyrics: { _ in .synced(lines, wordSynced: false) })
        m.apply(snap(.playing, 6, at: Date()))
        await waitFor { m.lyricsSummary.hasPrefix("synced") }
        #expect(m.expectedLine == 1)
        // The view last drew line 0: the model asks for a redraw.
        m.noteDrawn(0)
        let before = m.lyricStep
        m.catchUpLyrics()
        #expect(m.lyricStep == before + 1)
        // Up to date: nothing to do. Hidden or paused: nothing to do either.
        m.noteDrawn(1)
        m.catchUpLyrics()
        #expect(m.lyricStep == before + 1)
        m.noteDrawn(0)
        m.visible = false
        m.catchUpLyrics()
        #expect(m.lyricStep == before + 1)
    }

    @Test func sweepGeometry() {
        typealias V = SweepLineView
        let w: CGFloat = 300, edge: CGFloat = 26
        let half = V.maskWidth(textWidth: w, edge: edge) / 2
        // The soft edge sits `w + edge` into the mask. Nothing sung: it ends where the text starts.
        let edgeStart = { (p: Double) in V.maskCenter(progress: p, textWidth: w, edge: edge) - half + w + edge }
        #expect(abs(edgeStart(0) - (-edge)) < 0.001)
        // All sung: it starts where the text ends.
        #expect(abs(edgeStart(1) - w) < 0.001)
        // The mask always covers the whole text.
        for p in [0.0, 0.3, 1.0] {
            let c = V.maskCenter(progress: p, textWidth: w, edge: edge)
            #expect(c - half <= 0 && c + half >= w)
        }
        // A line that fits never slides; a long one follows the sung position and stops at its end.
        #expect(V.slide(progress: 1, textWidth: 300, viewWidth: 400) == 0)
        #expect(V.slide(progress: 0.2, textWidth: 1000, viewWidth: 400) == 0)
        #expect(V.slide(progress: 0.5, textWidth: 1000, viewWidth: 400) == -240)
        #expect(V.slide(progress: 1, textWidth: 1000, viewWidth: 400) == -600)
        let xs = stride(from: 0.0, through: 1.0, by: 0.01).map { V.slide(progress: $0, textWidth: 1000, viewWidth: 400) }
        #expect(zip(xs, xs.dropFirst()).allSatisfy { $1 <= $0 })
    }

    @Test func pollsOnlyAsOftenAsNeeded() {
        #expect(PlayerModel.pollInterval(state: .playing, remaining: 100, visible: true) == 0.5)
        #expect(PlayerModel.pollInterval(state: .playing, remaining: 2, visible: true) == 0.2)
        #expect(PlayerModel.pollInterval(state: .paused, remaining: 2, visible: true) == 1)
        #expect(PlayerModel.pollInterval(state: .notRunning, remaining: 0, visible: true) == 1)
        #expect(PlayerModel.pollInterval(state: .playing, remaining: 2, visible: false) == 2)
    }
}

actor Counter {
    private(set) var value = 0
    @discardableResult func bump() -> Int { value += 1; return value }
}

actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

// MARK: - Resizing

@Suite struct ResizeTests {
    let size = CGSize(width: 600, height: 112)

    @Test func cornersEdgesAndMiddle() {
        func hit(_ x: CGFloat, _ y: CGFloat, _ mode: ResizeMode = .both) -> ResizeEdges {
            ResizeEdges.hit(NSPoint(x: x, y: y), size: size, mode: mode)
        }
        #expect(hit(2, 2) == [.left, .bottom])
        #expect(hit(2, 110) == [.left, .top])
        #expect(hit(598, 2) == [.right, .bottom])
        #expect(hit(598, 110) == [.right, .top])
        #expect(hit(3, 56) == .left)
        #expect(hit(597, 56) == .right)
        #expect(hit(300, 3) == .bottom)
        #expect(hit(300, 109) == .top)
        #expect(hit(300, 56).isEmpty)
        #expect(hit(-1, 56).isEmpty && hit(601, 56).isEmpty && hit(300, -1).isEmpty && hit(300, 113).isEmpty)
    }

    @Test func modesLimitDirections() {
        let corner = NSPoint(x: 2, y: 2)
        #expect(ResizeEdges.hit(corner, size: size, mode: .width) == .left)
        #expect(ResizeEdges.hit(corner, size: size, mode: .height) == .bottom)
        #expect(ResizeEdges.hit(corner, size: size, mode: .locked).isEmpty)
        #expect(ResizeEdges.hit(NSPoint(x: 300, y: 3), size: size, mode: .width).isEmpty)
        #expect(ResizeEdges.hit(NSPoint(x: 3, y: 56), size: size, mode: .height).isEmpty)
    }

    @Test func dragKeepsTheOppositeEdgePinned() {
        let start = NSRect(x: 100, y: 100, width: 600, height: 112)
        let minS = FloaterView.minSize, maxS = FloaterView.maxSize
        let wider = ResizeEdges.right.resized(start, dx: 50, dy: 0, min: minS, max: maxS)
        #expect(wider == NSRect(x: 100, y: 100, width: 650, height: 112))
        let fromLeft = ResizeEdges.left.resized(start, dx: 50, dy: 0, min: minS, max: maxS)
        #expect(fromLeft.maxX == start.maxX && fromLeft.width == 550)
        let fromBottom = ResizeEdges.bottom.resized(start, dx: 0, dy: -30, min: minS, max: maxS)
        #expect(fromBottom.maxY == start.maxY && fromBottom.height == 142)
    }

    @Test func dragStopsAtTheLimits() {
        let start = NSRect(x: 100, y: 100, width: 600, height: 112)
        let minS = FloaterView.minSize, maxS = FloaterView.maxSize
        let tiny = ResizeEdges([.left, .bottom]).resized(start, dx: 5000, dy: 5000, min: minS, max: maxS)
        #expect(tiny.size == minS && tiny.maxX == start.maxX && tiny.maxY == start.maxY)
        let huge = ResizeEdges([.right, .top]).resized(start, dx: 9000, dy: 9000, min: minS, max: maxS)
        #expect(huge.size == maxS && huge.origin == start.origin)
    }

    @Test func modeTitlesAndRawValuesRoundTrip() {
        for mode in ResizeMode.allCases { #expect(ResizeMode(rawValue: mode.rawValue) == mode && !mode.title.isEmpty) }
    }
}

// MARK: - Layout

@Suite struct LayoutTests {
    @Test(arguments: [
        (CGSize(width: 600, height: 52), FloaterLayout.compact),
        (CGSize(width: 600, height: 77), .compact),
        (CGSize(width: 600, height: 78), .bar),
        (CGSize(width: 600, height: 112), .bar),
        (CGSize(width: 2000, height: 300), .bar),     // very wide stays a bar
        (CGSize(width: 420, height: 300), .card),
        (CGSize(width: 480, height: 190), .card),
        (CGSize(width: 480, height: 189), .bar),
        (CGSize(width: 600, height: 190), .bar),      // tall but wide: a bar whose line wraps
        (CGSize(width: 600, height: 240), .card),
    ])
    func layoutForSize(size: CGSize, expected: FloaterLayout) {
        #expect(FloaterLayout(size) == expected)
    }

    /// Every layout across the whole allowed size range keeps sane, non-negative metrics, and the
    /// hover controls (transport + close) always fit inside the window.
    @Test func metricsStaySaneEverywhere() {
        for w in stride(from: FloaterView.minSize.width, through: FloaterView.maxSize.width, by: 97) {
            for h in stride(from: FloaterView.minSize.height, through: FloaterView.maxSize.height, by: 23) {
                let size = CGSize(width: w, height: h)
                let layout = FloaterLayout(size)
                for fixed in [true, false] {
                    let s = layout.scale(size)
                    let m = Metrics(layout, size, s, fixedText: fixed)
                    #expect(m.p > 0 && m.thumb > 0 && m.control > 0 && m.closeSize > 0, "\(size) \(layout)")
                    #expect(m.outer <= h / 2 + 0.01, "\(size) \(layout)")
                    #expect(m.controlsHeight <= h, "\(size) \(layout)")
                    #expect(m.closeSize <= m.controlsHeight)
                    #expect(m.controlsWidth < w, "\(size) \(layout) controls \(m.controlsWidth)")
                }
            }
        }
    }

    /// "Scale with Window", estimated from the song's longest line.
    @Test func barTextFillsTheWindow() {
        // A line that fits on one row at full height: the height sets the size, one row.
        let short = FloaterView.barFit(textWidth: 500, room: 54, widest: 300, maxRows: 3)
        #expect(short.rows == 1 && abs(short.scale - 1) < 0.01)
        // A long line in a low bar: two rows of small text rather than one sliding row.
        let low = FloaterView.barFit(textWidth: 400, room: 54, widest: 800, maxRows: 3)
        #expect(low.rows == 2 && low.scale > 0.6 && low.scale < 0.7)
        // The same line in a tall bar wraps, and the text is much larger for it.
        let tall = FloaterView.barFit(textWidth: 400, room: 160, widest: 800, maxRows: 3)
        #expect(tall.rows == 3 && tall.scale > 1.2)
        // Wrapping is off (messages): one row whatever the height.
        #expect(FloaterView.barFit(textWidth: 400, room: 300, widest: 800, maxRows: 1).rows == 1)
        // The default bar has room for one row only; a tall one for three.
        #expect(FloaterView.lineRows(room: 54, scale: 1) == 1)
        #expect(FloaterView.lineRows(room: 160, scale: 1) == 3)
        // Whatever rows are picked, the height holds them at the size picked.
        for room in stride(from: 40.0, through: 700, by: 13) {
            for scale in stride(from: 0.6, through: 2.6, by: 0.1) {
                let n = CGFloat(FloaterView.lineRows(room: room, scale: scale))
                if n > 1 {
                    #expect(scale * (FloaterView.rowHeight * n + FloaterView.rowPad + FloaterView.nextHeight) <= room + 0.001)
                }
            }
        }
    }

    /// Making the window wider or taller never makes the text smaller.
    @Test func textOnlyGrowsWithTheWindow() {
        for widest in [300.0, 500, 840, 1200] {
            for room in [54.0, 100, 160, 300, 700] {
                var last: CGFloat = 0
                for w in stride(from: 120.0, through: 1900, by: 7) {
                    let s = FloaterView.barFit(textWidth: w, room: room, widest: widest, maxRows: 3).scale
                    #expect(s >= last - 0.0001, "widest \(widest) room \(room) width \(w)")
                    last = s
                }
            }
            for w in [200.0, 500, 900, 1500] {
                var last: CGFloat = 0
                for room in stride(from: 30.0, through: 1300, by: 9) {
                    let s = FloaterView.barFit(textWidth: w, room: room, widest: widest, maxRows: 3).scale
                    #expect(s >= last - 0.0001, "widest \(widest) width \(w) room \(room)")
                    last = s
                }
            }
        }
    }

    static let songLines = [
        "Short one",
        "A middling line of lyrics like most songs have",
        "This is a much longer line of words that keeps on going well past the edge of a narrow window",
        "Incomprehensibilities notwithstanding, extraordinarily uncharacteristically unforgettable",
        "WWWWWW MMMMMM WWWWWW MMMMMM WWWWWW then a tail of thin little words like this one",
        "Oh, oh, oh",
    ]
    static func measured(_ lines: [String]) -> [(text: String, width: CGFloat)] {
        lines.map { (text: $0, width: SweepLineView.attributed($0, fontSize: 24, tracking: -0.2).size().width) }
            .sorted { $0.width > $1.width }
    }

    /// At the size picked for a song, every line fits the bar: on one row, or wrapped between
    /// words onto no more rows than the height holds. None is left to slide, unless the text
    /// is already at its smallest. This is what the window draws, so it is checked for real.
    @MainActor @Test func everyLineOfASongFits() {
        let lines = Self.measured(Self.songLines)
        for (w, room) in [(279.0, 76.0), (515, 159), (720, 404), (122, 124), (900, 300), (400, 54), (495, 54),
                          (1400, 700), (260, 300), (600, 140)] {
            let fit = FloaterView.songFit(lines, textWidth: w, room: room)
            #expect(fit.scale >= FloaterView.minScale && fit.scale <= FloaterView.maxScale)
            #expect(fit.rows == FloaterView.lineRows(room: room, scale: fit.scale))
            guard fit.scale > FloaterView.minScale + 0.001 else { continue }
            for line in lines {
                let string = SweepLineView.attributed(line.text, fontSize: 24 * fit.scale, tracking: -0.2 * fit.scale)
                let oneRow = string.size().width <= w
                let rows = SweepLineView.wrap(string, width: w, maxRows: fit.rows)
                #expect(oneRow || rows != nil, "\(w)x\(room) at \(fit.scale): \(line.text)")
                // What the window sizes its frame by agrees with what it draws.
                let count = SweepLineView.rowCount(text: line.text, fontSize: 24 * fit.scale, tracking: -0.2 * fit.scale,
                                                   width: w, maxRows: fit.rows)
                #expect(count == (rows?.count ?? 1))
            }
        }
        // A wider window never gets smaller text for the same song.
        for room in [76.0, 159, 404] {
            var last: CGFloat = 0
            for w in stride(from: 150.0, through: 1500, by: 37) {
                let s = FloaterView.songFit(lines, textWidth: w, room: room).scale
                #expect(s >= last * 0.99, "room \(room) width \(w)")
                last = max(last, s)
            }
        }
        // A line of a few very long words can't wrap as evenly as the estimate assumes: the size
        // comes down until it really fits, instead of the line sliding at a size it can't wrap at.
        let words = Self.measured(["Supercalifragilistic expialidociousness antidisestablishmentarianism", "Yes"])
        let estimate = FloaterView.barFit(textWidth: 720, room: 404, widest: words[0].width + 8, maxRows: 3)
        let real = FloaterView.songFit(words, textWidth: 720, room: 404)
        #expect(real.scale < estimate.scale - 0.05 && real.scale > FloaterView.minScale)
        let string = SweepLineView.attributed(words[0].text, fontSize: 24 * real.scale, tracking: -0.2 * real.scale)
        #expect(SweepLineView.wrap(string, width: 720, maxRows: real.rows) != nil)
        // A song with nothing to wrap: the height or the width sets one row's size.
        let tiny = FloaterView.songFit(Self.measured(["Oh, oh, oh", "Short one"]), textWidth: 600, room: 54)
        #expect(abs(tiny.scale - 1) < 0.01 && tiny.rows == 1)
    }

    @MainActor @Test func longLinesWrapEvenly() {
        typealias V = SweepLineView
        let text = "one two three four five six seven eight nine ten eleven twelve"
        let string = V.attributed(text, fontSize: 24, tracking: -0.2)
        let whole = string.size().width
        // Fits: no wrapping. Not allowed to wrap: none either.
        #expect(V.wrap(string, width: whole + 10, maxRows: 3) == nil)
        #expect(V.wrap(string, width: whole * 0.6, maxRows: 1) == nil)
        // Two rows, breaking between words, of about the same length, covering the whole line.
        let rows = V.wrap(string, width: whole * 0.7, maxRows: 3)!
        #expect(rows.count == 2)
        #expect(rows[0].location == 0 && rows[0].length + rows[1].length == (text as NSString).length)
        #expect(rows[1].location == rows[0].length)
        #expect((text as NSString).substring(with: NSRange(location: rows[0].location, length: rows[0].length)).hasSuffix(" "))
        #expect(abs(rows[0].length - rows[1].length) < 12)
        // Needing more rows than allowed: it stays on one row (and slides).
        #expect(V.wrap(string, width: whole * 0.2, maxRows: 3) == nil)
        #expect(V.rowCount(text: text, fontSize: 24, tracking: -0.2, width: whole * 0.7, maxRows: 3) == 2)
        #expect(V.rowCount(text: text, fontSize: 24, tracking: -0.2, width: whole * 0.7, maxRows: 1) == 1)

        // Rows fill one after another as the line is sung, by characters as the progress counts
        // them: row 1 holds characters 0..<20 (plus a space), row 2 holds 21..<40.
        #expect(V.rowFill(progress: 0, total: 40, rowStart: 0, rowCount: 20) == 0)
        #expect(V.rowFill(progress: 0.25, total: 40, rowStart: 0, rowCount: 20) == 0.5)
        #expect(V.rowFill(progress: 0.5, total: 40, rowStart: 0, rowCount: 20) == 1)
        #expect(V.rowFill(progress: 0.5, total: 40, rowStart: 21, rowCount: 19) == 0)
        // The second row starts the moment the sung position passes its first character.
        #expect(V.rowFill(progress: 22.0 / 40, total: 40, rowStart: 21, rowCount: 19) > 0)
        #expect(V.rowFill(progress: 1, total: 40, rowStart: 21, rowCount: 19) == 1)
        #expect(V.rowFill(progress: 1, total: 40, rowStart: 40, rowCount: 0) == 1)
    }

    @Test func textSizesAreOrdered() {
        #expect(TextSize.allCases.map(\.title) == ["Small", "Medium", "Large"])
        #expect(TextSize.small.factor < TextSize.medium.factor)
        #expect(TextSize.small.cardFactor < TextSize.medium.cardFactor && TextSize.medium.cardFactor < TextSize.large.cardFactor)
        #expect(TextSize.medium.showsNext && !TextSize.large.showsNext)
        // Scale with Window, from before 1.0.3, is Medium now.
        #expect(TextSize(saved: "window") == .medium && TextSize(saved: nil) == .medium)
        for t in TextSize.allCases { #expect(TextSize(saved: t.rawValue) == t) }
        for st in FloaterStyle.allCases { #expect(FloaterStyle(rawValue: st.rawValue) == st) }
    }
}

// MARK: - Beat bars

@Suite struct BeatTests {
    func frame(gap: Bool, length: Double, remaining: Double) -> LyricFrame {
        LyricFrame(id: 0, text: "", progress: 0, isGap: gap, gapProgress: 0, gapRemaining: remaining, gapLength: length, next: nil)
    }
    var live: AudioBeat.Levels { AudioBeat.Levels(updated: Date(), lastLoud: Date()) }

    /// The bars hold a break from start to end (no dots as it closes), and only breaks.
    @Test func barsFillEveryBreak() {
        #expect(BeatGate.open(frame(gap: true, length: 10, remaining: 5), enabled: true))
        #expect(BeatGate.open(frame(gap: true, length: 10, remaining: 0.2), enabled: true))
        #expect(BeatGate.open(frame(gap: true, length: 2, remaining: 1.5), enabled: true))     // a short intro
        #expect(!BeatGate.open(frame(gap: true, length: 10, remaining: 5), enabled: false))
        #expect(!BeatGate.open(frame(gap: false, length: 10, remaining: 5), enabled: true))
    }

    @Test func signalNeedsFreshLoudAudio() {
        #expect(live.hasSignal)
        #expect(!AudioBeat.Levels().hasSignal)
        #expect(!AudioBeat.Levels(updated: Date().addingTimeInterval(-1), lastLoud: Date()).hasSignal)
        #expect(!AudioBeat.Levels(updated: Date(), lastLoud: Date().addingTimeInterval(-2)).hasSignal)
    }

    func sine(_ hz: Float, rate: Float, count: Int, amp: Float = 0.5, phase: Int = 0) -> [Float] {
        (0..<count).map { amp * sin(2 * .pi * hz * Float($0 + phase) / rate) }
    }

    @Test func silenceHasNoSignal() {
        let a = AudioBeat()
        for _ in 0..<20 { a.feed([Float](repeating: 0, count: 512)) }
        let l = a.levels()
        #expect(!l.hasSignal)
        #expect(l.level == 0)
    }

    @Test func bassLightsTheLowBars() {
        let a = AudioBeat()
        for k in 0..<60 { a.feed(sine(80, rate: 48_000, count: 512, phase: k * 512)) }
        let l = a.levels()
        #expect(l.hasSignal)
        let low = l.bands[0..<8].reduce(0, +), high = l.bands[24...].reduce(0, +)
        #expect(low > high)
        #expect(l.bands.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func trebleLightsTheHighBars() {
        let a = AudioBeat()
        for k in 0..<60 { a.feed(sine(8_000, rate: 48_000, count: 512, phase: k * 512)) }
        let l = a.levels()
        #expect(l.bands[24...].reduce(0, +) > l.bands[0..<8].reduce(0, +))
    }

    /// Bluetooth headsets in call mode run at 16 or 24 kHz; 14 kHz used to index past the spectrum.
    @Test(arguments: [8_000, 16_000, 22_050, 24_000, 44_100, 48_000, 96_000, 192_000] as [Float])
    func anySampleRateIsSafe(rate: Float) {
        let a = AudioBeat()
        a.sampleRate = rate
        for k in 0..<10 { a.feed(sine(440, rate: rate, count: 700, phase: k * 700)) }
        #expect(a.levels().bands.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
    }

    @Test func oddBlockSizes() {
        let a = AudioBeat()
        for n in [1, 3, 511, 1023, 1024, 1025, 4096, 0] { a.feed(sine(200, rate: 48_000, count: n)) }
        #expect(a.levels().bands.count == AudioBeat.bandCount)
    }

    /// A kick pattern (bass bursts over a steady hi-hat) produces beat pulses; a steady tone doesn't.
    @Test func kicksProduceBeatPulses() {
        let a = AudioBeat()
        var peak: Float = 0, phase = 0
        for cycle in 0..<6 {
            for k in 0..<24 {
                var block = sine(6_000, rate: 48_000, count: 512, amp: 0.1, phase: phase)
                if k < 6 {
                    let kick = sine(60, rate: 48_000, count: 512, amp: 0.9, phase: phase)
                    block = zip(block, kick).map { $0 + $1 }
                }
                phase += 512
                a.feed(block)
                if cycle >= 2 { peak = max(peak, a.levels().beat) }
            }
        }
        #expect(peak > 0.2)
        #expect(a.kicks >= 5 && a.kicks <= 6)

        let steady = AudioBeat()
        var steadyPeak: Float = 0, started = 0
        for k in 0..<150 {
            steady.feed(sine(60, rate: 48_000, count: 512, amp: 0.5, phase: k * 512))
            if k == 60 { started = steady.kicks }     // the tone starting is one onset
            if k > 60 { steadyPeak = max(steadyPeak, steady.levels().beat) }
        }
        #expect(steadyPeak < 0.1)
        #expect(started <= 1 && steady.kicks == started)
    }

    /// Kicks over a loud, steady bass line still register (they used to be lost once the bass
    /// filled its bars), one per kick, on the hop the kick starts or just after.
    @Test func kicksOverABassLine() {
        let a = AudioBeat()
        var phase = 0, heard: [Int] = []
        for cycle in 0..<8 {
            for k in 0..<48 {                       // 48 × 256 samples ≈ 0.26 s per beat
                var block = sine(55, rate: 48_000, count: 256, amp: 0.4, phase: phase)
                if k < 8 {
                    let decay = Float(8 - k) / 8
                    block = zip(block, sine(90, rate: 48_000, count: 256, amp: 0.9 * decay, phase: phase)).map { $0 + $1 }
                }
                phase += 256
                let before = a.kicks
                a.feed(block)
                if a.kicks > before { heard.append(cycle * 48 + k) }
            }
        }
        #expect(heard.count >= 7)
        // Each one lands within ~20 ms (4 hops) of its kick's start.
        for h in heard.dropFirst() { #expect(h % 48 <= 4, "kick heard \(h % 48) hops late") }
    }
}

// MARK: - First-launch welcome

@Suite struct OnboardingTests {
    @Test func accessFromPermissionAnswers() {
        #expect(SpotifyAccess.from(status: noErr) == .granted)
        #expect(SpotifyAccess.from(status: -1743) == .denied)
        #expect(SpotifyAccess.from(status: -1744) == .notAsked)
        #expect(SpotifyAccess.from(status: -600) == .closed)
        #expect(SpotifyAccess.from(status: -1) == .unknown)
    }

    func defaults(_ values: [String: Any]) -> UserDefaults {
        let d = UserDefaults(suiteName: "onboarding-test-\(UUID().uuidString)")!
        for (k, v) in values { d.set(v, forKey: k) }
        return d
    }

    @MainActor @Test func newUsersGetTheWelcome() {
        #expect(OnboardingModel.isNeeded(defaults([:])))
    }

    @MainActor @Test func earlierUsersAndFinishedWelcomesDont() {
        #expect(!OnboardingModel.isNeeded(defaults(["onboarded": true])))
        #expect(!OnboardingModel.isNeeded(defaults(["visible": true])))
        #expect(!OnboardingModel.isNeeded(defaults(["size": "{400, 100}"])))
    }
}
