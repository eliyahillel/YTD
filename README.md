# YT Downloader

A native macOS app for downloading YouTube videos and audio, built on
[yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg. Hebrew and English interface.

אפליקציית מק להורדת סרטונים ואודיו מיוטיוב, בעברית ובאנגלית.

## Install

```bash
brew install eliyahillel/tap/yt-downloader
```

Then open it with `yt-downloader`, or add it to your Applications folder once:

```bash
ln -sf "$(brew --prefix)/opt/yt-downloader/YT Downloader.app" ~/Applications/
```

Update with `brew upgrade`. Requires macOS 14 or later on Apple silicon.

## Features

- Pick resolution and codec (H.264, VP9, AV1) from what the video actually offers
- MP3 / M4A audio, subtitles, thumbnail, description, embedded metadata and cover
- Clips by time range or chapter, whole playlists into a numbered folder
- Live stream recording, download history, duplicate detection
- Automatic recovery from network drops, YouTube blocks, broken files and stalls

## Build from source

```bash
./build.sh            # installs into ~/Applications
```

Needs the Xcode Command Line Tools, plus `brew install yt-dlp ffmpeg deno`.
