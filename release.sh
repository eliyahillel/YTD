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
# the standalone app's updates are signed with the EdDSA key in the login keychain (Sparkle's generate_keys);
# its public half is in SPARKLE_PUBLIC_KEY and goes into the app
[[ -s SPARKLE_PUBLIC_KEY ]] || { echo "no SPARKLE_PUBLIC_KEY: run  vendor/Sparkle/bin/generate_keys"; exit 1; }
[[ -x vendor/Sparkle/bin/sign_update ]] || ./vendor.sh
# what's new for people who update (shown in the app before and after updating, in Sparkle's window and here)
./whatsnew.py check "$V"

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
gh release create "v$V" "$ZIP" --repo eliyahillel/YTD --title "YTD $V" --notes "$(./whatsnew.py markdown "$V")

## Install

Without Homebrew: download **YTD.dmg** below, drag YTD to Applications, then the first time: System Settings → Privacy & Security → Open Anyway. It updates itself.

With Homebrew: \`brew install --cask eliyahillel/tap/ytd\`"

# the standalone app (no Homebrew needed): YTD.dmg for people (same name every release, so
# …/releases/latest/download/YTD.dmg always works), a zip + appcast.xml for Sparkle's updates
SA="$(mktemp -d)"
./build.sh --standalone --dest "$SA"
SZIP="$DIST/YTD-$V-standalone.zip"
ditto -c -k --keepParent "$SA/YTD.app" "$SZIP"
DMGSRC="$(mktemp -d)"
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
gh release upload "v$V" "$SZIP" "$DIST/YTD.dmg" "$DIST/appcast.xml" "$DIST/whatsnew.json" --repo eliyahillel/YTD
ZSHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -i '' -e "s|^  version \".*\"|  version \"$V\"|" -e "s|^  sha256 \".*\"|  sha256 \"$ZSHA\"|" "$CASK"

URL="https://github.com/eliyahillel/YTD/archive/refs/tags/v$V.tar.gz"
SHA=$(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$URL\"|" -e "s|^  sha256 \".*\"|  sha256 \"$SHA\"|" "$FORMULA"
git -C "$TAP" add -A
git -C "$TAP" commit -m "ytd $V"
git -C "$TAP" push origin main
echo "✓ Released $V"
