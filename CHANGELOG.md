# Changelog

What changed in each release of LyricFloat. Downloads are on the [releases page](https://github.com/skyaara/lyricfloat/releases).

## 1.0.7 — 21 December 2026

### A fuller welcome
- **Find it in the menu bar:** a new page shows where LyricFloat lives, at the top right of the screen rather than in the Dock, with its menu open.
- **Hide it, or make it small:** a new page shows the × button and ⌥⌘L for tucking the lyrics away and bringing them back, and that a corner drags it down to a one-line strip.
- **Skip Setup** on every page closes the welcome and shows the lyrics straight away. Welcome Guide… in the menu-bar menu still opens it again.
- The first page no longer says how long setup takes.

## 1.0.6 — 21 December 2026

- **The welcome shows on first launch again.** Since 1.0.4, placing the lyrics window as the app started made a brand-new user look like an earlier one, so the welcome was skipped and the lyrics came up instead. The welcome now opens for anyone launching LyricFloat for the first time.

## 1.0.5 — 21 December 2026

### Move through the song
- **A timeline along the bottom of the window** shows on hover. Click or drag it to go anywhere in the song; the time under the pointer shows while you drag.
- **Click a line in the card** to jump to just before it's sung.
- Spotify and the lyrics move together, and the lyrics don't jump back while Spotify catches up.

### A clearer menu
- **What you reach for while listening stays at the top:** Show Lyrics and Click-Through.
- **Everything you set once now sits in three menus.** Appearance holds the style, text size, karaoke sweep and beat bars. Window holds the position, size and resize options. Lyrics Timing shows any nudge in its title, so a song that's off is easy to spot.

### A new look
- **A new icon:** a speech bubble with a music note, in the Dock, Finder and the menu bar.
- **The disk image shows what to do:** it opens on a window with LyricFloat, an arrow and your Applications folder.

## 1.0.4 — 9 December 2026

### A welcome on first launch
- **Four short steps** get LyricFloat working the first time it opens: a welcome, connecting to Spotify, beat bars on or off, and a few tips with an Open at Login switch. The lyrics window comes up when it's done.
- **Connecting to Spotify shows where things stand.** It checks every second and offers the one thing to do next: get Spotify if it isn't installed, open it if it's closed, ask macOS for access, or open System Settings if access was turned down.
- **Open it again any time** with Welcome Guide… in the menu-bar menu. Anyone updating from an earlier version doesn't see it on their own.

## 1.0.3 — 8 December 2026

### Beat bars
- **Kicks land on the beat.** Kick drums are now picked out from the raw low end, as a jump in its level, instead of from the bars' smoothed levels. The old way missed most kicks once a song's bass filled its range: on a 128 BPM song it caught about 0.7 a second, and now it catches about 2. A kick shows within about 20 ms of being heard.
- **Each kick is easier to see.** The bars jump taller and brighter on every kick, and the pulse lasts long enough to catch on a 60 Hz display.
- **Bars in every break.** The bars fill the intro before the first line and every instrumental break, right up to the moment the next line comes in. Until sound arrives they rest in a slow, low wave.

### Breaks
- **No more dots between lines.** The three dots no longer flash as a break ends, and a blank line in the lyrics shorter than 3 seconds keeps the line before it on screen. With the beat bars turned off, long breaks still show the dots.

### Line changes
- **A real scroll in the bar.** The next line, shown small under the sung one, grows up into its place while the sung line rises away. A line on two or three rows no longer makes the text jump when it changes, and the old and new lines no longer show through each other.
- **Smooth scrolling in the card.** Lines leave over the top and come in from below, and the line just sung fades to grey as it moves up. The old sung line no longer lingers behind the list for a moment.

### Text size
- **Small, Medium and Large, all sized to the window.** Scale with Window is gone.
  - **Medium** is the size Scale with Window gave: as large as the window holds, with the next line under the sung one. It's the default, and Scale with Window becomes Medium.
  - **Small** is four-fifths of Medium.
  - **Large** drops the next line so the sung line can grow into its space.
- **Fixed sizes are gone.** Small, Medium and Large used to be fixed sizes, so text stayed small in a big window.

## 1.0.2 — 7 December 2026

- **Text grows to fill the window.** A long lyric line wraps onto up to three rows instead of shrinking to fit one, so taller and larger windows get much larger text. Each row lights up in turn as it's sung.
- **Every line fits.** The size is chosen so that every line of the song fits the window, on one row or wrapped between words, and the text only grows as the window grows.
- **Wide windows stay a bar.** A window that is tall but still much wider than it is tall keeps the big bar instead of switching to the scrolling list.
- **Better use of narrow windows.** The cover takes at most a third of the width, and a bar narrower than 340 pt drops it, so lyrics wrap instead of sliding.

## 1.0.1 — 7 December 2026

The first release. Synced lyrics for whatever Spotify is playing, in a small window that floats over everything.

- Word-by-word karaoke sweep, or line by line when a song has no word timing.
- Stays on top of full-screen apps, games and video.
- A one-line strip, a bar or a card of lyrics, in the album's colours or frosted glass.
- Beat bars during instrumental parts.
- Play, pause and skip from the window; ⌥⌘L hides and shows it.
- Signed and notarized, for Apple silicon and Intel, on macOS 15 or later.
