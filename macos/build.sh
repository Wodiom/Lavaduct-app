#!/bin/bash
# Build, sign and install a universal Lavaduct.app to /Applications for local testing.
# Signed with the Developer ID (no notarization), so TCC grants such as Full
# Disk Access carry over to release builds signed the same way.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DERIVED="${DERIVED_DATA:-$ROOT/build}"
REL="$DERIVED/Build/Products/Release"
WORK="/private/tmp/lavaduct-dev"
APP="$WORK/Lavaduct.app"
DEST="/Applications/Lavaduct.app"

IDENTITIES="$(security find-identity -v -p codesigning)"
SIGN_ID="$(echo "$IDENTITIES" | grep 'Developer ID Application' | head -1 | grep -oE '[A-F0-9]{40}' || true)"
[ -n "$SIGN_ID" ] || SIGN_ID="$(echo "$IDENTITIES" | grep 'Apple Development' | head -1 | grep -oE '[A-F0-9]{40}' || true)"
[ -n "$SIGN_ID" ] || { echo "FAILED: no signing identity found"; exit 1; }

(cd "$ROOT" && xcodegen generate --quiet)
echo "==> Building (unsigned, universal)"
rm -rf "$REL"
xcodebuild -project "$ROOT/Lavaduct.xcodeproj" -scheme Lavaduct \
  -configuration Release -derivedDataPath "$DERIVED" \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO >/dev/null

rm -rf "$WORK" && mkdir -p "$WORK"
ditto "$REL/Lavaduct.app" "$APP"
xattr -cr "$APP"
echo "==> Signing ($SIGN_ID)"
sign() { codesign --force --sign "$SIGN_ID" --timestamp=none --options runtime "$@"; }
while IFS= read -r -d '' file; do
  if file -b "$file" | grep -q 'Mach-O'; then
    if [ "$file" = "$APP/Contents/Resources/node/node" ]; then
      sign --entitlements "$ROOT/node.entitlements" "$file"
    else
      sign "$file"
    fi
  fi
done < <(find "$APP/Contents/Resources" -type f -print0)
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE" ]; then
  for item in "$SPARKLE/Versions/B/XPCServices/"*.xpc "$SPARKLE/Versions/B/Updater.app" "$SPARKLE/Versions/B/Autoupdate"; do
    [ -e "$item" ] || continue
    sign "$item"
  done
  sign "$SPARKLE"
fi
sign "$APP/Contents/Helpers/LavaductHelper"
sign --entitlements "$ROOT/Lavaduct.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Installing to $DEST"
osascript -e 'quit app "Lavaduct"' 2>/dev/null || true
rm -rf "$DEST"
ditto "$APP" "$DEST"
rm -rf "$REL/Lavaduct.app" "$WORK"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
echo "==> Done: $DEST ($(lipo -archs "$DEST/Contents/MacOS/Lavaduct"))"
