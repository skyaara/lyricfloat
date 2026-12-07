import Foundation

// MARK: - Model

struct LyricWord: Equatable {
    let start: Double
    let charStart: Int
    let charCount: Int
}

struct LyricLine: Equatable {
    let index: Int
    let start: Double
    let end: Double?
    let text: String
    let words: [LyricWord]   // empty when only line timing is known
}

enum LyricsState: Equatable {
    case idle
    case loading
    case synced([LyricLine], wordSynced: Bool)
    case plain
    case instrumental
    case notFound
    case failed
}

/// What the floater should draw at a given moment.
struct LyricFrame {
    var id: Int
    var lineIndex = -1        // index into the lines array (-1 before the first line)
    var text: String
    var progress: Double      // karaoke sweep, 0...1
    var isGap: Bool
    var gapProgress: Double
    var gapRemaining: Double = 0   // seconds until the next line (gaps only)
    var gapLength: Double = 0      // total length of this gap in seconds
    var next: String?
}

extension Array where Element == LyricLine {
    /// `lead` brings each new line on screen that many seconds before its timestamp, so its
    /// entrance animation has finished by the time the singer starts it. The karaoke fill and
    /// gap timing still follow `pos` exactly.
    func frame(at pos: Double, trackDuration: Double, lead: Double = 0) -> LyricFrame {
        guard let first = self.first else {
            return LyricFrame(id: -2, text: "", progress: 0, isGap: true, gapProgress: 0, next: nil)
        }
        func nextText(after i: Int) -> String? {
            self[(i + 1)...].first { !$0.text.isEmpty }?.text
        }

        guard let raw = lastIndex(where: { $0.start <= pos + lead }) else {
            let p = first.start > 0 ? pos / first.start : 1
            return LyricFrame(id: -1, text: "", progress: 0, isGap: true, gapProgress: p.clamped,
                              gapRemaining: first.start - pos, gapLength: first.start, next: nextText(after: -1))
        }

        let i = shownLine(raw, trackDuration: trackDuration)
        let line = self[i]
        let nextStart = self.nextStart(after: i, trackDuration: trackDuration)

        if line.text.isEmpty {
            let p = (pos - line.start) / Swift.max(0.1, nextStart - line.start)
            return LyricFrame(id: i, lineIndex: i, text: "", progress: 0, isGap: true, gapProgress: p.clamped,
                              gapRemaining: nextStart - pos, gapLength: nextStart - line.start, next: nextText(after: i))
        }

        // A long silence after a sung line with no blank marker: switch to the beat bars.
        // Line-timed LRC has no end time, so estimate one conservatively (slow, held notes)
        // and only call it a break when it is clearly longer than the singing.
        let knownEnd = line.end
        let end = knownEnd ?? line.start + Swift.max(4, Double(line.text.count) * 0.12 + 2)
        let minBreak = knownEnd == nil ? 8.0 : 6.0
        if nextStart - end > minBreak, pos > end + 1.5 {
            let p = (pos - end - 1.5) / Swift.max(0.1, nextStart - end - 1.5)
            return LyricFrame(id: i + 100_000, lineIndex: i, text: "", progress: 0, isGap: true, gapProgress: p.clamped,
                              gapRemaining: nextStart - pos, gapLength: nextStart - end - 1.5, next: nextText(after: i))
        }

        let progress: Double
        if !line.words.isEmpty {
            progress = WordCurve.progress(line, at: pos, nextStart: nextStart)
        } else {
            // Line-level timing only: estimate how long the line takes to sing.
            let sweepEnd = line.end ?? (line.start + Swift.min((nextStart - line.start) * 0.9,
                                                               Double(line.text.count) * 0.075 + 1.0))
            progress = ((pos - line.start) / Swift.max(0.1, sweepEnd - line.start)).clamped
        }
        return LyricFrame(id: i, lineIndex: i, text: line.text, progress: progress, isGap: false, gapProgress: 0, next: nextText(after: i))
    }
}

extension Array where Element == LyricLine {
    /// Blank lines shorter than this once the singing has begun are a breath, not a break: the
    /// sung line stays on screen through them instead of flashing the break's dots or bars.
    static var shortestBreak: Double { 3 }

