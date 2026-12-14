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

- Pick resolution and codec (H.264, VP9, AV1) from what the video actually offers
- MP3 / M4A audio, subtitles, thumbnail, description, embedded metadata and cover
- Clips by time range or chapter, whole playlists into a numbered folder
- Live stream recording, download history, duplicate detection
- Automatic recovery from network drops, YouTube blocks, broken files and stalls
- Advanced: any yt-dlp parameter (or paste a whole command), a visual format picker, and ffmpeg processing after the download (ProRes, HEVC, loudness, GIF, or your own command), with recent and pinned commands
- Updates itself through Homebrew from inside the app

## Build from source

```bash
./build.sh            # installs into ~/Applications
```

Needs the Xcode Command Line Tools, plus `brew install yt-dlp ffmpeg deno`.
