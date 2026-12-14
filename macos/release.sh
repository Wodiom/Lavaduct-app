#!/bin/bash
# Build a distributable Lavaduct.app and a notarized Lavaduct.dmg, plus the
# Sparkle update channel (a zip of the stapled app and a signed appcast.xml).
#
# Signs with the Developer ID Application identity, the hardened runtime and a
# secure timestamp, then notarizes and staples. Needs, once per Mac:
#   xcrun notarytool store-credentials viaduct-notary ...   (Apple ID, team, app password)
#   the Lavaduct Sparkle EdDSA private key in the login keychain (account "lavaduct")
#
# Usage: ./release.sh                 build, sign, DMG, notarize, staple, appcast
#        ./release.sh --no-notarize   stop after the signed DMG (never publish it)
#        ./release.sh --upload v1.2.3 attach DMG, zip and appcast to the draft the
#                                     Release workflow made for Windows and Linux,
#                                     then publish it
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO="Wodiom/Lavaduct-app"
REL="$ROOT/build/Build/Products/Release"
# Sign in /tmp: a synced folder can restamp com.apple.FinderInfo mid-sign,
# which codesign rejects ("detritus not allowed").
WORK="/private/tmp/lavaduct-release"
APP="$WORK/Lavaduct.app"
APP_ENT="$ROOT/Lavaduct.entitlements"
NODE_ENT="$ROOT/node.entitlements"
OUT="$ROOT/Lavaduct.dmg"
DIST="$ROOT/dist"
KEYCHAIN_PROFILE="viaduct-notary"
SPARKLE_ACCOUNT="lavaduct"

WANT="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' "$ROOT/project.yml" | head -1)"

upload() {
  local tag="$1"
  [ "$tag" = "v$WANT" ] || { echo "FAILED: $tag doesn't match project.yml's $WANT"; exit 1; }
  local zip="$DIST/Lavaduct-$WANT.zip"
  for file in "$OUT" "$zip" "$DIST/appcast.xml"; do
    [ -f "$file" ] || { echo "FAILED: $file is missing. Run ./release.sh first."; exit 1; }
  done
  local draft
  draft="$(gh release view "$tag" --repo "$REPO" --json isDraft --jq .isDraft)"
  [ "$draft" = "true" ] || { echo "FAILED: $tag is not a draft (already published, or the Release workflow hasn't made it)."; exit 1; }
  gh release upload "$tag" --repo "$REPO" --clobber "$OUT" "$zip" "$DIST/appcast.xml"
  gh release edit "$tag" --repo "$REPO" --draft=false --latest
  echo "==> Published $tag with macOS"
}

case "${1:-}" in
  --upload) upload "${2:?usage: ./release.sh --upload v<version>}"; exit 0 ;;
  --no-notarize) NOTARIZE=0 ;;
  "") NOTARIZE=1 ;;
  *) echo "usage: ./release.sh [--no-notarize | --upload v<version>]"; exit 2 ;;
esac

SIGN_ID="$(security find-identity -v -p codesigning | grep 'Developer ID Application' | head -1 | grep -oE '[A-F0-9]{40}')"
[ -n "$SIGN_ID" ] || { echo "FAILED: no Developer ID Application identity found"; exit 1; }
echo "==> Signing identity: $SIGN_ID"

# The pbxproj is generated: a bumped MARKETING_VERSION only reaches the build
# through xcodegen, and Sparkle compares CFBundleVersion.
command -v xcodegen >/dev/null || { echo "FAILED: xcodegen not installed (brew install xcodegen)"; exit 1; }
echo "==> Generating Xcode project"
(cd "$ROOT" && xcodegen generate --quiet)

echo "==> Building (unsigned, universal)"
rm -rf "$REL"
# generic/platform=macOS keeps both architectures; "My Mac" would drop Intel.
xcodebuild -project "$ROOT/Lavaduct.xcodeproj" -scheme Lavaduct \
  -configuration Release -derivedDataPath "$ROOT/build" \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO >/dev/null

