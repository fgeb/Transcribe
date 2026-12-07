#!/bin/zsh
# Builds a universal Release app and packages it as build/Transcribe.dmg:
# a window with the app, an arrow and a link to Applications for drag-and-drop installation.
set -euo pipefail

cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

VOLUME="Transcribe"
APP=build/Build/Products/Release/Transcribe.app
WORK=build/dmg
DMG=build/Transcribe.dmg

echo "› Building universal Release app"
xcodebuild -project Transcribe.xcodeproj -scheme Transcribe -configuration Release \
    -derivedDataPath build ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO -quiet

echo "› Preparing disk image contents"
rm -rf "$WORK" "$DMG"
mkdir -p "$WORK/content/.background"
ditto "$APP" "$WORK/content/Transcribe.app"
ln -s /Applications "$WORK/content/Applications"
swift scripts/dmg-background.swift "$WORK/bg.png" 1
swift scripts/dmg-background.swift "$WORK/bg@2x.png" 2
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/content/.background/background.tiff" 2>/dev/null

echo "› Creating disk image"
# Detach a volume with the same name left over from an earlier run.
if [[ -d "/Volumes/$VOLUME" ]]; then hdiutil detach "/Volumes/$VOLUME" -force -quiet || true; fi
hdiutil create -srcfolder "$WORK/content" -volname "$VOLUME" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg" -quiet
DEVICE=$(hdiutil attach "$WORK/rw.dmg" -readwrite -noverify -noautoopen | awk '/Apple_HFS/ {print $1}')

echo "› Arranging the window"
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLUME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 800, 520}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "Transcribe.app" of container window to {150, 190}
        set position of item "Applications" of container window to {450, 190}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT

sync
hdiutil detach "$DEVICE" -quiet
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" -quiet
rm -rf "$WORK"
echo "✓ $DMG"
