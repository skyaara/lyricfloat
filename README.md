# LyricFloat

[![CI](https://github.com/skyaara/lyricfloat/actions/workflows/ci.yml/badge.svg)](https://github.com/skyaara/lyricfloat/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/skyaara/lyricfloat)](https://github.com/skyaara/lyricfloat/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/skyaara/lyricfloat/total)](https://github.com/skyaara/lyricfloat/releases)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)](#install)
[![MIT licence](https://img.shields.io/github/license/skyaara/lyricfloat)](LICENSE)
[![Stars](https://img.shields.io/github/stars/skyaara/lyricfloat?style=social)](https://github.com/skyaara/lyricfloat/stargazers)

[![The LyricFloat window showing a lyric line, sung words lit](.github/hero.jpg)](https://lyricfloat.aakashreddy.com)

Synced lyrics for whatever Spotify is playing, word by word, in a small Mac window that floats
over everything, including full-screen apps, games and video.

**[lyricfloat.aakashreddy.com](https://lyricfloat.aakashreddy.com)** has a playable demo and the
download.

- Word-by-word karaoke sweep when the lyrics have word timing, line by line otherwise.
- Stays on top of full-screen Spaces. Drag it anywhere; resize it into a one-line strip, a bar or
  a card of lyrics.
- Two looks: colours taken from the album cover, or frosted glass.
- Beat bars during instrumental parts, driven by Spotify's own audio.
- Play, pause and skip from the window. ⌥⌘L hides and shows it.
- Click-through mode, text size, a sync offset, and open at login, all from the right-click menu.

Lyrics come from [LRCLIB](https://lrclib.net). LyricFloat works with the Spotify desktop app and
is not affiliated with Spotify.

## Install

Needs macOS 15 or later and the Spotify desktop app.

1. Download the latest build from [Releases](../../releases/latest) and move LyricFloat into
   Applications.
2. Open it with Spotify running, and allow it to control Spotify when macOS asks.
3. Press play. For beat bars, also allow System Audio Recording; you can turn them off in the menu.

LyricFloat has no Dock icon. Its settings are in the menu-bar icon and on right-click of the window.

## What it does on your Mac

- **Spotify**: reads the current track and position, and sends play, pause and skip, through
  Apple Events. No Spotify account, login or API key is involved.
- **Network**: two kinds of request, and nothing else. To `lrclib.net`, with the track's title,
  artist, album and length, to find its lyrics; and to the address Spotify gives for the track's
  cover image, for the window's colours. There are no analytics and no update checks.
- **Audio**: with beat bars on, Spotify's audio is tapped and analysed on the Mac. It is never
  recorded or sent anywhere.
- **Files**: lyrics are cached in `~/Library/Caches/LyricFloat`. A diagnostics log at
  `~/Library/Logs/LyricFloat.log` (playback and window state, and which app is in front, to
  chase down glitches) stays on the Mac and is capped at about 2 MB.

## Build from source

Needs Xcode 16 or later (Swift 6 toolchain). There are no dependencies.

```bash
swift test                 # logic tests; no Spotify, network or permissions needed
SIGN_ID=- ./build.sh       # build/LyricFloat.app, ad-hoc signed
./build.sh                 # the same, signed with your Developer ID certificate if you have one
```

`FAST=1` builds for this Mac's architecture only. An ad-hoc build is a new identity every time, so
macOS asks for the Spotify permission again after each one; signing with a certificate avoids that.

The code is one SwiftPM executable target in `Sources/LyricFloat`:

| File | What is in it |
|---|---|
| `App.swift` | The floating panel, menus, resizing, the global hotkey |
| `FloaterView.swift`, `SweepLine.swift` | The SwiftUI layouts and the karaoke sweep |
| `PlayerModel.swift`, `Spotify.swift` | Track state and the Apple Events bridge to Spotify |
| `Lyrics.swift` | LRCLIB client, cache, and the lyrics parsers |
| `AudioBeat.swift` | The audio tap and beat analysis |
| `DemoSong.swift`, `DemoPlayer.swift` | Demo mode for filming (below) |

## Releasing

Releases are built by [`.github/workflows/release.yml`](.github/workflows/release.yml) when a
version tag is pushed.

1. Set `CFBundleShortVersionString`, `CFBundleVersion` and `LFReleaseName` in `Info.plist`.
2. Tag the commit with the release name in lower case, spaces as dashes, and push the tag:
   `LFReleaseName` "1.0 RC5" is tag `v1.0-rc5`.

   ```bash
   git tag v1.0-rc5 && git push origin v1.0-rc5
   ```

The workflow runs the tests, signs the app with a Developer ID certificate, notarizes it, and
publishes a GitHub release with `LyricFloat-<name>.dmg` and `.zip`, the same two files as
`LyricFloat.dmg` and `LyricFloat.zip` (so `releases/latest/download/LyricFloat.zip` always points
at the newest), and their SHA-256 sums.

It needs these repository secrets:

| Secret | What it is |
|---|---|
| `MACOS_CERTIFICATE_P12` | The Developer ID Application certificate and its private key, exported as a `.p12` and base64-encoded |
| `MACOS_CERTIFICATE_PASSWORD` | The password set when exporting the `.p12` |
| `NOTARY_APPLE_ID` | The Apple ID of the developer account |
| `NOTARY_TEAM_ID` | The account's ten-character Team ID |
| `NOTARY_PASSWORD` | An app-specific password for that Apple ID, from account.apple.com |

Running the workflow by hand from the Actions tab is a trial: it signs and notarizes the current
commit and attaches the files to the run without publishing anything, which is the way to check
the secrets work. `./release.sh` does the same on your own Mac, using the certificate in your
keychain.

## Demo mode

For screenshots and films, LyricFloat can play a local song with its own timed lyrics instead of
Spotify, so no real listening history appears on screen. It is switched on with environment
variables:

```bash
open -n build/LyricFloat.app \
  --env LYRICFLOAT_DEMO_AUDIO=/path/song.mp3 \
  --env LYRICFLOAT_DEMO_SONG=/path/song.yaml \
  --env LYRICFLOAT_DEMO_ART=/path/cover.png
```

`song.yaml` is in LRCLIB's `lyricsfile` format. `DemoSong.swift` and `DemoPlayer.swift` document
the rest (`LYRICFLOAT_DEMO_START`, `LYRICFLOAT_DEMO_PAUSED` and others). No song ships with the
code.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

[MIT](LICENSE).