    /// Whether line `k` is such a breath.
    func isPause(_ k: Int, trackDuration: Double) -> Bool {
        guard self[k].text.isEmpty, self[..<k].contains(where: { !$0.text.isEmpty }) else { return false }
        // Blanks in a row are one silence, so measure to the next sung line.
        let end = self[(k + 1)...].first { !$0.text.isEmpty }?.start ?? Swift.max(trackDuration, self[k].start + 4)
        return end - self[k].start < Self.shortestBreak
    }

    /// The line shown once line `k` has started: a pause keeps the line before it.
    func shownLine(_ k: Int, trackDuration: Double) -> Int {
        var i = k
        while i > 0, isPause(i, trackDuration: trackDuration) { i -= 1 }
        return i
    }

    /// When the line after `i` takes over, skipping pauses.
    func nextStart(after i: Int, trackDuration: Double) -> Double {
        var k = i + 1
        while k < count, isPause(k, trackDuration: trackDuration) { k += 1 }
        return k < count ? self[k].start : Swift.max(trackDuration, self[i].start + 4)
    }

    /// The next playback position (after `pos`) at which `frame(at:)` shows something different:
    /// the next line coming on screen, or a sung line giving way to an instrumental break.
    /// The karaoke fill inside a line is not a change. nil when nothing more changes.
    func nextChange(after pos: Double, trackDuration: Double, lead: Double = 0) -> Double? {
        guard !isEmpty else { return nil }
        let raw = lastIndex(where: { $0.start <= pos + lead }) ?? -1
        let i = raw >= 0 ? shownLine(raw, trackDuration: trackDuration) : -1
        var next: Double?
        // The first later line that isn't a pause (several lines can share a timestamp).
        if let later = indices.first(where: { $0 > raw && self[$0].start - lead > pos
                                                && !isPause($0, trackDuration: trackDuration) }) {
            next = self[later].start - lead
        }
        if i >= 0, !self[i].text.isEmpty {
            // Mirrors the break rule in `frame(at:)`, which switches just after `end + 1.5`
            // (strictly after, hence the next representable value).
            let line = self[i]
            let nextStart = self.nextStart(after: i, trackDuration: trackDuration)
            let end = line.end ?? line.start + Swift.max(4, Double(line.text.count) * 0.12 + 2)
            let breakAt = (end + 1.5).nextUp
            if nextStart - end > (line.end == nil ? 8.0 : 6.0), breakAt > pos { next = Swift.min(next ?? breakAt, breakAt) }
        }
        return next
    }
}

/// Karaoke fill for word-timed lines. A straight line between word starts changes speed abruptly
/// at every word; a monotone cubic through the same points is smooth, never runs backwards,
/// and still passes exactly through each word's start.
enum WordCurve {
    static func progress(_ line: LyricLine, at pos: Double, nextStart: Double) -> Double {
        let total = Double(Swift.max(1, line.text.count))
        var xs: [Double] = [], ys: [Double] = []
        for w in line.words where xs.isEmpty || w.start > xs[xs.count - 1] + 0.001 {
            xs.append(w.start); ys.append(Double(w.charStart))
        }
        let last = line.words[line.words.count - 1]
        let end = Swift.max(line.end ?? Swift.min(nextStart, last.start + 0.8), (xs.last ?? 0) + 0.05)
        xs.append(end); ys.append(total)
        guard let x0 = xs.first, pos > x0 else { return 0 }
        guard pos < end else { return 1 }

        let n = xs.count
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { d[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]) }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
        for i in 0..<(n - 1) {                                   // Fritsch–Carlson: keep it monotone
            if d[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / d[i], b = m[i + 1] / d[i], h = a * a + b * b
            if h > 9 { let t = 3 / h.squareRoot(); m[i] = t * a * d[i]; m[i + 1] = t * b * d[i] }
        }
        var k = 0
        while k < n - 2 && pos >= xs[k + 1] { k += 1 }
        let h = xs[k + 1] - xs[k], t = (pos - xs[k]) / h
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * ys[k] + (t3 - 2 * t2 + t) * h * m[k]
              + (-2 * t3 + 3 * t2) * ys[k + 1] + (t3 - t2) * h * m[k + 1]
        return (y / total).clamped
    }
}

extension Double {
    var clamped: Double { Swift.min(1, Swift.max(0, self)) }
}

// MARK: - Parsers

