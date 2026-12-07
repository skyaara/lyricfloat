# Contributing

Thanks for wanting to help. LyricFloat is a small app, so the process is light.

## Reporting a bug

Open an issue and include:

- your macOS version and LyricFloat version (the first line of the right-click menu),
- the song, if the problem is with one track's lyrics or timing,
- what you expected and what happened. A screenshot or short recording helps a lot.

Wrong or missing lyrics for a song usually come from [LRCLIB](https://lrclib.net), which anyone can
correct. Check the song there first.

## Changing the code

1. Fork, and make a branch from `main`.
2. Build and test:

   ```bash
   swift test
   SIGN_ID=- FAST=1 ./build.sh && open build/LyricFloat.app
   ```

3. Open a pull request that says what changed and how you checked it. CI runs the tests and
   builds the app on every pull request.

A few things that keep reviews quick:

- Keep the app dependency-free. It is one SwiftPM target with no packages.
- Logic that can be tested without Spotify, the network or a window belongs in a test under
  `Tests/LyricFloatTests`.
- LyricFloat talks to Spotify through Apple Events only, and to the network through LRCLIB only.
  A change that adds another service, an account or any tracking needs an issue first.
- Comments explain why, not what.
