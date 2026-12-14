#!/bin/zsh
# Fetches the tools the standalone YTD carries inside the app (./build.sh --standalone), into vendor/.
# Pinned versions, each checked against the checksum its publisher lists. Bump a version: change the URL
# and the sha256 together (the publisher's checksum, never one computed from the download itself).
set -euo pipefail
cd "$(dirname "$0")"
V=vendor
mkdir -p "$V/dl"

get() {   # url sha256 file
    local f="$V/dl/$3"
    if [[ ! -f "$f" ]] || [[ "$(shasum -a 256 "$f" | cut -d' ' -f1)" != "$2" ]]; then
        echo "→ $3"
        curl -fL --progress-bar "$1" -o "$f.part"
        [[ "$(shasum -a 256 "$f.part" | cut -d' ' -f1)" == "$2" ]] || { echo "✗ checksum mismatch: $3"; rm -f "$f.part"; exit 1; }
        mv "$f.part" "$f"
    fi
}

get https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz \
    34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e Sparkle-2.11.0.tar.xz
get https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos.zip \
    29148ce37b511c90c7df1972b0c42746b20eef22dfc307224a1364ca3b5e1991 yt-dlp_macos.zip
get https://github.com/denoland/deno/releases/download/v2.9.9/deno-aarch64-apple-darwin.zip \
    09a92f9c78ae8f6215631156dd5585f038aa81f9e20d185d6f8a7dcfe925e17f deno.zip
get https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/ffmpeg.zip \
    1f66e9a690a7f1c9e60b012379f8869c11818d1797f45b21dbb2f2564ba61ae1 ffmpeg.zip
get https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/ffprobe.zip \
    6ef2df5f575042923a28537ab37adf936f28bf3e7b85de23a1447ed447ec1dbd ffprobe.zip

# unpack into the layout build.sh copies: vendor/Sparkle (framework + tools), vendor/bin (ffmpeg, ffprobe, deno),
# vendor/yt-dlp (the official folder build: starts fast, unlike the single-file one)
rm -rf "$V/Sparkle" "$V/bin" "$V/yt-dlp"
mkdir -p "$V/Sparkle" "$V/bin" "$V/yt-dlp"
tar -xJf "$V/dl/Sparkle-2.11.0.tar.xz" -C "$V/Sparkle"
ditto -x -k "$V/dl/yt-dlp_macos.zip" "$V/yt-dlp"
for z in deno ffmpeg ffprobe; do ditto -x -k "$V/dl/$z.zip" "$V/bin"; done
chmod +x "$V/bin/"* "$V/yt-dlp/yt-dlp_macos"
xattr -cr "$V" 2>/dev/null || true
echo "✓ vendor ready: $(du -sh "$V/bin" "$V/yt-dlp" "$V/Sparkle" | awk '{print $2" "$1}' | tr '\n' ' ')"
