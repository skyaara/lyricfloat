import Foundation

/// Dev aid for recording demos without showing anyone's real lyrics or cover art.
///
/// `LYRICFLOAT_DEMO_SONG=/path/song.yaml` replaces every track's lyrics with that file (LRCLIB
/// `lyricsfile` format, word timing allowed) and its title, artist and album with the file's
/// `metadata:` block. `LYRICFLOAT_DEMO_ART=/path/cover.png` replaces the cover. Spotify still
/// supplies the clock (position, play/pause) and the audio for the beat bars.
struct DemoSong {
    let title: String?
    let artist: String?
    let album: String?
    let artPath: String?
    let lines: [LyricLine]

    static let current: DemoSong? = {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LYRICFLOAT_DEMO_SONG"],
              let source = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return DemoSong(source: source, artPath: env["LYRICFLOAT_DEMO_ART"])
    }()

    init(source: String, artPath: String?) {
        func meta(_ key: String) -> String? {
            for row in source.components(separatedBy: "\n") {
                let t = row.trimmingCharacters(in: .whitespaces)
                guard row.hasPrefix("  "), t.hasPrefix(key + ":") else { continue }
                let v = t.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                return v.isEmpty ? nil : v
            }
            return nil
        }
        title = meta("title")
        artist = meta("artist")
        album = meta("album")
        self.artPath = artPath
        lines = LyricsParser.parseLyricsfile(source)
    }

    func applied(to t: TrackInfo) -> TrackInfo {
        var t = t
        if let title { t.name = title }
        if let artist { t.artist = artist }
        if let album { t.album = album }
        if let artPath { t.artworkURL = URL(fileURLWithPath: artPath).absoluteString }
        return t
    }

    var state: LyricsState {
        .synced(lines, wordSynced: lines.contains { !$0.words.isEmpty })
    }
}
