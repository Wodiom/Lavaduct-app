#!/bin/bash
# Copy the Add to Firefox add-on from the repo root's store-button/ into
# Resources/store-button, with the app's version stamped into its manifest.
#
# Persist only reloads an add-on whose version changed, so this stamp is what gets
# a new page script to people who already have the button. The checked-in
# manifest keeps 0.0.0. Firefox add-on versions are dot-separated numbers, so a
# prerelease or build suffix goes, as store_button.rs's addon_version does.
#
# Run by the Xcode "Build Store Button" phase.
set -euo pipefail

ROOT="${SRCROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
SRC="$ROOT/../store-button"
OUT="$ROOT/Resources/store-button"

# By hand, outside Xcode, take the version from project.yml.
APP_VERSION="${MARKETING_VERSION:-$(/usr/bin/sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/p' "$ROOT/project.yml")}"
[ -n "$APP_VERSION" ] || { echo "error: build-store-button: no MARKETING_VERSION"; exit 1; }
VERSION="${APP_VERSION%%[-+]*}"

[ -f "$SRC/manifest.json" ] || { echo "error: build-store-button: no add-on at $SRC"; exit 1; }
rm -rf "$OUT"
mkdir -p "$OUT"
cp -R "$SRC/." "$OUT/"

manifest="$OUT/manifest.json"
/usr/bin/sed -i '' -E "s/(\"version\"[[:space:]]*:[[:space:]]*\")[^\"]*\"/\1$VERSION\"/" "$manifest"
grep -q "\"version\": \"$VERSION\"" "$manifest" \
  || { echo "error: build-store-button: manifest version not stamped in $manifest"; exit 1; }
echo "build-store-button: $VERSION → $OUT"