BUILT="$REL/Lavaduct.app"
[ -f "$BUILT/Contents/Resources/firefox/persist.mjs" ] || {
  if [ "$NOTARIZE" = 1 ]; then
    echo "FAILED: no persist.mjs in the app. Check out lavaduct-persist next to the repo or set PERSIST_REPO."
    exit 1
  fi
  echo "WARNING: no persist.mjs in the app. This build can't keep Firefox add-ons."
}
[ -f "$BUILT/Contents/Resources/store-button/manifest.json" ] || { echo "FAILED: the Add to Firefox add-on is missing from the app"; exit 1; }
[ -x "$BUILT/Contents/Resources/node/node" ] || { echo "FAILED: the bundled node is missing from the app"; exit 1; }
SPARKLE_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$BUILT/Contents/Info.plist" 2>/dev/null || true)"
if [ -z "$SPARKLE_KEY" ] && [ "$NOTARIZE" = 1 ]; then
  echo "FAILED: SUPublicEDKey is empty in project.yml; the app couldn't verify its own updates."
  exit 1
fi

echo "==> Staging to $WORK"
rm -rf "$WORK" && mkdir -p "$WORK"
ditto "$BUILT" "$APP"
xattr -cr "$APP"

# Inside out: every Mach-O in Resources (node with the entitlements V8 needs),
# Sparkle's helpers and framework, the helper, then the app.
echo "==> Signing with Developer ID"
sign() { codesign --force --sign "$SIGN_ID" --timestamp --options runtime "$@"; }
while IFS= read -r -d '' file; do
  if file -b "$file" | grep -q 'Mach-O'; then
    if [ "$file" = "$APP/Contents/Resources/node/node" ]; then
      sign --entitlements "$NODE_ENT" "$file"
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
sign --entitlements "$APP_ENT" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

ARCHS="$(lipo -archs "$APP/Contents/MacOS/Lavaduct")"
NODE_ARCHS="$(lipo -archs "$APP/Contents/Resources/node/node")"
[ "$ARCHS" = "x86_64 arm64" ] && [ "$NODE_ARCHS" = "x86_64 arm64" ] || {
  echo "FAILED: not universal (app $ARCHS, node $NODE_ARCHS)"; exit 1; }
if [ -f "$APP/Contents/Resources/firefox/persist.mjs" ]; then
  echo "==> Signed node runs persist $("$APP/Contents/Resources/node/node" "$APP/Contents/Resources/firefox/persist.mjs" --version)"
fi

echo "==> Building DMG"
"$ROOT/dmg/make-dmg.sh" "$APP"
codesign --force --sign "$SIGN_ID" --timestamp "$OUT"
rm -rf "$BUILT"

if [ "$NOTARIZE" = 0 ]; then
  rm -rf "$WORK"
  echo "==> Done (not notarized): $OUT. Don't publish this build."
  exit 0
fi

echo "==> Notarizing"
RESULT="$(xcrun notarytool submit "$OUT" --keychain-profile "$KEYCHAIN_PROFILE" --wait)"
echo "$RESULT"
echo "$RESULT" | grep -q 'status: Accepted' || {
  ID="$(echo "$RESULT" | grep -oE 'id: [0-9a-f-]{36}' | head -1 | cut -d' ' -f2)"
  echo "FAILED: notarization. See: xcrun notarytool log ${ID:-<id>} --keychain-profile $KEYCHAIN_PROFILE"
  exit 1
}
xcrun stapler staple "$OUT"
# Sparkle installs the app from a zip with no DMG, so it carries its own ticket.
xcrun stapler staple "$APP"
xcrun stapler validate "$OUT"
spctl -a -vv "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$VERSION" = "$WANT" ] || { echo "FAILED: built $VERSION but project.yml says $WANT"; exit 1; }
ZIP="$DIST/Lavaduct-$VERSION.zip"
echo "==> Packaging update zip ($VERSION)"
rm -rf "$DIST" && mkdir -p "$DIST"
ditto -c -k --keepParent "$APP" "$ZIP"
rm -rf "$WORK"

GEN="$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
[ -x "$GEN" ] || xcodebuild -project "$ROOT/Lavaduct.xcodeproj" -scheme Lavaduct \
  -derivedDataPath "$ROOT/build" -resolvePackageDependencies >/dev/null
[ -x "$GEN" ] || { echo "FAILED: generate_appcast not found at $GEN"; exit 1; }
echo "==> Generating signed appcast"
"$GEN" --account "$SPARKLE_ACCOUNT" "$DIST" -o "$DIST/appcast.xml" \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/"

echo "==> Done: $OUT"
echo "Next: wait for the Release workflow's draft (gh run watch --repo $REPO), then"
echo "  ./release.sh --upload v$VERSION"
