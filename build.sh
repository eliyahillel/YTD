#!/bin/zsh
# Builds "YTD.app" and installs it into ~/Applications,
# or into another folder:  ./build.sh --dest <folder>   (used by the Homebrew formula)
set -euo pipefail
cd "$(dirname "$0")"

DEST="$HOME/Applications"
[[ "${1:-}" == "--dest" ]] && DEST="${2:?folder missing}"
VERSION="$(cat VERSION)"
APP="$DEST/YTD.app"
B=build
rm -rf "$B"; mkdir -p "$B/AppIcon.iconset"

echo "→ Compiling app"
swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 \
    Sources/main.swift -o "$B/YTD"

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
cp -R DaVinciPlugin "$APP/Contents/Resources/DaVinciPlugin"     # the DaVinci Resolve panel (installed from Settings)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>YTD</string>
    <key>CFBundleDisplayName</key><string>YTD</string>
    <key>CFBundleIdentifier</key><string>local.ytdownloader</string>
    <key>CFBundleExecutable</key><string>YTD</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleDevelopmentRegion</key><string>he</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force -s - "$APP"
touch "$APP"
echo "✓ Done: $APP"
