import Foundation
import Testing
@testable import LyricFloat

// MARK: - LRC

@Suite struct LRCParserTests {
    @Test func parsesAndSortsLines() {
        let lines = LyricsParser.parseLRC("""
        [00:10.00]second
        [00:01.50]first
        [01:02.25]third
        """)
        #expect(lines.map(\.text) == ["first", "second", "third"])
        #expect(lines.map(\.start) == [1.5, 10, 62.25])
        #expect(lines.map(\.index) == [0, 1, 2])
        #expect(lines.allSatisfy { $0.end == nil && $0.words.isEmpty })
    }

    @Test(arguments: [
        ("[00:05]x", 5.0),
        ("[0:05.5]x", 5.5),
        ("[00:05.50]x", 5.5),
        ("[00:05.505]x", 5.505),
        ("[00:05:50]x", 5.5),     // colon before the fraction
        ("[120:00.00]x", 7200.0), // three-digit minutes
    ])
    func timestampFormats(source: String, expected: Double) {
        let lines = LyricsParser.parseLRC(source)
        #expect(lines.count == 1)
        #expect(abs((lines.first?.start ?? -1) - expected) < 1e-9)
    }

    @Test func repeatedTagsShareOneText() {
        let lines = LyricsParser.parseLRC("[00:30.00][00:10.00]chorus\n[00:20.00]verse")
        #expect(lines.map(\.text) == ["chorus", "verse", "chorus"])
        #expect(lines.map(\.start) == [10, 20, 30])
    }

    @Test func metadataTagsAndJunkAreIgnored() {
        let lines = LyricsParser.parseLRC("""
        [ar:Someone]
        [ti:Something]
        [length: 03:20]
        [by:lrc maker]
        no tag at all

        [00:01.00]sung
        """)
        #expect(lines.map(\.text) == ["sung"])
    }

    @Test func blankTimedLinesBecomeGapMarkers() {
        let lines = LyricsParser.parseLRC("[00:01.00]a\n[00:05.00]\n[00:09.00]  b  ")
        #expect(lines.map(\.text) == ["a", "", "b"])
    }

    @Test func positiveOffsetShowsLyricsEarlier() {
        let lines = LyricsParser.parseLRC("[offset:+500]\n[00:10.00]a\n[00:00.20]b")
        #expect(lines.map(\.start) == [0, 9.5])   // clamped at 0, never negative
    }

    @Test func negativeOffsetShowsLyricsLater() {
        let lines = LyricsParser.parseLRC("[offset: -250]\n[00:10.00]a")
        #expect(lines.first?.start == 10.25)
    }

    @Test func handlesBOMAndWindowsLineEndings() {
        let lines = LyricsParser.parseLRC("\u{FEFF}[00:01.00]one\r\n[00:02.00]two\r\n")
        #expect(lines.map(\.text) == ["one", "two"])
    }

    @Test func emptyInput() {
        #expect(LyricsParser.parseLRC("").isEmpty)
        #expect(LyricsParser.parseLRC("just words\nno timing").isEmpty)
    }
}

// MARK: - LRCLIB lyricsfile (word timing)

@Suite struct LyricsfileParserTests {
    static let sample = """
    version: '1.0'
    metadata:
      title: Song
      artist: Band
      duration_ms: 200000
    lines:
    - text: Hello world
      start_ms: 1000
      end_ms: 3000
      words:
      - text: 'Hello '
        start_ms: 1000
      - text: world
        start_ms: 2000
    - text: ''
      start_ms: 4000
    - text: 'It''s "quoted"'
      start_ms: 5000
      end_ms: 7000
    """

