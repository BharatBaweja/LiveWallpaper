#!/bin/zsh
# Builds "Live Wallpaper.app" into ./build. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/LiveWallpaper"

APP="build/Live Wallpaper.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LiveWallpaper"

# App icon (drawn by Icon/make_icon.swift; regenerated if missing).
if [[ ! -f Icon/AppIcon.icns ]]; then
    swift Icon/make_icon.swift Icon/AppIcon.iconset
    iconutil -c icns Icon/AppIcon.iconset -o Icon/AppIcon.icns
fi
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Live Wallpaper</string>
    <key>CFBundleDisplayName</key><string>Live Wallpaper</string>
    <key>CFBundleIdentifier</key><string>local.livewallpaper.app</string>
    <key>CFBundleExecutable</key><string>LiveWallpaper</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.4.1</string>
    <key>CFBundleVersion</key><string>11</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>Live Wallpaper shows what's playing in Spotify or Music and lets you control playback from the Now Playing widget.</string>
</dict>
</plist>
PLIST

# Screensaver module, bundled inside the app; the app installs it into ~/Library/Screen Savers.
SAVER="$APP/Contents/Resources/Live Wallpaper.saver"
mkdir -p "$SAVER/Contents/MacOS" "$SAVER/Contents/Resources"
swiftc -O -module-name LiveWallpaperSaver -emit-library -Xlinker -bundle -target arm64-apple-macos13 \
    Saver/LiveWallpaperSaver.swift -framework ScreenSaver -framework AVFoundation \
    -o "$SAVER/Contents/MacOS/LiveWallpaperSaver"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILDNO=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist")
cat > "$SAVER/Contents/Info.plist" <<SAVERPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Live Wallpaper</string>
    <key>CFBundleDisplayName</key><string>Live Wallpaper</string>
    <key>CFBundleIdentifier</key><string>local.livewallpaper.saver</string>
    <key>CFBundleExecutable</key><string>LiveWallpaperSaver</string>
    <key>CFBundlePackageType</key><string>BNDL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILDNO</string>
    <key>NSPrincipalClass</key><string>LiveWallpaperSaverView</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict>
</plist>
SAVERPLIST
# Picker thumbnails: the app icon on black.
sips -z 100 100 docs/icon.png --out "$SAVER/Contents/Resources/icon-tmp.png" >/dev/null
sips -p 100 160 --padColor 000000 "$SAVER/Contents/Resources/icon-tmp.png" --out "$SAVER/Contents/Resources/thumbnail@2x.png" >/dev/null
sips -z 50 80 "$SAVER/Contents/Resources/thumbnail@2x.png" --out "$SAVER/Contents/Resources/thumbnail.png" >/dev/null
rm "$SAVER/Contents/Resources/icon-tmp.png"
codesign --force --sign - "$SAVER"

# Ad-hoc sign so macOS will run it locally and allow Launch at Login.
codesign --force --deep --sign - "$APP"
echo "Built: $PWD/$APP"
