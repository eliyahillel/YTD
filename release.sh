#!/bin/zsh
# Publishes a new version to GitHub and Homebrew:  ./release.sh 1.2.2
# - runs automated tests first (./test.sh)
# - builds BOTH the regular cask app and the standalone DMG/zip + Sparkle signature BEFORE pushing any commit/tag
# - creates the GitHub release as a draft with all assets, publishes it, then updates & pushes the Homebrew tap
# Needs `gh` signed in once:  gh auth login
set -euo pipefail
cd "$(dirname "$0")"
V="${1:?usage: ./release.sh <version>, e.g. 1.2.2}"
TAP="homebrew-tap"          # the tap repo lives inside this workspace (git-ignored)
FORMULA="$TAP/Formula/ytd.rb"
CASK="$TAP/Casks/ytd.rb"
gh auth status >/dev/null 2>&1 || { echo "gh is not signed in: run  gh auth login"; exit 1; }
# the standalone app's updates are signed with the EdDSA key in the login keychain (Sparkle's generate_keys);
# its public half is in SPARKLE_PUBLIC_KEY and goes into the app
[[ -s SPARKLE_PUBLIC_KEY ]] || { echo "no SPARKLE_PUBLIC_KEY: run  vendor/Sparkle/bin/generate_keys"; exit 1; }
[[ -x vendor/Sparkle/bin/sign_update ]] || ./vendor.sh
# the Windows app: shared files in step, both apps' tests, and nothing owed (SYNC.md) before a version with new features
./sync.mjs --release "$V" mac
# what's new for people who update (shown in the app before and after updating, in Sparkle's window and here)
./whatsnew.py check "$V"
[[ "$(sed -n '/"version"/{s/.*"version": *"\([0-9.]*\)".*/\1/p;q;}' whatsnew.json)" == "$V" ]] || { echo "✗ the newest entry in whatsnew.json isn't $V (a build from source takes its number from there)"; exit 1; }
# run automated Swift + DaVinciPlugin unit tests before building or pushing anything
./test.sh

# Refuse to silently sweep stray untracked files into a public release
UNTRACKED=$(git ls-files --others --exclude-standard)
if [[ -n "$UNTRACKED" ]]; then
    echo "✗ Untracked files in workspace (add them deliberately or remove them before releasing):"
    echo "$UNTRACKED"
    exit 1
fi

DIST="$(mktemp -d)"
SA="$(mktemp -d)"
DMGSRC="$(mktemp -d)"
# until the version is committed, anything that fails leaves VERSION as it was
COMMITTED=0
OLD_VERSION="$(cat VERSION)"
trap '(( COMMITTED )) || echo "$OLD_VERSION" > VERSION; rm -rf "$DIST" "$SA" "$DMGSRC"' EXIT

# 1. Build and package EVERYTHING locally before touching git or GitHub
echo "$V" > VERSION
export YTD_VERSION="$V"

echo "→ Building owner copy, cask zip, standalone zip, DMG, and Sparkle signature"
# plain commands, so `set -e` stops at the first build that fails (inside an `if` it wouldn't)
./build.sh
./build.sh --dest "$DIST"
./build.sh --standalone --dest "$SA"

ZIP="$DIST/YTD-$V.zip"
ditto -c -k --keepParent "$DIST/YTD.app" "$ZIP"

SZIP="$DIST/YTD-$V-standalone.zip"
ditto -c -k --keepParent "$SA/YTD.app" "$SZIP"

ditto "$SA/YTD.app" "$DMGSRC/YTD.app"
ln -s /Applications "$DMGSRC/Applications"
hdiutil create -volname YTD -srcfolder "$DMGSRC" -ov -format UDZO "$DIST/YTD.dmg" >/dev/null

SIG=$(vendor/Sparkle/bin/sign_update "$SZIP")          # → sparkle:edSignature="…" length="…"
cat > "$DIST/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>YTD</title>
    <item>
      <title>YTD $V</title>
      <sparkle:version>$V</sparkle:version>
      <sparkle:shortVersionString>$V</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description xml:lang="he"><![CDATA[$(./whatsnew.py html "$V" he)]]></description>
      <description xml:lang="en"><![CDATA[$(./whatsnew.py html "$V" en)]]></description>
      <description><![CDATA[$(./whatsnew.py html "$V" en)]]></description>
      <pubDate>$(LC_ALL=C date -R)</pubDate>
      <enclosure url="https://github.com/eliyahillel/YTD/releases/download/v$V/YTD-$V-standalone.zip" $SIG type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
cp whatsnew.json "$DIST/whatsnew.json"       # …/latest/download/whatsnew.json: older apps preview the update

# 2. All local builds & signatures succeeded — now commit, tag, and push
git add -u
git commit -m "YTD $V"
COMMITTED=1
git tag "v$V"
git push origin main "v$V"

# 3. Create GitHub release as draft with ALL assets, then publish it BEFORE updating Homebrew tap
gh release create "v$V" \
    "$ZIP" "$SZIP" "$DIST/YTD.dmg" "$DIST/appcast.xml" "$DIST/whatsnew.json" \
    --draft --repo eliyahillel/YTD --title "YTD $V" --notes "$(./whatsnew.py markdown "$V")

## Install

Without Homebrew: download **YTD.dmg** below, drag YTD to Applications, then the first time: System Settings → Privacy & Security → Open Anyway. It updates itself.

With Homebrew: \`brew install --cask eliyahillel/tap/ytd\`"

gh release edit "v$V" --draft=false --latest --repo eliyahillel/YTD

# 4. Update & push Homebrew tap only after the release assets are publicly reachable
ZSHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -i '' -e "s|^  version \".*\"|  version \"$V\"|" -e "s|^  sha256 \".*\"|  sha256 \"$ZSHA\"|" "$CASK"

URL="https://github.com/eliyahillel/YTD/archive/refs/tags/v$V.tar.gz"
SHA=$(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$URL\"|" -e "s|^  sha256 \".*\"|  sha256 \"$SHA\"|" "$FORMULA"
git -C "$TAP" add -u
git -C "$TAP" commit -m "ytd $V"
git -C "$TAP" push origin main
echo "✓ Released $V"