enum LyricsParser {
    private static let lrcTime = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
    private static let lrcOffset = try! NSRegularExpression(pattern: #"^\s*\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive)

    /// Classic LRC: `[mm:ss.xx] text`, possibly several tags per line. Honours an `[offset:±ms]`
    /// tag (positive shows lyrics earlier) and ignores other metadata tags like `[ar:…]`.
    static func parseLRC(_ source: String) -> [LyricLine] {
        var entries: [(Double, String)] = []
        var offset = 0.0
        for raw in source.split(whereSeparator: \.isNewline) {
            var line = String(raw)
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let o = lrcOffset.firstMatch(in: line, range: full) {
                offset = (Double(ns.substring(with: o.range(at: 1))) ?? 0) / 1000
                continue
            }
            let matches = lrcTime.matches(in: line, range: full)
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.upperBound).trimmingCharacters(in: .whitespaces)
            for m in matches {
                let minutes = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                entries.append((minutes * 60 + seconds, text))
            }
        }
        return entries.sorted { $0.0 < $1.0 }.enumerated().map {
            LyricLine(index: $0.offset, start: Swift.max(0, $0.element.0 - offset), end: nil, text: $0.element.1, words: [])
        }
    }

    /// LRCLIB's `lyricsfile` YAML with per-word timing. Handles just the shape LRCLIB emits.
    static func parseLyricsfile(_ source: String) -> [LyricLine] {
        struct RawLine { var text = ""; var start: Double?; var end: Double?; var words: [(String, Double?)] = [] }
        var lines: [RawLine] = []
        var inLines = false
        var inWords = false
        var lineIndent: Int?          // indent of the `- ` that starts each line (0 in LRCLIB's files)

        for row in source.components(separatedBy: "\n") {
            let indent = row.prefix { $0 == " " }.count
            let t = row.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if indent == 0 && !t.hasPrefix("- ") {
                inLines = (t == "lines:")
                lineIndent = nil
                continue
            }
            guard inLines else { continue }

            if t.hasPrefix("- "), lineIndent == nil || indent == lineIndent {
                lineIndent = indent
                var l = RawLine()
                let body = String(t.dropFirst(2))
                if let v = keyValue(body, "text") { l.text = v }
                else if let v = keyValue(body, "start_ms") { l.start = ms(v) }
                lines.append(l)
                inWords = false
                continue
            }
            let lineKeyIndent = (lineIndent ?? 0) + 2
            guard !lines.isEmpty else { continue }

            if t == "words:" || t.hasPrefix("words:") { inWords = true; continue }
            if inWords, t.hasPrefix("- ") {
                let body = String(t.dropFirst(2))
                lines[lines.count - 1].words.append((keyValue(body, "text") ?? "", ms(keyValue(body, "start_ms"))))
                continue
            }
            if inWords, indent > lineKeyIndent, !lines[lines.count - 1].words.isEmpty {
                if let v = keyValue(t, "start_ms") {
                    lines[lines.count - 1].words[lines[lines.count - 1].words.count - 1].1 = ms(v)
                }
                continue
            }
            if let v = keyValue(t, "start_ms") { lines[lines.count - 1].start = ms(v) }
            else if let v = keyValue(t, "end_ms") { lines[lines.count - 1].end = ms(v) }
            else if let v = keyValue(t, "text") { lines[lines.count - 1].text = v }
        }

        return lines.compactMap { raw -> RawLine? in raw.start == nil ? nil : raw }
            .sorted { $0.start! < $1.start! }
            .enumerated()
            .map { idx, raw in
                var words: [LyricWord] = []
                var text = raw.text
                if !raw.words.isEmpty, raw.words.allSatisfy({ $0.1 != nil }) {
                    var built = ""
                    for (w, start) in raw.words {
                        words.append(LyricWord(start: start!, charStart: built.count, charCount: w.count))
                        built += w
                    }
                    // Character offsets must index the text as shown, so account for leading space.
                    let lead = built.prefix { $0 == " " }.count
                    if lead > 0 {
                        words = words.map { LyricWord(start: $0.start, charStart: Swift.max(0, $0.charStart - lead), charCount: $0.charCount) }
                    }
                    text = built.trimmingCharacters(in: .whitespaces)
                }
                return LyricLine(index: idx, start: raw.start!, end: raw.end, text: text, words: words)
            }
    }

    private static func ms(_ v: String?) -> Double? {
        guard let v, let n = Double(v) else { return nil }
        return n / 1000
    }

