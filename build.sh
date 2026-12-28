#!/bin/zsh
# Builds "YTD.app" and installs it into ~/Applications,
# or into another folder:  ./build.sh --dest <folder>   (used by the Homebrew formula)
# --standalone: the version for people without Homebrew — yt-dlp, ffmpeg, ffprobe and deno inside the app
#   (from vendor/, see vendor.sh) and Sparkle for updates. Test builds may set YTD_BUNDLE_ID (keeps Sparkle's
#   and the app's settings apart from the owner's) and SPARKLE_PUBKEY (a test signing key).
set -euo pipefail
cd "$(dirname "$0")"

DEST="$HOME/Applications"
STANDALONE=0
while (( $# )); do
    case "$1" in
        --dest) DEST="${2:?folder missing}"; shift 2 ;;
        --standalone) STANDALONE=1; shift ;;
        *) echo "unknown option: $1"; exit 1 ;;
    esac
done
# The version being worked on: the newest entry of "What's new". In a release it is the same as VERSION (release.sh checks).
NEXT="$(sed -n '/"version"/{s/.*"version": *"\([0-9.]*\)".*/\1/p;q;}' whatsnew.json)"
VERSION="${YTD_VERSION:-${NEXT:-$(cat VERSION)}}"     # YTD_VERSION: tests only (an "older" or "newer" build)
APP="$DEST/YTD.app"
BUNDLE_ID="${YTD_BUNDLE_ID:-local.ytdownloader}"
FEED="https://github.com/eliyahillel/YTD/releases/latest/download/appcast.xml"
B=build
rm -rf "$B"; mkdir -p "$B/AppIcon.iconset"

EXTRA=()
if (( STANDALONE )); then
    [[ -d vendor/Sparkle/Sparkle.framework && -x vendor/bin/ffmpeg && -x vendor/yt-dlp/yt-dlp_macos ]] || ./vendor.sh
    PUBKEY="${SPARKLE_PUBKEY:-$(cat SPARKLE_PUBLIC_KEY 2>/dev/null || true)}"
    [[ -n "$PUBKEY" ]] || { echo "✗ no Sparkle public key (SPARKLE_PUBLIC_KEY file or SPARKLE_PUBKEY)"; exit 1; }
    EXTRA=(-D STANDALONE -F vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi

echo "→ Compiling app$( (( STANDALONE )) && echo ' (standalone)')"
swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 \
    "${EXTRA[@]}" Sources/YTD/*.swift -o "$B/YTD"

echo "→ Drawing icon"
swiftc -swift-version 5 -O Sources/makeicon.swift -o "$B/makeicon"
"$B/makeicon" "$B/icon1024.png"
for s in 16 32 128 256 512; do
    sips -z $s $s "$B/icon1024.png" --out "$B/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$B/icon1024.png" --out "$B/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$B/AppIcon.iconset" -o "$B/AppIcon.icns"

echo "→ Installing to $APP"
rm -rf "${APP:?}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$B/YTD" "$APP/Contents/MacOS/"
cp "$B/AppIcon.icns" "$APP/Contents/Resources/"
cp whatsnew.json "$APP/Contents/Resources/"     # "What's new" for people who update (see release.sh)
cp -R DaVinciPlugin "$APP/Contents/Resources/DaVinciPlugin"     # the DaVinci Resolve panel (installed from Settings)
sed -i '' "s|<Version>.*</Version>|<Version>$VERSION</Version>|" "$APP/Contents/Resources/DaVinciPlugin/manifest.xml"
SPARKLE_KEYS=""
if (( STANDALONE )); then
    mkdir -p "$APP/Contents/Frameworks"
    ditto vendor/Sparkle/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"   # ditto keeps its symlinks
    ditto vendor/bin "$APP/Contents/Resources/bin"
    ditto vendor/yt-dlp "$APP/Contents/Resources/yt-dlp"
    cp LICENSES-standalone.txt GPL-3.0.txt "$APP/Contents/Resources/"
    SPARKLE_KEYS="<key>SUFeedURL</key><string>$FEED</string>
    <key>SUPublicEDKey</key><string>$PUBKEY</string>
    <key>SUEnableAutomaticChecks</key><false/>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>YTD</string>
    <key>CFBundleDisplayName</key><string>YTD</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>YTD</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleDevelopmentRegion</key><string>he</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    $SPARKLE_KEYS
</dict>
</plist>
PLIST
# tests only: a test environment that survives Sparkle reopening the app (see YTDApp.init)
[[ -n "${YTD_TEST_ENV:-}" ]] && printf "%s\n" "$YTD_TEST_ENV" | tr ' ' '\n' > "$APP/Contents/Resources/ytd-test-env"
codesign --force -s - "$APP"
touch "$APP"
echo "✓ Done: $APP"
