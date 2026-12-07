# Security

## Supported versions

Only the [latest release](https://github.com/skyaara/lyricfloat/releases/latest) gets fixes.

## Reporting a problem

Please don't open a public issue for a security problem. Report it privately with
[Report a vulnerability](https://github.com/skyaara/lyricfloat/security/advisories/new) (the
repository's Security tab). Say what the problem is, how to reproduce it and which version you
used.

You should get a reply within a week. Once a fix is released, the report is published with credit
to you, unless you would rather not be named.

## What is in scope

LyricFloat controls Spotify through Apple Events, fetches lyrics from lrclib.net and the cover
image from the address Spotify gives, and can tap Spotify's audio for the beat bars. Anything
that lets a lyrics file, a cover image or a network response make the app do more than that, or
that leaks what you listen to beyond those two requests, is worth reporting.
