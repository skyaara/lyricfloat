import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Listens to Spotify's audio output (a Core Audio process tap, macOS 14.4+) and turns it into
/// frequency bands and a beat pulse for the visualizer. Audio is analysed in memory only;
/// nothing is recorded or stored. The first start asks for "System Audio Recording" permission.
final class AudioBeat: @unchecked Sendable {
    static let shared = AudioBeat()
    static let bandCount = 32

    struct Levels {
        var bands = [Float](repeating: 0, count: AudioBeat.bandCount)  // 0...1, low → high frequency
        var beat: Float = 0       // 0...1, jumps on a kick and decays
        var level: Float = 0      // overall loudness, 0...1
        var updated = Date.distantPast
        var lastLoud = Date.distantPast

        /// True while real audio is arriving (false when paused, silent or permission denied).
        /// Stays true through short quiet moments so the visual doesn't flicker.
        var hasSignal: Bool {
            let now = Date()
            return now.timeIntervalSince(updated) < 0.5 && now.timeIntervalSince(lastLoud) < 1.5
        }
    }

    /// The levels on screen, plus newer ones held back until the listener hears that audio.
    private struct Shared {
        var current = Levels()
        var queued: [(due: Date, levels: Levels)] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: Shared())
    func levels() -> Levels {
        state.withLock { s in
            let now = Date()
            if let i = s.queued.lastIndex(where: { $0.due <= now }) {
                s.current = s.queued[i].levels
                s.queued.removeFirst(i + 1)
            }
            return s.current
        }
    }

    /// Seconds between Spotify producing audio (when the tap hears it) and the listener hearing
    /// it: a few ms on built-in speakers, ~150-250 ms on Bluetooth headphones. The bars wait that
    /// long so they land with the sound rather than ahead of it. Only touched on `queue`.
    private var outputDelay: Double = 0

    // Core Audio objects
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tappedProcesses: [AudioObjectID] = []
    private let queue = DispatchQueue(label: "app.lyricfloat.audiobeat", qos: .userInteractive)
    private(set) var running = false

    // Analysis (only touched on `queue`)
    private let fftSize = 1024
    private let log2n: vDSP_Length = 10
    private lazy var fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
    private lazy var window: [Float] = {
        var w = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&w, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        return w
    }()
    /// Analysis step: about 5 ms at 48 kHz, so the bars and the kick follow the music closely.
    static let hop = 256
    private var ring = [Float](repeating: 0, count: 1024)
    // Scratch space for `analyze`, which runs ~190 times a second: reused, not reallocated.
    private var windowed = [Float](repeating: 0, count: 1024)
    private var real = [Float](repeating: 0, count: 512)
    private var imag = [Float](repeating: 0, count: 512)
    private var mags = [Float](repeating: 0, count: 512)
    private var bandsDB = [Float](repeating: -120, count: AudioBeat.bandCount)
    /// FFT bins that make up each band, worked out once per sample rate.
    private var bandBins: [(lo: Int, hi: Int)] = []
    private var bandBinsRate: Float = 0
    private var pending: [Float] = []
    private var lastLevel: Float = 0
    private var smoothed = [Float](repeating: 0, count: AudioBeat.bandCount)
    private var peakDB: Float = -40
    private var bandPeakDB = [Float](repeating: -40, count: AudioBeat.bandCount)
    /// FFT bins of the kick drum's range, about 40-160 Hz.
    private var lowBins = 1..<4
    /// The low end's level over the last few hops (dB), oldest first, and its slower average.
    private var lowHistory = [Float](repeating: -120, count: 4)
    private var lowAverage: Float = -120
    /// Kicks heard so far (for tests).
    private(set) var kicks = 0
    private var beat: Float = 0
    private var beatTarget: Float = 0
    /// Seconds of audio analysed so far. Beat spacing is measured on this clock, not the wall
    /// clock, so late or bunched-up audio callbacks can't merge or split kicks.
    private var audioTime: Double = 0
    private var lastBeat: Double = -1
    var sampleRate: Float = 48_000   // set from the tap's format; internal for tests
    private var lastLoud = Date.distantPast

    // MARK: Lifecycle

    /// Starts tapping Spotify if it's running and isn't tapped yet; rebuilds the tap when Spotify's
    /// audio processes change (its audio comes from a helper process that can restart).
    func ensureRunning() {
        queue.async { [self] in
            let processes = spotifyAudioProcesses()
            if processes.isEmpty { stopLocked(); return }
            if running, processes == tappedProcesses { return }
            stopLocked()
            startLocked(processes)
        }
    }

    func stop() { queue.async { [self] in stopLocked() } }
    /// Tears the tap down before returning (used at quit).
    func stopNow() { queue.sync { stopLocked() } }