    @Test func parsesLinesWordsAndTiming() {
        let lines = LyricsParser.parseLyricsfile(Self.sample)
        #expect(lines.count == 3)
        #expect(lines[0].text == "Hello world")
        #expect(lines[0].start == 1 && lines[0].end == 3)
        #expect(lines[0].words == [LyricWord(start: 1, charStart: 0, charCount: 6),
                                   LyricWord(start: 2, charStart: 6, charCount: 5)])
        #expect(lines[1].text == "" && lines[1].start == 4 && lines[1].end == nil)
        #expect(lines[2].text == "It's \"quoted\"")
        #expect(lines[2].words.isEmpty)
    }

    @Test func metadataTitleIsNotALine() {
        #expect(!LyricsParser.parseLyricsfile(Self.sample).contains { $0.text == "Song" })
    }

    @Test func acceptsIndentedListUnderLines() {
        let indented = """
        lines:
          - text: a
            start_ms: 500
            words:
              - text: 'a'
                start_ms: 500
          - text: b
            start_ms: 1500
        """
        let lines = LyricsParser.parseLyricsfile(indented)
        #expect(lines.map(\.text) == ["a", "b"])
        #expect(lines.map(\.start) == [0.5, 1.5])
        #expect(lines[0].words.count == 1)
    }

    @Test func doubleQuotedEscapes() {
        let lines = LyricsParser.parseLyricsfile("lines:\n- text: \"say \\\"hi\\\" \\\\ bye\"\n  start_ms: 0")
        #expect(lines.first?.text == "say \"hi\" \\ bye")
    }

    @Test func dropsUntimedLinesAndSorts() {
        let lines = LyricsParser.parseLyricsfile("""
        lines:
        - text: late
          start_ms: 9000
        - text: untimed
        - text: early
          start_ms: 1000
        """)
        #expect(lines.map(\.text) == ["early", "late"])
        #expect(lines.map(\.index) == [0, 1])
    }

    @Test func partialWordTimingFallsBackToLineTiming() {
        let lines = LyricsParser.parseLyricsfile("""
        lines:
        - text: one two
          start_ms: 1000
          words:
          - text: 'one '
            start_ms: 1000
          - text: two
        """)
        #expect(lines.first?.text == "one two")
        #expect(lines.first?.words.isEmpty == true)
    }

    @Test func leadingSpaceKeepsCharacterOffsetsAligned() {
        let lines = LyricsParser.parseLyricsfile("""
        lines:
        - text: x
          start_ms: 0
          words:
          - text: ' hey '
            start_ms: 0
          - text: you
            start_ms: 500
        """)
        let line = try! #require(lines.first)
        #expect(line.text == "hey you")
        #expect(line.words.map(\.charStart) == [0, 4])
        let you = line.words[1]
        let start = line.text.index(line.text.startIndex, offsetBy: you.charStart)
        #expect(line.text[start...].hasPrefix("you"))
    }

    @Test func noLinesSection() {
        #expect(LyricsParser.parseLyricsfile("version: '1.0'\nmetadata:\n  title: x").isEmpty)
    }

    /// Every lyricsfile this Mac has cached from LRCLIB should parse into sane, ordered lines.
    /// Skipped when there is no cache (CI, fresh machine).
    @Test func realCachedLyricsParseCleanly() throws {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LyricFloat/lyrics")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var checked = 0
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(LyricsService.Record.self, from: data) else { continue }
            if let file = record.lyricsfile, record.hasWordSync == true {
                let lines = LyricsParser.parseLyricsfile(file)
                #expect(!lines.isEmpty, "\(url.lastPathComponent)")
                for (a, b) in zip(lines, lines.dropFirst()) { #expect(a.start <= b.start) }
                for line in lines {
                    for (w1, w2) in zip(line.words, line.words.dropFirst()) { #expect(w1.charStart <= w2.charStart) }
                    if let last = line.words.last { #expect(last.charStart <= line.text.count) }
                    // The karaoke curve must stay in range across the whole line.
                    if !line.words.isEmpty {
                        let next = line.start + 10
                        var last = 0.0, ok = true
                        for k in stride(from: line.start - 1, through: next, by: 0.05) {
                            let p = WordCurve.progress(line, at: k, nextStart: next)
                            if p < 0 || p > 1 || p + 1e-9 < last { ok = false }
                            last = p
                        }
                        #expect(ok, "curve out of range or backwards in \(url.lastPathComponent) line \(line.index)")
                    }
                }
                checked += 1
            }
            if let lrc = record.syncedLyrics, !lrc.isEmpty { #expect(!LyricsParser.parseLRC(lrc).isEmpty) }
        }
        _ = checked
    }
}

// MARK: - What to draw when

@Suite struct LyricFrameTests {
    func line(_ i: Int, _ start: Double, _ text: String, end: Double? = nil, words: [LyricWord] = []) -> LyricLine {
        LyricLine(index: i, start: start, end: end, text: text, words: words)
    }

    @Test func noLines() {
        let f = [LyricLine]().frame(at: 10, trackDuration: 100)
        #expect(f.id == -2 && f.isGap && f.text.isEmpty)
    }

    @Test func introBeforeFirstLine() {
        let lines = [line(0, 10, "first"), line(1, 14, "second")]
        let f = lines.frame(at: 2.5, trackDuration: 100)
        #expect(f.id == -1 && f.isGap)
        #expect(abs(f.gapProgress - 0.25) < 1e-9)
        #expect(f.gapRemaining == 7.5 && f.gapLength == 10)
        #expect(f.next == "first")
    }

    @Test func firstLineAtZero() {
        let f = [line(0, 0, "go")].frame(at: 0, trackDuration: 10)
        #expect(f.id == 0 && !f.isGap && f.text == "go" && f.progress == 0)
    }

    @Test func lineTimedSweepRisesAndClamps() {
        let lines = [line(0, 0, "a short line"), line(1, 10, "next")]
        var last = -1.0
        for t in stride(from: 0.0, to: 10, by: 0.1) {
            let f = lines.frame(at: t, trackDuration: 60)
            #expect(f.id == 0)
            #expect(f.progress >= last && f.progress <= 1)
            last = f.progress
        }
        #expect(last == 1)
        #expect(lines.frame(at: 5, trackDuration: 60).next == "next")
    }

    @Test func knownEndTimeDrivesTheSweep() {
        let lines = [line(0, 0, "abc", end: 2), line(1, 5, "next")]
        #expect(abs(lines.frame(at: 1, trackDuration: 60).progress - 0.5) < 1e-9)
        #expect(lines.frame(at: 2.5, trackDuration: 60).progress == 1)
    }

    @Test func blankLineIsAGapPointingAtTheNextSungLine() {
        let lines = [line(0, 0, "a"), line(1, 4, ""), line(2, 6, ""), line(3, 12, "b")]
        let f = lines.frame(at: 5, trackDuration: 60)
        #expect(f.isGap && f.id == 1 && f.lineIndex == 1)
        #expect(abs(f.gapProgress - 0.5) < 1e-9)
        #expect(f.next == "b")   // skips the second blank
    }

    @Test func longSilenceAfterASungLineBecomesABreak() {
        // Line-timed: estimated end = 0 + max(4, 1*0.12+2) = 4; next line 30s later.
        let lines = [line(0, 0, "x"), line(1, 30, "y")]
        #expect(!lines.frame(at: 5, trackDuration: 60).isGap)           // still within the grace period
        let f = lines.frame(at: 10, trackDuration: 60)
        #expect(f.isGap && f.id == 100_000 && f.lineIndex == 0)
        #expect(f.next == "y")
        #expect(abs(f.gapRemaining - 20) < 1e-9)
    }

    /// A short blank between sung lines keeps the line before it up: no dots flash in between.
    @Test func shortBlankKeepsTheLine() {
        let lines = [line(0, 0, "a"), line(1, 4, ""), line(2, 5.5, "b"), line(3, 20, ""), line(4, 21, "c")]
        let f = lines.frame(at: 4.5, trackDuration: 60)
        #expect(!f.isGap && f.id == 0 && f.text == "a" && f.progress == 1 && f.next == "b")
        #expect(lines.frame(at: 5.6, trackDuration: 60).text == "b")
        // A blank before any singing is still the intro.
        let intro = [line(0, 0, ""), line(1, 2, "first")]
        #expect(intro.frame(at: 1, trackDuration: 60).isGap)
        // A long blank is still a break, and a breath doesn't hide the long silence before it.
        #expect(lines.frame(at: 12, trackDuration: 60).isGap)
        #expect(lines.frame(at: 20.5, trackDuration: 60).isGap)
    }

    @Test func shortPauseIsNotABreak() {
        let lines = [line(0, 0, "x"), line(1, 9, "y")]
        #expect(!lines.frame(at: 8, trackDuration: 60).isGap)
    }

    @Test func knownEndUsesTheShorterThreshold() {
        // Known end at 2s, next at 9s: 7s of silence > 6s threshold.
        let lines = [line(0, 0, "x", end: 2), line(1, 9, "y")]
        #expect(lines.frame(at: 4, trackDuration: 60).isGap)
    }

    @Test func lastLineRunsToTheEndOfTheTrack() {
        let lines = [line(0, 0, "only")]
        let f = lines.frame(at: 3, trackDuration: 0)          // unknown duration: still sane
        #expect(f.id == 0 && f.next == nil)
        let g = lines.frame(at: 200, trackDuration: 0)
        #expect(g.progress == 1)
    }

    @Test func wordTimedLineUsesTheCurve() {
        let words = [LyricWord(start: 0, charStart: 0, charCount: 4), LyricWord(start: 1, charStart: 4, charCount: 3)]
        let lines = [line(0, 0, "one two", end: 2, words: words), line(1, 5, "z")]
        let f = lines.frame(at: 1, trackDuration: 60)
        #expect(abs(f.progress - 4.0 / 7.0) < 1e-6)
    }
}

extension LyricFrameTests {
    /// The next line appears `lead` seconds early, but its karaoke fill waits for its real start.
    @Test func leadShowsTheNextLineEarlyWithoutFillingIt() {
        let lines = [line(0, 0, "first"), line(1, 5, "second")]
        #expect(lines.frame(at: 4.85, trackDuration: 60).text == "first")
        let early = lines.frame(at: 4.85, trackDuration: 60, lead: 0.22)
        #expect(early.text == "second" && early.progress == 0)
        #expect(lines.frame(at: 5.5, trackDuration: 60, lead: 0.22).progress > 0)
        // Before the first line, too.
        #expect(lines.frame(at: -0.1, trackDuration: 60, lead: 0.22).text == "first")
    }
}

@Suite struct NextChangeTests {
    static let lines: [LyricLine] = {
        func l(_ start: Double, _ text: String, end: Double? = nil) -> LyricLine {
            LyricLine(index: 0, start: start, end: end, text: text, words: [])
        }
        let raw = [
            l(4, "first line of the song"), l(7.5, "second"), l(7.5, "same timestamp"), l(9, ""),
            l(14, "after a marked gap"), l(16, ""), l(17, "then a long silence follows this one"),
            l(40, "word timed", end: 42), l(55, "last line"),
        ]
        return raw.enumerated().map { LyricLine(index: $0.offset, start: $0.element.start, end: $0.element.end,
                                                text: $0.element.text, words: []) }
    }()

    /// Wherever the frame changes between two nearby positions, `nextChange` must point into that
    /// step; wherever it doesn't, `nextChange` must point past it.
    @Test(arguments: [0.0, 0.22])
    func agreesWithFrameEverywhere(lead: Double) {
        let lines = Self.lines, duration = 80.0, step = 0.01
        var changes = 0
        var pos = -1.0
        while pos < duration + 5 {
            let a = lines.frame(at: pos, trackDuration: duration, lead: lead).id
            let b = lines.frame(at: pos + step, trackDuration: duration, lead: lead).id
            let next = lines.nextChange(after: pos, trackDuration: duration, lead: lead)
            if a != b {
                changes += 1
                #expect(next != nil && next! > pos && next! <= pos + step + 1e-9, "pos \(pos): \(a) -> \(b), next \(String(describing: next))")
            } else {
                #expect(next == nil || next! > pos + step - 1e-9, "pos \(pos): no change but next \(String(describing: next))")
            }
            pos += step
        }
        // 7 line starts (two share a timestamp; the 1 s blank at 16 is only a breath) + 3 breaks
        // (after the long-silence line, the word-timed line and the last line).
        #expect(changes == 10)
    }

    @Test func nothingChangesAfterTheEnd() {
        #expect(Self.lines.nextChange(after: 79, trackDuration: 80) == nil)
        #expect([LyricLine]().nextChange(after: 0, trackDuration: 80) == nil)
    }
}

@Suite struct WordCurveTests {
    let line = LyricLine(index: 0, start: 1, end: 4, text: "one two three", words: [
        LyricWord(start: 1, charStart: 0, charCount: 4),
        LyricWord(start: 1.5, charStart: 4, charCount: 4),
        LyricWord(start: 3, charStart: 8, charCount: 5),
    ])

    @Test func boundaries() {
        #expect(WordCurve.progress(line, at: 0, nextStart: 6) == 0)
        #expect(WordCurve.progress(line, at: 1, nextStart: 6) == 0)
        #expect(WordCurve.progress(line, at: 4, nextStart: 6) == 1)
        #expect(WordCurve.progress(line, at: 100, nextStart: 6) == 1)
    }

    @Test func passesThroughEachWordStart() {
        let total = Double(line.text.count)
        for w in line.words {
            #expect(abs(WordCurve.progress(line, at: w.start, nextStart: 6) - Double(w.charStart) / total) < 1e-9)
        }
    }

    @Test func neverRunsBackwards() {
        var last = 0.0
        for t in stride(from: 0.9, through: 4.1, by: 0.001) {
            let p = WordCurve.progress(line, at: t, nextStart: 6)
            #expect(p + 1e-12 >= last)
            last = p
        }
    }

    @Test func duplicateAndSingleWordTimes() {
        let dup = LyricLine(index: 0, start: 0, end: nil, text: "ab cd", words: [
            LyricWord(start: 0, charStart: 0, charCount: 3), LyricWord(start: 0, charStart: 3, charCount: 2),
        ])
        let p = WordCurve.progress(dup, at: 0.4, nextStart: 10)   // end = 0 + 0.8 when no end is known
        #expect(p > 0 && p < 1)
        let single = LyricLine(index: 0, start: 0, end: nil, text: "hi", words: [LyricWord(start: 2, charStart: 0, charCount: 2)])
        #expect(WordCurve.progress(single, at: 2.4, nextStart: 2.5) > 0)
        #expect(WordCurve.progress(single, at: 2.6, nextStart: 2.5) == 1)
    }
}

// MARK: - Service helpers

@Suite struct LyricsServiceHelperTests {
    @Test(arguments: [
        ("Song - Remastered 2011", "Song"),
        ("Song (feat. Someone)", "Song"),
        ("Song [ft. A & B]", "Song"),
        ("Song (with Other)", "Song"),
        ("Anti-Hero", "Anti-Hero"),
        ("Plain", "Plain"),
        ("  Spaced  ", "Spaced"),
    ])
    func cleanTitle(input: String, expected: String) {
        #expect(LyricsService.cleanTitle(input) == expected)
    }

    @Test func statePriority() {
        typealias R = LyricsService.Record
        #expect(LyricsService.state(from: R(instrumental: true, syncedLyrics: "[00:01.00]x")) == .instrumental)
        if case .synced(let l, let words) = LyricsService.state(from: R(syncedLyrics: "[00:01.00]x")) {
            #expect(l.count == 1 && !words)
        } else { Issue.record("expected synced") }
        let file = "lines:\n- text: a\n  start_ms: 0\n  words:\n  - text: a\n    start_ms: 0"
        if case .synced(_, let words) = LyricsService.state(from: R(hasWordSync: true, syncedLyrics: "[00:01.00]x", lyricsfile: file)) {
            #expect(words)
        } else { Issue.record("expected word-synced") }
        // Broken lyricsfile falls back to the LRC.
        if case .synced(_, let words) = LyricsService.state(from: R(hasWordSync: true, syncedLyrics: "[00:01.00]x", lyricsfile: "junk")) {
            #expect(!words)
        } else { Issue.record("expected LRC fallback") }
        #expect(LyricsService.state(from: R(plainLyrics: "words")) == .plain)
        #expect(LyricsService.state(from: R(plainLyrics: "words", syncedLyrics: "no timing")) == .plain)
        #expect(LyricsService.state(from: R()) == .notFound)
    }

    @Test func bestMatchPrefersWordSyncThenClosestLength() {
        typealias R = LyricsService.Record
        let t = TrackInfo(id: "x", name: "n", artist: "a", album: "b", duration: 200, artworkURL: "")
        let results = [
            R(id: 1, duration: 201, syncedLyrics: "[00:01.00]x"),
            R(id: 2, duration: 199.5, syncedLyrics: "[00:01.00]x"),
            R(id: 3, duration: 210, hasWordSync: true, syncedLyrics: "[00:01.00]x"),  // too far off
            R(id: 4, duration: 200, plainLyrics: "plain only"),                      // not synced
        ]
        #expect(LyricsService.bestMatch(results, for: t)?.id == 2)
        let withWords = results + [R(id: 5, duration: 203, hasWordSync: true, lyricsfile: "x")]
        #expect(LyricsService.bestMatch(withWords, for: t)?.id == 5)
        #expect(LyricsService.bestMatch([], for: t) == nil)
        // A result with no duration is accepted as a match.
        #expect(LyricsService.bestMatch([R(id: 6, syncedLyrics: "[00:01.00]x")], for: t)?.id == 6)
    }

    @Test func cacheFileNamesAreSafe() {
        #expect(LyricsService.cacheFileName(for: "spotify:track:abc123") == "spotify_track_abc123.json")
        let local = LyricsService.cacheFileName(for: "spotify:local:AC/DC:Back+in/Black:Shoot:210")
        #expect(!local.contains("/") && !local.contains(":"))
        #expect(LyricsService.cacheFileName(for: String(repeating: "x", count: 1000)).count <= 205)
        #expect(LyricsService.cacheFileName(for: "émoji🎵") == "_moji_.json")
    }
}

// MARK: - Matching the right song

@Suite struct SongMatchTests {
    typealias R = LyricsService.Record
    static let lrc = "[00:01.00]x"

    @Test(arguments: [
        ("Don’t Stop (Me) Now!", "dont stop me now"),
        ("Beyoncé", "beyonce"),
        ("  Rock & Roll  ", "rock and roll"),
        ("AC/DC", "ac dc"),
        ("", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(SongMatch.normalize(input) == expected)
    }

    @Test func titles() {
        #expect(SongMatch.titleScore("Yellow", "yellow") == 2)
        #expect(SongMatch.titleScore("Yellow - Remastered 2011", "Yellow") == 2)
        #expect(SongMatch.titleScore("Yellow (feat. Someone)", "Yellow [Live]") == 2)
        #expect(SongMatch.titleScore("Yellow Submarine", "Yellow Submarines") == 1)
        #expect(SongMatch.titleScore("Love", "Love Story") == 0)
        #expect(SongMatch.titleScore("Yellow", "Clocks") == 0)
        // A title that is only a bracket still compares as itself.
        #expect(SongMatch.titleScore("(Untitled)", "Untitled") == 2)
        // Different scripts can't be compared, so they are not ruled out.
        #expect(SongMatch.titleScore("Сектор Газа", "Sektor Gaza") == 1)
        #expect(SongMatch.titleScore("", "Yellow") == 1)
    }

    @Test func artists() {
        #expect(SongMatch.artists("A, B & C feat. D") == ["a", "b", "c", "d"])
        #expect(SongMatch.sameArtist("Coldplay", "coldplay"))
        #expect(SongMatch.sameArtist("Daft Punk", "Daft Punk feat. Pharrell Williams"))
        #expect(SongMatch.sameArtist("Pharrell Williams", "Daft Punk, Pharrell Williams"))
        #expect(SongMatch.sameArtist("Tyler, The Creator", "Tyler, The Creator"))
        #expect(SongMatch.sameArtist("Florence + The Machine", "Florence and the Machine"))
        #expect(!SongMatch.sameArtist("Coldplay", "Radiohead"))
        #expect(SongMatch.sameArtist("", "Radiohead"))           // local file with no artist
        #expect(SongMatch.sameArtist("Кино", "Kino"))            // can't compare
    }

    @Test func aDifferentSongOfTheSameLengthIsNotAMatch() {
        let t = TrackInfo(id: "x", name: "Yellow", artist: "Coldplay", album: "", duration: 200, artworkURL: "")
        let wrongTitle = R(id: 1, trackName: "Clocks", artistName: "Coldplay", duration: 200, syncedLyrics: Self.lrc)
        let wrongArtist = R(id: 2, trackName: "Yellow", artistName: "Someone Else", duration: 200, syncedLyrics: Self.lrc)
        #expect(LyricsService.bestMatch([wrongTitle, wrongArtist], for: t) == nil)
        let right = R(id: 3, trackName: "Yellow", artistName: "Coldplay", duration: 202, syncedLyrics: Self.lrc)
        #expect(LyricsService.bestMatch([wrongTitle, wrongArtist, right], for: t)?.id == 3)
    }

    @Test func theExactTitleBeatsACloseOneEvenWithWordTiming() {
        let t = TrackInfo(id: "x", name: "Yellow Submarine", artist: "The Beatles", album: "", duration: 160, artworkURL: "")
        let close = R(id: 1, trackName: "Yellow Submarines", artistName: "The Beatles", duration: 160, hasWordSync: true, lyricsfile: "x")
        let exact = R(id: 2, trackName: "Yellow Submarine - Remastered 2009", artistName: "The Beatles", duration: 161, syncedLyrics: Self.lrc)
        #expect(LyricsService.bestMatch([close, exact], for: t)?.id == 2)
    }

    @Test func oldCacheFilesAreCheckedAgainstTheTrack() {
        let t = TrackInfo(id: "x", name: "Yellow", artist: "Coldplay", album: "", duration: 200, artworkURL: "")
        let wrong = R(trackName: "Clocks", artistName: "Coldplay", syncedLyrics: Self.lrc)
        #expect(!LyricsService.cacheIsValid(wrong, for: t, age: 10))
        // Once this app has checked and saved a record it is trusted.
        var checked = wrong
        checked.checked = 1
        #expect(LyricsService.cacheIsValid(checked, for: t, age: 10))
        let right = R(trackName: "Yellow", artistName: "Coldplay", syncedLyrics: Self.lrc)
        #expect(LyricsService.cacheIsValid(right, for: t, age: 1e9))
        // Unsynced records are looked up again after a few days.
        let plain = R(trackName: "Yellow", artistName: "Coldplay", plainLyrics: "words")
        #expect(LyricsService.cacheIsValid(plain, for: t, age: 60))
        #expect(!LyricsService.cacheIsValid(plain, for: t, age: LyricsService.unsyncedCacheLifetime + 1))
        #expect(LyricsService.cacheIsValid(R(instrumental: true), for: t, age: 1e9))
    }
}

// MARK: - Racing the two lookups

@Suite struct LyricsResolveTests {
    typealias R = LyricsService.Record
    struct Offline: Error {}
    static let synced = R(id: 1, syncedLyrics: "[00:01.00]x")
    static let found = R(id: 2, syncedLyrics: "[00:01.00]y")
    static let plain = R(id: 3, plainLyrics: "words")

    static func after(_ seconds: Double, _ r: R?) -> @Sendable () async throws -> R? {
        { try await Task.sleep(for: .seconds(seconds)); return r }
    }

    @Test func exactAnswerWinsWithoutWaitingForTheSearch() async {
        let t0 = Date()
        let out = await LyricsService.resolve(exact: Self.after(0, Self.synced), fuzzy: Self.after(5, Self.found))
        #expect(out.record?.id == 1 && !out.failed)
        #expect(Date().timeIntervalSince(t0) < 2)        // the slow search was cancelled
    }

    @Test func searchFillsInWhenTheExactLookupHasNothing() async {
        let out = await LyricsService.resolve(exact: Self.after(0, nil), fuzzy: Self.after(0.05, Self.found))
        #expect(out.record?.id == 2 && !out.failed)
    }

    @Test func searchHitWaitsBrieflyForTheExactLookup() async {
        // Exact arrives inside the grace period: it is preferred.
        let a = await LyricsService.resolve(grace: 1, exact: Self.after(0.15, Self.synced), fuzzy: Self.after(0, Self.found))
        #expect(a.record?.id == 1)
        // Exact is slow: the search hit is shown instead of waiting for it.
        let t0 = Date()
        let b = await LyricsService.resolve(grace: 0.1, exact: Self.after(5, Self.synced), fuzzy: Self.after(0, Self.found))
        #expect(b.record?.id == 2)
        #expect(Date().timeIntervalSince(t0) < 2)
    }

    @Test func unsyncedExactRecordIsTheFallback() async {
        let a = await LyricsService.resolve(exact: Self.after(0, Self.plain), fuzzy: Self.after(0.05, nil))
        #expect(a.record?.id == 3 && !a.failed)
        let b = await LyricsService.resolve(exact: Self.after(0, Self.plain), fuzzy: Self.after(0.05, Self.found))
        #expect(b.record?.id == 2)
    }

    @Test func nothingAnywhereIsNotFoundButAnErrorIsAFailure() async {
        let none = await LyricsService.resolve(exact: Self.after(0, nil), fuzzy: Self.after(0, nil))
        #expect(none.record == nil && !none.failed)
        let offline = await LyricsService.resolve(exact: { throw Offline() }, fuzzy: { throw Offline() })
        #expect(offline.record == nil && offline.failed)
        // One side answered "nothing", the other never answered: still not a real "not found".
        let half = await LyricsService.resolve(exact: Self.after(0, nil), fuzzy: { throw Offline() })
        #expect(half.record == nil && half.failed)
        // An error on one side doesn't hide a hit on the other.
        let hit = await LyricsService.resolve(exact: { throw Offline() }, fuzzy: Self.after(0, Self.found))
        #expect(hit.record?.id == 2 && !hit.failed)
    }
}

// MARK: - Live service (off by default: LYRICFLOAT_LIVE=1 swift test --filter LiveLookupTests)

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LYRICFLOAT_LIVE"] == "1"), .serialized)
struct LiveLookupTests {
    static func remove(_ id: String) {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LyricFloat/lyrics", isDirectory: true)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(LyricsService.cacheFileName(for: id)))
    }

    @Test(arguments: [
        ("Yellow", "Coldplay", "Parachutes", 267.0),
        ("Bohemian Rhapsody - Remastered 2011", "Queen", "A Night At The Opera (2011 Remaster)", 354.0),
        ("Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Daft Punk", "Random Access Memories", 369.0),
    ])
    func knownSongsAreFoundQuickly(name: String, artist: String, album: String, duration: Double) async {
        let t = TrackInfo(id: "livetest:\(name)", name: name, artist: artist, album: album, duration: duration, artworkURL: "")
        Self.remove(t.id)
        defer { Self.remove(t.id) }
        let t0 = Date()
        let state = await LyricsService.shared.lyrics(for: t)
        let took = Date().timeIntervalSince(t0)
        var summary = "\(state)".prefix(12)
        if case .synced(let lines, let words) = state { summary = "synced \(lines.count) lines words=\(words)" }
        print("LIVE \(name): \(summary) in \(String(format: "%.2f", took))s")
        if case .synced = state {} else { Issue.record("expected synced lyrics, got \(summary)") }
    }

    @Test func nonsenseIsNotFoundRatherThanOffline() async {
        let t = TrackInfo(id: "livetest:none", name: "Zzqxv Plorth Unsung 9931", artist: "Nobody Qwfp", album: "", duration: 123, artworkURL: "")
        Self.remove(t.id)
        let t0 = Date()
        let state = await LyricsService.shared.lyrics(for: t)
        print("LIVE nonsense: \(state) in \(String(format: "%.2f", Date().timeIntervalSince(t0)))s")
        #expect(state == .notFound)
    }
}
