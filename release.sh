#!/bin/zsh
# Publishes a new version to GitHub and Homebrew:  ./release.sh 1.0.1
# - a GitHub release with the ready-made app (YTD-<v>.zip), used by the cask
# - the cask (Casks/ytd.rb) and the older build-from-source formula (Formula/ytd.rb) in the tap
# Needs `gh` signed in once:  gh auth login
set -euo pipefail
cd "$(dirname "$0")"
V="${1:?usage: ./release.sh <version>, e.g. 1.0.1}"
TAP="homebrew-tap"          # the tap repo lives inside this workspace (git-ignored)
FORMULA="$TAP/Formula/ytd.rb"
CASK="$TAP/Casks/ytd.rb"
gh auth status >/dev/null 2>&1 || { echo "gh is not signed in: run  gh auth login"; exit 1; }

echo "$V" > VERSION
./build.sh                                   # make sure it still compiles (and update your own copy)
git add -A
git commit -m "YTD $V"
git tag "v$V"
git push origin main "v$V"

# the ready-made app for the cask
DIST="$(mktemp -d)"
./build.sh --dest "$DIST"
ZIP="$DIST/YTD-$V.zip"
ditto -c -k --keepParent "$DIST/YTD.app" "$ZIP"
gh release create "v$V" "$ZIP" --repo eliyahillel/YTD --title "YTD $V" --notes "brew install --cask eliyahillel/tap/ytd"
ZSHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -i '' -e "s|^  version \".*\"|  version \"$V\"|" -e "s|^  sha256 \".*\"|  sha256 \"$ZSHA\"|" "$CASK"

URL="https://github.com/eliyahillel/YTD/archive/refs/tags/v$V.tar.gz"
SHA=$(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$URL\"|" -e "s|^  sha256 \".*\"|  sha256 \"$SHA\"|" "$FORMULA"
git -C "$TAP" add -A
git -C "$TAP" commit -m "ytd $V"
git -C "$TAP" push origin main
echo "✓ Released $V"
