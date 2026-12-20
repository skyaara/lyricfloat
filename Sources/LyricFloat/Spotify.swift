import AppKit

struct TrackInfo: Equatable {
    var id: String
    var name: String
    var artist: String
    var album: String
    var duration: Double      // seconds
    var artworkURL: String
}

extension TrackInfo {
    /// Ads and podcast episodes play through Spotify too, but have no lyrics to look up.
    var isSong: Bool {
        !name.isEmpty && !id.hasPrefix("spotify:ad:") && !id.hasPrefix("spotify:episode:")
    }
}

enum PlaybackState: Equatable {
    case notRunning, stopped, paused, playing
}

struct SpotifySnapshot {
    var state: PlaybackState
    var position: Double
    var trackID: String?
    var track: TrackInfo?          // only filled when the track changed
    var permissionDenied = false
    var failed = false             // transient AppleScript error: keep the last known state
    var sampledAt = Date()         // when Spotify reported `position`
}

/// Talks to the Spotify desktop app over AppleScript on its own serial queue,
/// so the 20-80ms Apple Event round trips never block the UI. Never launches Spotify.
final class Spotify: @unchecked Sendable {
    static let shared = Spotify()
    static let bundleID = "com.spotify.client"

    private let queue = DispatchQueue(label: "app.lyricfloat.spotify", qos: .userInitiated)
    private var quickScript: NSAppleScript?
    private var trackScript: NSAppleScript?

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private init() {
        queue.async { [self] in
            quickScript = compile("""
            with timeout of 2 seconds
            tell application id "com.spotify.client"
                set s to player state as string
                if s is "stopped" then return {s}
                return {s, player position, id of current track}
            end tell
            end timeout
            """)
            trackScript = compile("""
            with timeout of 3 seconds
            tell application id "com.spotify.client"
                set t to current track
                set au to ""
                try
                    set au to artwork url of t
                end try
                return {id of t, name of t, artist of t, album of t, duration of t, au}
            end tell
            end timeout
            """)
        }
    }

    private func compile(_ source: String) -> NSAppleScript? {
        let s = NSAppleScript(source: source)
        s?.compileAndReturnError(nil)
        return s
    }

    /// Cheap poll (state, position, id). Fetches full metadata only when the id differs from `knownID`.
    func poll(knownID: String?, completion: @escaping @MainActor (SpotifySnapshot) -> Void) {
        guard Self.isRunning else {
            Task { @MainActor in completion(SpotifySnapshot(state: .notRunning, position: 0)) }
            return
        }
        queue.async { [self] in
            let snap = takeSnapshot(knownID: knownID)
            Task { @MainActor in completion(snap) }
        }
    }

    private func takeSnapshot(knownID: String?) -> SpotifySnapshot {
        guard let quickScript else { return SpotifySnapshot(state: .stopped, position: 0) }
        var error: NSDictionary?
        let t0 = Date()
        let r = quickScript.executeAndReturnError(&error)
        let sampledAt = t0.addingTimeInterval(Date().timeIntervalSince(t0) / 2)

        if let error {
            return Self.snapshot(errorCode: error[NSAppleScript.errorNumber] as? Int ?? 0)
        }
        var snap = Self.snapshot(quick: r, sampledAt: sampledAt)
        if snap.state != .stopped, snap.trackID != knownID, let trackScript {
            var trackError: NSDictionary?
            let d = trackScript.executeAndReturnError(&trackError)
            if trackError == nil, let track = Self.track(from: d) {
                snap.track = track
                snap.trackID = track.id
            }
        }
        return snap
    }

    // MARK: Parsing (pure, so it can be tested without Spotify)

    static func snapshot(errorCode code: Int) -> SpotifySnapshot {
        // -1743: the user hasn't allowed us to control Spotify. Anything else (busy, timed out,
        // quitting) is transient: keep showing the last known state.
        SpotifySnapshot(state: .stopped, position: 0, permissionDenied: code == -1743, failed: code != -1743)
    }

    /// `{state}` or `{state, position, id}` from the quick script.
    static func snapshot(quick r: NSAppleEventDescriptor, sampledAt: Date) -> SpotifySnapshot {
        let stateString = r.numberOfItems >= 1 ? (r.atIndex(1)?.stringValue ?? "stopped") : "stopped"
        guard stateString != "stopped", r.numberOfItems >= 3,
              let id = r.atIndex(3)?.stringValue, !id.isEmpty else {
            return SpotifySnapshot(state: .stopped, position: 0, sampledAt: sampledAt)
        }
        let position = r.atIndex(2)?.doubleValue ?? 0
        return SpotifySnapshot(
            state: stateString == "playing" ? .playing : .paused,
            position: position.isFinite ? max(0, position) : 0,
            trackID: id,
            sampledAt: sampledAt
        )
    }

    /// `{id, name, artist, album, duration ms, artwork url}` from the track script.
    static func track(from d: NSAppleEventDescriptor) -> TrackInfo? {
        guard d.numberOfItems >= 6, let id = d.atIndex(1)?.stringValue, !id.isEmpty else { return nil }
        let ms = d.atIndex(5)?.doubleValue ?? 0
        return TrackInfo(
            id: id,
            name: d.atIndex(2)?.stringValue ?? "",
            artist: d.atIndex(3)?.stringValue ?? "",
            album: d.atIndex(4)?.stringValue ?? "",
            duration: ms.isFinite ? max(0, ms / 1000) : 0,
            artworkURL: d.atIndex(6)?.stringValue ?? ""
        )
    }

    func playPause(_ done: @escaping @MainActor () -> Void) { run("playpause", done) }
    func next(_ done: @escaping @MainActor () -> Void) { run("next track", done) }
    func previous(_ done: @escaping @MainActor () -> Void) { run("previous track", done) }
    /// Moves playback to `seconds` into the current track.
    func seek(to seconds: Double, _ done: @escaping @MainActor () -> Void) {
        let t = seconds.isFinite ? max(0, seconds) : 0
        run("set player position to \(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), t))", done)
    }

    private func run(_ command: String, _ done: @escaping @MainActor () -> Void) {
        guard Self.isRunning else { Task { @MainActor in done() }; return }
        queue.async {
            NSAppleScript(source: "with timeout of 3 seconds\ntell application id \"\(Self.bundleID)\" to \(command)\nend timeout")?.executeAndReturnError(nil)
            Task { @MainActor in done() }
        }
    }
}
