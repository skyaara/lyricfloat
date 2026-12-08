# Contributing to LyricFloat

Thanks for wanting to help. LyricFloat is a small app, so the process is light. By taking part
you agree to the [code of conduct](CODE_OF_CONDUCT.md).

- [Reporting a bug](#reporting-a-bug)
- [Suggesting a feature](#suggesting-a-feature)
- [Changing the code](#changing-the-code)
- [A map of the code](#a-map-of-the-code)
- [Demo mode](#demo-mode)
- [Releasing](#releasing) (maintainers)

## Reporting a bug

[Open a bug report](https://github.com/skyaara/lyricfloat/issues/new/choose). The form asks for:

- your macOS version and LyricFloat version (the grey line above Quit in the right-click menu),
- the song, if the problem is with one track's lyrics or timing,
- what you expected and what happened. A screenshot or short recording helps a lot.

Wrong or missing lyrics for a song usually come from [LRCLIB](https://lrclib.net), which anyone
can correct. Check the song there first.

Found a security problem? Don't open an issue; see [SECURITY.md](SECURITY.md).

## Suggesting a feature

Open a feature request and describe the problem before the solution. LyricFloat is meant to stay
small: one window, Spotify, no account. Ideas that fit that get in fastest.

## Changing the code

You need a Mac on macOS 15 or later with Xcode 16 or later. There are no dependencies to install.

1. Fork, and make a branch from `main`.
2. Build and test:

   ```bash
   swift test                                   # no Spotify, network or permissions needed
   SIGN_ID=- FAST=1 ./build.sh && open build/LyricFloat.app
   ```

   `FAST=1` builds for your Mac's architecture only. An ad-hoc build (`SIGN_ID=-`) is a new
   identity every time, so macOS asks for the Spotify permission again after each one; plain
   `./build.sh` signs with your Developer ID certificate, if you have one, and avoids that.

3. Open a pull request that says what changed and how you checked it. CI runs the tests and
   builds the app on every pull request. For anything large, open an issue first so the work
   isn't wasted.

A few things that keep reviews quick:

- **No dependencies.** The app is one SwiftPM target with no packages.
- **Test what can be tested.** Logic that needs no Spotify, network or window belongs in a test
  under `Tests/LyricFloatTests`.
- **No new services.** LyricFloat talks to Spotify through Apple Events, and to the network only
  for LRCLIB and the cover image. A change that adds another service, an account or any tracking
  needs an issue first, and the README's privacy section must stay true.
- **Comments explain why, not what.**
- **One change per pull request**, with a commit message that says what it does.

## A map of the code

Everything is in `Sources/LyricFloat`:

| File | What is in it |
|---|---|
| `App.swift` | The floating panel, menus, resizing, the global hotkey |
| `Onboarding.swift` | The first-launch welcome that connects Spotify |
| `FloaterView.swift`, `SweepLine.swift` | The SwiftUI layouts and the karaoke sweep |
| `PlayerModel.swift`, `Spotify.swift` | Track state and the Apple Events bridge to Spotify |
| `Lyrics.swift` | LRCLIB client, cache, and the lyrics parsers |
| `Artwork.swift` | The cover image and the colours taken from it |
| `AudioBeat.swift` | The audio tap and beat analysis |
| `DemoSong.swift`, `DemoPlayer.swift` | Demo mode (below) |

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

## Releasing

Releases are built by [`.github/workflows/release.yml`](.github/workflows/release.yml) when a
version tag is pushed.

1. Set `CFBundleShortVersionString`, `CFBundleVersion` and `LFReleaseName` in `Info.plist`.
   Add the release to [`CHANGELOG.md`](CHANGELOG.md).
2. Tag the commit with the release name in lower case, spaces as dashes, and push the tag:
   `LFReleaseName` "1.1 RC1" is tag `v1.1-rc1`.

   ```bash
   git tag v1.1-rc1 && git push origin v1.1-rc1
   ```

The workflow runs the tests, signs the app with a Developer ID certificate, notarizes it, and
publishes a GitHub release with `LyricFloat-<name>.dmg` and `.zip`, the same two files as
`LyricFloat.dmg` and `LyricFloat.zip` (so `releases/latest/download/LyricFloat.dmg` always points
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