    /// Reads `key: value` and unquotes YAML scalars.
    private static func keyValue(_ s: String, _ key: String) -> String? {
        guard s.hasPrefix(key + ":") else { return nil }
        var v = s.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
        if v.count >= 2, v.hasPrefix("'"), v.hasSuffix("'") {
            v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") {
            v = String(v.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return v
    }
}

// MARK: - Matching

/// Decides whether a search result is the song that is playing. Search is free text, so the
/// service can return another song of about the same length; names have to agree as well.
enum SongMatch {
    /// Lowercase, accents folded, punctuation dropped: "Don’t Stop (Me) Now!" -> "dont stop me now".
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for ch in folded.unicodeScalars {
            if ch == "'" || ch == "\u{2019}" || ch == "\u{2018}" || ch == "`" { continue }
            if CharacterSet.alphanumerics.contains(ch) {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                out.append(ch)
                pendingSpace = false
            } else {
                pendingSpace = true
            }
        }
        return String(out)
    }

    /// The title without version notes: "Song (Live) - Remastered 2011" -> "Song".
    static func baseTitle(_ s: String) -> String {
        var out = s
        for pattern in [#"\s+-\s+.*$"#, #"\s*[\(\[][^\)\]]*[\)\]]"#] {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? s : out
    }

    /// Two names written in different scripts (one romanised, one not) can't be compared.
    private static func comparable(_ a: String, _ b: String) -> Bool {
        !a.isEmpty && !b.isEmpty && a.unicodeScalars.allSatisfy(\.isASCII) == b.unicodeScalars.allSatisfy(\.isASCII)
    }

    /// 2 = same title, 1 = close or can't tell, 0 = a different title.
    static func titleScore(_ a: String, _ b: String) -> Int {
        let fa = normalize(a), fb = normalize(b)
        guard comparable(fa, fb) else { return 1 }
        if fa == fb { return 2 }
        let na = normalize(baseTitle(a)), nb = normalize(baseTitle(b))
        guard comparable(na, nb) else { return 1 }
        if na == nb { return 2 }
        // "Song" inside "Song Pt. 2" is close; "Love" inside "Love Story" is another song.
        let (short, long) = na.count <= nb.count ? (na, nb) : (nb, na)
        if long.contains(short), Double(short.count) / Double(long.count) >= 0.6 { return 1 }
        return 0
    }

    private static let artistSeparator = try! NSRegularExpression(
        pattern: #"\s*(?:,|&|\+|;|/|\bfeat\.?(?=\s)|\bft\.?(?=\s)|\bfeaturing\b|\bwith\b|\bvs\.?(?=\s)|\bx\b|\band\b)\s*"#,
        options: .caseInsensitive)

    /// "A, B & C" -> ["a", "b", "c"]
    static func artists(_ s: String) -> [String] {
        let ns = s as NSString
        let split = artistSeparator.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length),
                                                             withTemplate: "\u{1F}")
        return split.components(separatedBy: "\u{1F}").map(normalize).filter { !$0.isEmpty }
    }

    /// True when the two credits share an artist (or can't be compared).
    static func sameArtist(_ a: String, _ b: String) -> Bool {
        let fa = normalize(a), fb = normalize(b)
        guard comparable(fa, fb) else { return true }
        if fa == fb || fa.contains(fb) || fb.contains(fa) { return true }
        let la = artists(a), lb = artists(b)
        return la.contains { lb.contains($0) }
    }
}

// MARK: - LRCLIB

