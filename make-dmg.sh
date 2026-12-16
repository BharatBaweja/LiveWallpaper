#!/bin/zsh
# Packages build/Live Wallpaper.app into LiveWallpaper.dmg (drag-to-Applications installer).
# Run ./build.sh first. Needs only the tools that ship with macOS.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Live Wallpaper.app"
[[ -d "$APP" ]] || { echo "Run ./build.sh first"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f LiveWallpaper.dmg
hdiutil create -quiet -volname "Live Wallpaper $VERSION" -srcfolder "$STAGE" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 LiveWallpaper.dmg
echo "Created LiveWallpaper.dmg ($VERSION)"
