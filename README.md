<div align="center">

<img src=".github/media/icon.png" width="96" alt="">

# LyricFloat

**Synced Spotify lyrics, word by word, in a small Mac window that floats over everything.**

[![CI](https://github.com/skyaara/lyricfloat/actions/workflows/ci.yml/badge.svg)](https://github.com/skyaara/lyricfloat/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/skyaara/lyricfloat)](https://github.com/skyaara/lyricfloat/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/skyaara/lyricfloat/total)](https://github.com/skyaara/lyricfloat/releases)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)](#install)
[![MIT licence](https://img.shields.io/github/license/skyaara/lyricfloat)](LICENSE)
[![Stars](https://img.shields.io/github/stars/skyaara/lyricfloat?style=social)](https://github.com/skyaara/lyricfloat/stargazers)

**[Download for macOS](https://github.com/skyaara/lyricfloat/releases/latest/download/LyricFloat.dmg)** ·
[Website and playable demo](https://lyricfloat.aakashreddy.com) ·
[What's new](CHANGELOG.md) ·
[Report a bug](https://github.com/skyaara/lyricfloat/issues/new/choose)

<img src=".github/media/hero.gif" width="800" alt="The LyricFloat window: each word of the line lights up as it is sung">

</div>

<p align="center">
<img src=".github/media/apps.gif" width="49%" alt="LyricFloat staying on top while the Mac switches from a browser to a full-screen game">
<img src=".github/media/settings.gif" width="49%" alt="Right-clicking LyricFloat to switch to frosted glass and change the text size">
</p>

- **Over every app.** Drag it anywhere. It stays put across full-screen Spaces, games and video.
- **Your size, your look.** A one-line strip, a bar or a card of lyrics, in the album's colours
  or frosted glass. The text grows to fill the window, and long lines wrap.
- **Word by word.** A karaoke sweep when the lyrics have word timing, line by line otherwise.
- **Beat bars** in the intro and instrumental breaks, kicking with Spotify's own audio.
- **Controls in the window.** Play, pause and skip. ⌥⌘L hides and shows it.
- **Out of the way.** Click-through mode, a sync offset and open at login, all on right-click.
- **Small and native.** One Swift app, universal, no dependencies, about 2 MB to download.

## Install

Needs macOS 15 or later and the Spotify desktop app. The app is signed and notarized.

1. [Download LyricFloat](https://github.com/skyaara/lyricfloat/releases/latest/download/LyricFloat.dmg)
   and drag it into Applications.
2. Open it with Spotify running, and allow it to control Spotify when macOS asks.
3. Press play. For beat bars, also allow System Audio Recording; you can turn them off in the menu.

On first launch a short welcome walks through these steps. There is no Dock icon: settings are
in the menu-bar icon and on right-click of the window.

## Privacy

No account, no login, no analytics, no update checks. Lyrics come from [LRCLIB](https://lrclib.net).

<details>
<summary>Everything LyricFloat does on your Mac</summary>

- **Spotify**: reads the current track and position, and sends play, pause and skip, through
  Apple Events. No Spotify account, login or API key is involved.
- **Network**: two kinds of request, and nothing else. To `lrclib.net`, with the track's title,
  artist, album and length, to find its lyrics; and to the address Spotify gives for the track's
  cover image, for the window's colours.
- **Audio**: with beat bars on, Spotify's audio is tapped and analysed on the Mac. It is never
  recorded or sent anywhere.
- **Files**: lyrics are cached in `~/Library/Caches/LyricFloat`. A diagnostics log at
  `~/Library/Logs/LyricFloat.log` (playback and window state, and which app is in front, to
  chase down glitches) stays on the Mac and starts over once it passes about 2 MB.

</details>

## Build from source

Needs Xcode 16 or later (Swift 6 toolchain). There are no dependencies.

```bash
swift test                 # logic tests; no Spotify, network or permissions needed
SIGN_ID=- ./build.sh       # build/LyricFloat.app, ad-hoc signed
```

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the
setup, a map of the code, and how releases are made. Please follow the
[code of conduct](CODE_OF_CONDUCT.md), and report security problems
[privately](SECURITY.md).

## Licence and credits

[MIT](LICENSE). LyricFloat works with the Spotify desktop app and is not affiliated with Spotify.
The song in the pictures is "Meet You Again" by PHILLBUCK, used under the
[Pixabay Content License](https://pixabay.com/music/pop-meet-you-again-219500/).