actor LyricsService {
    static let shared = LyricsService()

    struct Record: Codable {
        var id: Int?
        var trackName: String?
        var artistName: String?
        var duration: Double?
        var instrumental: Bool?
        var hasWordSync: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
        var lyricsfile: String?
        /// Set on records this app saved after checking the names match (older cache files lack it).
        var checked: Int?

        var hasSynced: Bool { !(syncedLyrics ?? "").isEmpty || hasWordSync == true }
        var isUsable: Bool { hasSynced || instrumental == true }
    }

    enum LookupError: Error { case server(Int) }

    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "LyricFloat/\(version) (macOS lyrics overlay)"
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["User-Agent": LyricsService.userAgent]
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()

    private var memory: [String: LyricsState] = [:]
    private var memoryOrder: [String] = []
    /// Records without synced lyrics are re-checked after this long, since LRCLIB keeps growing.
    static let unsyncedCacheLifetime: TimeInterval = 3 * 24 * 3600
    /// The disk cache is trimmed back to `cacheKeep` files once it passes `cacheLimit`.
    static let cacheLimit = 3000, cacheKeep = 2000
    private let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LyricFloat/lyrics", isDirectory: true)
    private var cacheTrimmed = false

    private var inflight: [String: Task<LyricsState, Never>] = [:]

    /// Cached lookup; concurrent requests for the same track share one fetch. Cancelling the
    /// caller (the track was skipped) cancels the network requests too.
    func lyrics(for track: TrackInfo) async -> LyricsState {
        if let hit = memory[track.id] { return hit }
        // Join a lookup that is already running, unless it was abandoned (its answer is void).
        if let running = inflight[track.id], !running.isCancelled { return await running.value }
        let task = Task { await self.fetch(track) }
        inflight[track.id] = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if inflight[track.id] == task { inflight[track.id] = nil }
        // A failed or abandoned lookup is not remembered, so it is tried again next time.
        if result != .failed, !task.isCancelled {
            memory[track.id] = result
            memoryOrder.removeAll { $0 == track.id }
            memoryOrder.append(track.id)
            if memoryOrder.count > 200 { memory[memoryOrder.removeFirst()] = nil }
        }
        return result
    }

    /// File-system-safe cache name for a track id (local files' ids can contain any character).
    static func cacheFileName(for id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let safe = String(id.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "_" })
        return String(safe.prefix(200)) + ".json"
    }

    /// Whether a saved record can be shown for this track without asking the service again.
    static func cacheIsValid(_ record: Record, for track: TrackInfo, age: TimeInterval) -> Bool {
        // Saved before names were checked: a wrong match may have been stored. Look it up again.
        if record.checked == nil, record.hasSynced, relevance(of: record, for: track) == nil { return false }
        return record.isUsable || age < unsyncedCacheLifetime
    }

    private func fetch(_ track: TrackInfo) async -> LyricsState {
        let file = cacheDir.appendingPathComponent(Self.cacheFileName(for: track.id))
        if let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(Record.self, from: data) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Self.cacheIsValid(record, for: track, age: Date().timeIntervalSince(modified)) {
                return Self.state(from: record)
            }
        }

        let outcome = await Self.resolve(exact: { try await self.get(track) },
                                         fuzzy: { try await self.search(track) })
        guard var record = outcome.record else { return outcome.failed ? .failed : .notFound }
        record.checked = 1
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(record) { try? data.write(to: file, options: .atomic) }
        trimCacheOnce()
        return Self.state(from: record)
    }

    struct Outcome {
        var record: Record?
        /// A request failed (offline, timed out, server error), so "no record" is not an answer.
        var failed = false
    }

    /// Runs the exact lookup and the fuzzy search together and returns as soon as one has usable
    /// lyrics. The exact lookup is the better source, so a search hit waits `grace` seconds for it.
    static func resolve(grace: Double = 0.6,
                        exact: @escaping @Sendable () async throws -> Record?,
                        fuzzy: @escaping @Sendable () async throws -> Record?) async -> Outcome {
        enum Event: Sendable {
            case exact(Record?, failed: Bool)
            case fuzzy(Record?, failed: Bool)
            case graceOver
        }
        return await withTaskGroup(of: Event.self) { group in
            group.addTask {
                do { return .exact(try await exact(), failed: false) } catch { return .exact(nil, failed: true) }
            }
            group.addTask {
                do { return .fuzzy(try await fuzzy(), failed: false) } catch { return .fuzzy(nil, failed: true) }
            }
            var exactDone = false, fuzzyDone = false, failed = false
            var fallback: Record?   // exact record without synced lyrics
            var found: Record?      // synced search match
            for await event in group {
                switch event {
                case .exact(let record, let f):
                    exactDone = true
                    failed = failed || f
                    if let record, record.isUsable { group.cancelAll(); return Outcome(record: record) }
                    fallback = record
                    if let found { group.cancelAll(); return Outcome(record: found) }
                case .fuzzy(let record, let f):
                    fuzzyDone = true
                    failed = failed || f
                    found = record
                    if let record {
                        if exactDone { group.cancelAll(); return Outcome(record: record) }
                        group.addTask {
                            try? await Task.sleep(for: .seconds(grace))
                            return .graceOver
                        }
                    }
                case .graceOver:
                    if let found { group.cancelAll(); return Outcome(record: found) }
                }
                if exactDone && fuzzyDone { break }
            }
            group.cancelAll()
            let record = found ?? fallback
            return Outcome(record: record, failed: record == nil && failed)
        }
    }

    /// Keeps the disk cache from growing without bound: once per launch, drop the oldest files.
    private func trimCacheOnce() {
        guard !cacheTrimmed else { return }
        cacheTrimmed = true
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > Self.cacheLimit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 < $1.1 }
        for (url, _) in dated.prefix(files.count - Self.cacheKeep) { try? fm.removeItem(at: url) }
    }

    static func state(from r: Record) -> LyricsState {
        if r.instrumental == true { return .instrumental }
        if r.hasWordSync == true, let file = r.lyricsfile {
            let lines = LyricsParser.parseLyricsfile(file)
            if !lines.isEmpty { return .synced(lines, wordSynced: lines.contains { !$0.words.isEmpty }) }
        }
        if let lrc = r.syncedLyrics, !lrc.isEmpty {
            let lines = LyricsParser.parseLRC(lrc)
            if !lines.isEmpty { return .synced(lines, wordSynced: false) }
        }
        if let plain = r.plainLyrics, !plain.isEmpty { return .plain }
        return .notFound
    }

    /// 200 -> the body, 404 -> nil (the service answered: nothing there), anything else throws
    /// (rate limited or a server error: not an answer, so the lookup is retried later).
    private func body(_ url: URL) async throws -> Data? {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw LookupError.server(0) }
        switch http.statusCode {
        case 200: return data
        case 404: return nil
        default: throw LookupError.server(http.statusCode)
        }
    }

    private func get(_ t: TrackInfo) async throws -> Record? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [
            .init(name: "track_name", value: t.name),
            .init(name: "artist_name", value: t.artist),
            .init(name: "album_name", value: t.album),
            .init(name: "duration", value: String(Int(t.duration.rounded()))),
        ].filter { !($0.value ?? "").isEmpty }
        guard let data = try await body(c.url!) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func search(_ t: TrackInfo) async throws -> Record? {
        let title = Self.cleanTitle(t.name)
        let artist = t.artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first?
            .trimmingCharacters(in: .whitespaces) ?? t.artist

        var queries = [[URLQueryItem(name: "q", value: "\(title) \(artist)".trimmingCharacters(in: .whitespaces))]]
        if !artist.isEmpty {
            queries.insert([URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)], at: 0)
        }
        for items in queries {
            var c = URLComponents(string: "https://lrclib.net/api/search")!
            c.queryItems = items
            try Task.checkCancellation()
            guard let data = try await body(c.url!) else { continue }
            let results = (try? JSONDecoder().decode([Record].self, from: data)) ?? []
            if let match = Self.bestMatch(results, for: t) { return match }
        }
        return nil
    }

    /// How well a record's names fit the track: nil when it is a different song, otherwise the
    /// title score (records without names can't be judged and count as a loose fit).
    static func relevance(of r: Record, for t: TrackInfo) -> Int? {
        let title = r.trackName.map { SongMatch.titleScore($0, t.name) } ?? 1
        guard title > 0 else { return nil }
        if let artist = r.artistName, !SongMatch.sameArtist(artist, t.artist) { return nil }
        return title
    }

    /// The best synced result for the track: the same song (title and artist agree), within 4 s
    /// of its length; then the closest title, word timing, and the closest length.
    static func bestMatch(_ results: [Record], for t: TrackInfo) -> Record? {
        func gap(_ r: Record) -> Double { abs((r.duration ?? t.duration) - t.duration) }
        return results
            .compactMap { r -> (Record, Int)? in
                guard r.hasSynced, gap(r) < 4, let score = relevance(of: r, for: t) else { return nil }
                return (r, score)
            }
            .min { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if (a.0.hasWordSync == true) != (b.0.hasWordSync == true) { return a.0.hasWordSync == true }
                return gap(a.0) < gap(b.0)
            }?.0
    }

    /// "Song - Remastered 2011" / "Song (feat. X)" -> "Song"
    static func cleanTitle(_ s: String) -> String {
        var out = s
        for pattern in [#"\s+-\s+.*$"#, #"\s*[\(\[](feat\.?|ft\.?|with)\s[^\)\]]*[\)\]]"#] {
            out = out.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
