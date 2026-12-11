#!/bin/bash
# Build a distributable Lavaduct.dmg: the app and an /Applications link on
# dmg-bg.png, the "Inside the opening" poster as a 620x420 window (exported at 2x
# from the poster's Figma file; ivory plates under the icons keep Finder's black
# labels readable). Native hdiutil and AppleScript, no third-party tooling.
# Pass the .app to package.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"   # the macos folder (this script lives in dmg/)
cd "$ROOT"
APP="${1:-$ROOT/build/Build/Products/Release/Lavaduct.app}"
[ -d "$APP" ] || { echo "FAILED: app not found at $APP (run ./build.sh first)"; exit 1; }

VOL="Install Lavaduct"
OUT="$ROOT/Lavaduct.dmg"
BG="$ROOT/dmg/dmg-bg.png"
STAGE="$(mktemp -d)"
RW="$(mktemp -u).dmg"
trap 'hdiutil detach "/Volumes/$VOL" >/dev/null 2>&1 || true; rm -rf "$STAGE" "$RW"' EXIT

echo "==> Staging"
ditto "$APP" "$STAGE/Lavaduct.app"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp "$BG" "$STAGE/.background/bg.png"

echo "==> Creating writable image"
hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ \
  -format UDRW -ov "$RW" >/dev/null
hdiutil attach "$RW" -mountpoint "/Volumes/$VOL" -nobrowse >/dev/null
# Name plates are sized for "Lavaduct", so hide the extension, and hide the
# background folder from Finder.
xcrun SetFile -a E "/Volumes/$VOL/Lavaduct.app"
chflags hidden "/Volumes/$VOL/.background"

echo "==> Laying out window"
osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set pathbar visible of container window to false
    -- Finder keeps a strip above the icons even with the toolbar hidden
    -- (68 points on macOS 27), so the window is that much taller than the art.
    set the bounds of container window to {200, 120, 820, 608}
    set theViewOptions to the icon view options of container window
    set arrangement of theViewOptions to not arranged
    set icon size of theViewOptions to 96
    set background picture of theViewOptions to file ".background:bg.png"
    -- Out of sight for anyone whose Finder shows hidden files.
    set position of item ".background" of container window to {900, 160}
    -- 4 points above the arrow's line so Finder's labels land centred on the
    -- plates drawn in the background.
    set position of item "Lavaduct.app" of container window to {150, 236}
    set position of item "Applications" of container window to {470, 236}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF

# The disk's icon is Lavaduct's. Only now: Finder's `update` above deletes a
# volume icon, but without one Finder doesn't keep the path bar hidden.
cp "$APP/Contents/Resources/AppIcon.icns" "/Volumes/$VOL/.VolumeIcon.icns"
chflags hidden "/Volumes/$VOL/.VolumeIcon.icns"
xcrun SetFile -a C "/Volumes/$VOL"
osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set position of item ".VolumeIcon.icns" of container window to {900, 300}
    delay 1
    close
  end tell
end tell
EOF

echo "==> Compressing"
sync
# Finder can briefly hold the volume after layout — retry, then force
for i in 1 2 3 4 5; do
  hdiutil detach "/Volumes/$VOL" >/dev/null 2>&1 && break
  [ "$i" = 5 ] && hdiutil detach "/Volumes/$VOL" -force >/dev/null
  sleep 1
done
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT" >/dev/null

echo "==> Done: $OUT"
