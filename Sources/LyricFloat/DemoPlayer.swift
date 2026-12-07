import AVFoundation

/// Dev aid for filming demos with music the film may use: `LYRICFLOAT_DEMO_AUDIO=/path/song.mp3`
/// plays that file inside LyricFloat and stands in for Spotify. It supplies the position and
/// play/pause state the lyrics follow, answers the play and skip buttons, and feeds the song to
/// the beat bars in step with what is heard, so everything else in the app runs exactly as it does with Spotify.
///
/// `LYRICFLOAT_DEMO_START=seconds` starts there; `LYRICFLOAT_DEMO_DELAY=seconds` waits that long
/// before playing; `LYRICFLOAT_DEMO_PAUSED=1` waits for the play button. `kill -USR1` toggles
/// play/pause, so a recorder can start the music the moment it starts filming.
@MainActor
final class DemoPlayer {
    static let shared: DemoPlayer? = {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LYRICFLOAT_DEMO_AUDIO"] else { return nil }
        return DemoPlayer(path: path,
                          start: Double(env["LYRICFLOAT_DEMO_START"] ?? "") ?? 0,
                          delay: Double(env["LYRICFLOAT_DEMO_DELAY"] ?? "") ?? 0,
                          paused: env["LYRICFLOAT_DEMO_PAUSED"] == "1")
    }()

    let track: TrackInfo
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let file: AVAudioFile
    private let rate: Double
    private var segmentStart: AVAudioFramePosition = 0
    private var pausedAt: Double
    private(set) var playing = false
    private var generation = 0
    private var signalSource: DispatchSourceSignal?
    /// The whole song as mono samples, for the beat bars (a few minutes is a few tens of MB).
    private var mono: [Float] = []
    private var fedUpTo = 0
    private var beatTimer: Timer?

    private init?(path: String, start: Double, delay: Double, paused: Bool) {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        file = f
        rate = f.processingFormat.sampleRate
        let duration = Double(f.length) / rate
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        track = TrackInfo(id: "demo:\(name)", name: name, artist: "", album: "", duration: duration, artworkURL: "")
        pausedAt = min(max(0, start), duration)

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: f.processingFormat)
        // LYRICFLOAT_DEMO_MUTE=1: play silently (the beat bars still get the song).
        if ProcessInfo.processInfo.environment["LYRICFLOAT_DEMO_MUTE"] == "1" { engine.mainMixerNode.outputVolume = 0 }
        do { try engine.start() } catch { return nil }
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.playPause() } }
        src.resume()
        signalSource = src
        // Feed the bars from the decoded song up to the sample being heard right now, 120 times a
        // second. (An engine tap hands over ~100 ms of audio at a time, which made them lag.)
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.feedBeat() }
        }
        RunLoop.main.add(timer, forMode: .common)
        beatTimer = timer
        // Decode off the main thread so the window shows at once.
        Task { [weak self] in
            let samples = await Task.detached(priority: .userInitiated) {
                (try? AVAudioFile(forReading: URL(fileURLWithPath: path))).map(DemoPlayer.decodeMono) ?? []
            }.value
            self?.mono = samples
        }
        if !paused {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self.map { $0.play(from: $0.pausedAt) } }
            }
        }
    }

    /// Where the listener is: the last rendered sample, less the output's latency (large on
    /// Bluetooth). `LYRICFLOAT_DEMO_LATENCY=0` drops that for filming: a screen recorder
    /// captures the audio as it is rendered, before the output delay.
    var position: Double {
        guard playing, let now = node.lastRenderTime, let t = node.playerTime(forNodeTime: now) else { return pausedAt }
        let rendered = Double(segmentStart + t.sampleTime) / rate
        return min(track.duration, max(0, rendered - latency))
    }
    private lazy var latency: Double =
        Double(ProcessInfo.processInfo.environment["LYRICFLOAT_DEMO_LATENCY"] ?? "") ?? engine.outputNode.presentationLatency

    private nonisolated static func decodeMono(_ f: AVAudioFile) -> [Float] {
        let fmt = f.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData else { return [] }
        let n = Int(buf.frameLength), c = Int(fmt.channelCount)
        var out = [Float](repeating: 0, count: n)
        for k in 0..<c {
            let p = ch[k]
            for i in 0..<n { out[i] += p[i] / Float(c) }
        }
        return out
    }

    private func feedBeat() {
        guard playing, !mono.isEmpty else { return }
        let end = min(mono.count, Int(position * rate))
        // After a seek or a loop, start from a window's worth before the new spot.
        if end < fedUpTo || end - fedUpTo > Int(rate / 2) { fedUpTo = max(0, end - 1024) }
        guard end > fedUpTo else { return }
        AudioBeat.shared.feedExternal(Array(mono[fedUpTo..<end]), sampleRate: Float(rate))
        fedUpTo = end
    }

    private func play(from seconds: Double) {
        generation += 1
        let gen = generation
        node.stop()
        let frame = AVAudioFramePosition(min(max(0, seconds), track.duration - 0.05) * rate)
        segmentStart = frame
        node.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(file.length - frame), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            // Loop at the end of the song; a stop() for a seek or pause bumps the generation first.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen, self.playing else { return }
                    self.play(from: 0)
                }
            }
        }
        node.play()
        playing = true
    }

    func playPause() {
        if playing {
            pausedAt = position
            generation += 1
            node.stop()
            playing = false
        } else {
            play(from: pausedAt)
        }
    }

    /// Next restarts the song; previous goes back ten seconds (there is only one song).
    func next() { seek(to: 0) }
    func previous() { seek(to: position - 10) }

    private func seek(to seconds: Double) {
        let t = min(max(0, seconds), track.duration)
        if playing { play(from: t) } else { pausedAt = t }
    }

    func snapshot() -> SpotifySnapshot {
        SpotifySnapshot(state: playing ? .playing : .paused, position: position, trackID: track.id, track: track)
    }
}
