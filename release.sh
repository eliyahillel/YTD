#!/bin/zsh
# Publishes a new version to GitHub and Homebrew:  ./release.sh 1.0.1
# Users then get it with `brew upgrade`.
set -euo pipefail
cd "$(dirname "$0")"
V="${1:?usage: ./release.sh <version>, e.g. 1.0.1}"
TAP="../homebrew-tap"
FORMULA="$TAP/Formula/yt-downloader.rb"

echo "$V" > VERSION
./build.sh                                   # make sure it still compiles (and update your own copy)
git add -A
git commit -m "YT Downloader $V"
git tag "v$V"
git push origin main "v$V"

URL="https://github.com/eliyahillel/YTD/archive/refs/tags/v$V.tar.gz"
SHA=$(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$URL\"|" -e "s|^  sha256 \".*\"|  sha256 \"$SHA\"|" "$FORMULA"
git -C "$TAP" commit -am "yt-downloader $V"
git -C "$TAP" push origin main
echo "✓ Released $V"