    private func startLocked(_ processes: [AudioObjectID]) {
        guard let outputUID = defaultOutputUID() else { return }

        let tap = CATapDescription(stereoMixdownOfProcesses: processes)
        tap.uuid = UUID()
        tap.muteBehavior = .unmuted
        tap.isPrivate = true
        guard AudioHardwareCreateProcessTap(tap, &tapID) == noErr else { return }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LyricFloat Beat",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tap.uuid.uuidString,
            ]],
        ]
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID) == noErr else {
            stopLocked(); return
        }

        if let asbd = tapFormat(), asbd.mSampleRate >= 8_000 { sampleRate = Float(asbd.mSampleRate) }
        outputDelay = defaultOutputLatency()

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.process(input)
        }
        guard status == noErr, AudioDeviceStart(aggregateID, procID) == noErr else { stopLocked(); return }
        tappedProcesses = processes
        running = true
    }

    private func stopLocked() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        procID = nil
        tappedProcesses = []
        running = false
        outputDelay = 0
    }

    // MARK: Analysis

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData else { return }

        // Mix to mono. The tap is Float32; handle interleaved stereo or separate channel buffers.
        var mono: [Float]
        if buffers.count == 1 {
            let channels = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            let p = data.assumingMemoryBound(to: Float.self)
            mono = [Float](repeating: 0, count: frames)
            for c in 0..<channels {
                var scale = 1 / Float(channels)
                vDSP_vsma(p + c, vDSP_Stride(channels), &scale, mono, 1, &mono, 1, vDSP_Length(frames))
            }
        } else {
            // Separate channel buffers: never read past the shortest one.
            let frames = buffers.map { Int($0.mDataByteSize) / MemoryLayout<Float>.size }.min() ?? 0
            mono = [Float](repeating: 0, count: frames)
            for b in buffers {
                guard let d = b.mData else { continue }
                var scale = 1 / Float(buffers.count)
                vDSP_vsma(d.assumingMemoryBound(to: Float.self), 1, &scale, mono, 1, &mono, 1, vDSP_Length(frames))
            }
        }
        feed(mono)
    }

    /// Analyses audio that LyricFloat plays itself (the demo player) instead of Spotify's.
    func feedExternal(_ mono: [Float], sampleRate rate: Float) {
        queue.async { [self] in
            if rate >= 8_000 { sampleRate = rate }
            feed(mono)
        }
    }

    /// Analyses a block of mono samples. Called on the audio queue (or directly by tests).
    /// Blocks of any size are cut into fixed hops, so the bars move at the same speed whether
    /// audio arrives 128 or 4800 frames at a time.
    func feed(_ mono: [Float]) {
        guard !mono.isEmpty else { return }
        pending.append(contentsOf: mono)
        var start = 0
        // A block far longer than the window: only its last window's worth can show.
        if pending.count > fftSize + Self.hop * 8 {
            let skip = (pending.count - fftSize) / Self.hop * Self.hop
            audioTime += Double(skip) / Double(sampleRate)
            ring = Array(pending[(skip - fftSize)..<skip])
            start = skip
        }
        while pending.count - start >= Self.hop {
            ring.removeFirst(Self.hop)
            ring.append(contentsOf: pending[start..<(start + Self.hop)])
            start += Self.hop
            audioTime += Double(Self.hop) / Double(sampleRate)
            analyze(dt: Float(Self.hop) / sampleRate)
        }
        pending.removeFirst(start)
        publish()
    }

    /// Exponential smoothing factor for one step of `dt` seconds toward a time constant `tau`.
    private static func ease(_ dt: Float, _ tau: Float) -> Float { 1 - exp(-dt / tau) }

    private func analyze(dt: Float) {
        let n = fftSize, half = n / 2
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))

        var rms: Float = 0
        vDSP_rmsqv(ring, 1, &rms, vDSP_Length(n))

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // Log-spaced bands from 40 Hz to 14 kHz (or just under Nyquist on low-rate devices such as
        // Bluetooth headsets in call mode, 16-24 kHz, where 14 kHz would index past the spectrum).
        if bandBinsRate != sampleRate || bandBins.count != Self.bandCount {
            let binHz = sampleRate / Float(n)
            let lo: Float = 40, hi: Float = min(14_000, Float(half - 2) * binHz)
            bandBins = (0..<Self.bandCount).map { b in
                let f0 = lo * pow(hi / lo, Float(b) / Float(Self.bandCount))
                let f1 = lo * pow(hi / lo, Float(b + 1) / Float(Self.bandCount))
                let i0 = min(half - 2, max(1, Int(f0 / binHz)))
                return (i0, min(half - 1, max(i0 + 1, Int(f1 / binHz))))
            }
            lowBins = max(1, Int(40 / binHz))..<max(2, Int(160 / binHz) + 1)
            bandBinsRate = sampleRate
        }
        for b in 0..<Self.bandCount {
            let (i0, i1) = bandBins[b]
            var sum: Float = 0
            for i in i0..<i1 { sum += mags[i] }
            bandsDB[b] = 10 * log10(sum / Float(i1 - i0) + 1e-12)
        }

        // Adaptive gain per band, blended with the overall peak: quiet and loud songs both fill the
        // bars, and bass can't pin its bars at full height while the highs barely move.
        let maxDB = bandsDB.max() ?? -120
        peakDB = max(maxDB, peakDB - 14 * dt)          // falls 14 dB a second
        let range: Float = 30
        let rise = Self.ease(dt, 0.008), fall = Self.ease(dt, 0.08)
        for b in 0..<Self.bandCount {
            bandPeakDB[b] = max(bandsDB[b], bandPeakDB[b] - 11 * dt)
            let ref = bandPeakDB[b] * 0.7 + peakDB * 0.3 + 2   // headroom so peaks land just under the top
            let v = min(1, max(0, (bandsDB[b] - (ref - range)) / range))
            let shaped = v * v                                   // more contrast between bars
            smoothed[b] += (shaped - smoothed[b]) * (shaped > smoothed[b] ? rise : fall)
        }

        // Kick detection on the raw low end, in dB so it works at any volume: its level jumping
        // over ~20 ms (the attack), above its recent average, and not lost under a much louder
        // spectrum. The bars' gain and smoothing would blunt the attack, so they aren't used here;
        // with them, a song whose bass sat near the top of its range never registered a kick.
        var low: Float = 0
        for i in lowBins where i < half { low += mags[i] }
        let lowDB = 10 * log10(low / Float(max(1, lowBins.count)) + 1e-12)
        let jump = lowDB - lowHistory[0]
        lowHistory.removeFirst()
        lowHistory.append(lowDB)
        lowAverage = lowAverage < -100 ? lowDB : lowAverage + (lowDB - lowAverage) * Self.ease(dt, 0.4)
        if jump > 6, lowDB > lowAverage + 1, lowDB > peakDB - 30, audioTime - lastBeat > 0.2 {
            beatTarget = 1
            lastBeat = audioTime
            kicks += 1
        }
        // The pulse jumps within a few milliseconds of the kick and falls away over ~110 ms,
        // long enough to be seen on a 60 Hz display.
        beatTarget *= exp(-dt / 0.11)
        beat += (beatTarget - beat) * Self.ease(dt, 0.006)

        lastLevel = min(1, rms * 6)
        // "Is there sound?" must not depend on Spotify's volume slider (the tap hears Spotify after
        // its volume is applied). Anything above about -86 dBFS counts; true silence is far below.
        if rms > 0.00005 { lastLoud = Date() }
    }

    private func publish() {
        // The analysis describes the middle of its window, about 10 ms older than the newest
        // sample, so it is due that much sooner than the sound just tapped.
        let delay = outputDelay - Double(fftSize / 2) / Double(sampleRate)
        let due = Date().addingTimeInterval(delay)
        let snapshot = Levels(bands: smoothed, beat: beat, level: lastLevel, updated: due,
                              lastLoud: lastLoud.addingTimeInterval(delay))
        state.withLock { s in
            if delay <= 0 { s.current = snapshot; s.queued.removeAll(); return }
            s.queued.append((due, snapshot))
            if s.queued.count > 400 { s.queued.removeFirst(s.queued.count - 400) }
        }
    }

    // MARK: Core Audio lookups

    /// Spotify's audio-producing processes (the app and its helpers share the bundle-ID prefix).
    private func spotifyAudioProcesses() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { (bundleID(of: $0) ?? "").hasPrefix(Spotify.bundleID) }.sorted()
    }

    private func bundleID(of process: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let err = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(process, &addr, 0, nil, &size, $0) }
        return err == noErr ? value as String : nil
    }

    private func defaultOutputUID() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr
        else { return nil }
        addr.mSelector = kAudioDevicePropertyDeviceUID
        var uid: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        let err = withUnsafeMutablePointer(to: &uid) { AudioObjectGetPropertyData(device, &addr, 0, nil, &size, $0) }
        return err == noErr ? uid as String : nil
    }

    /// Output latency of the default output device, in seconds: device latency, safety offset,
    /// the IO buffer and the output stream's own latency (Bluetooth codecs live there).
    private func defaultOutputLatency() -> Double {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &device) == noErr else { return 0 }

        func u32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
            var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput,
                                               mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0, sz = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &a, 0, nil, &sz, &v) == noErr ? v : 0
        }
        var frames = u32(device, kAudioDevicePropertyLatency) + u32(device, kAudioDevicePropertySafetyOffset)
            + u32(device, kAudioDevicePropertyBufferFrameSize)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                          mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioObjectID>.size) {
            var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams) == noErr, let first = streams.first {
                frames += u32(first, kAudioStreamPropertyLatency)
            }
        }
        var rate: Float64 = 0
        size = UInt32(MemoryLayout<Float64>.size)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &rate) == noErr, rate > 0 else { return 0 }
        return min(0.5, Double(frames) / rate)
    }

    private func tapFormat() -> AudioStreamBasicDescription? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd) == noErr ? asbd : nil
    }
}
