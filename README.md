# YTD

A native macOS app for downloading YouTube videos and audio, built on
[yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg. Hebrew and English interface.

אפליקציית מק להורדת סרטונים ואודיו מיוטיוב, בעברית ובאנגלית.

## Install

**Without Homebrew** — download [YTD.dmg](https://github.com/eliyahillel/YTD/releases/latest/download/YTD.dmg),
drag YTD into Applications and open it. It carries yt-dlp, ffmpeg and deno inside and updates itself.
The app isn't notarized yet, so the first time macOS blocks it: System Settings → Privacy & Security →
**Open Anyway**. Licenses of the bundled programs: [LICENSES-standalone.txt](LICENSES-standalone.txt).

**With Homebrew:**

```bash
brew install --cask eliyahillel/tap/ytd
```

YTD lands in your Applications folder. It isn't signed by Apple, so the first time you open it
macOS blocks it: go to **System Settings → Privacy & Security**, scroll down and click
**Open Anyway** next to YTD.

Update from the button inside the app, or with `brew upgrade`. Requires macOS 14 or later on Apple silicon.

<details><summary>Build from source instead (no Settings approval needed)</summary>

```bash
brew install --formula eliyahillel/tap/ytd
ln -sf "$(brew --prefix)/opt/ytd/YTD.app" ~/Applications/
```
</details>

## Features

- Pick resolution and codec (H.264, VP9, AV1) from what the video actually offers, marking the site's original codec
- MP3 / M4A audio, subtitles, thumbnail, description, embedded metadata and cover
- Clips by time range (`145` → `01:45`) or chapter, whole playlists into a numbered folder
- Live stream recording, download history, duplicate detection
- Automatic recovery from network drops, YouTube blocks, broken files and stalls (plus direct GitHub yt-dlp fallback when Homebrew lags)
- **YTDavinci** panel for DaVinci Resolve Studio: download straight into your project, automatic scene-cut detection, subtitle tracks under the clip, frame-rate smoothing, smart folder suggestions, and recent downloads
- Advanced: any yt-dlp parameter (or paste a whole command), a visual format picker, and ffmpeg processing after the download (ProRes, HEVC, loudness, GIF, or your own command), with recent and pinned commands
- In-app self-updates (Sparkle for standalone, Homebrew for cask/formula) with before- and after-update "What's new" notes

## Build from source

```bash
./build.sh            # installs into ~/Applications
```

Needs the Xcode Command Line Tools, plus `brew install yt-dlp ffmpeg deno`.
