#!/bin/bash
# Download the official Node.js runtime the app bundles, with its npm, into
# Resources/node, checked against the release's SHASUMS256.txt. The app runs the
# lavaduct engine and persist on this Node and installs the engine with this npm,
# so users need nothing installed.
#
# Layout (the Tauri app's scripts/fetch-node.mjs lays out the same):
#   Resources/node/node                    universal (arm64 + x86_64) binary
#   Resources/node/npm/                    the npm package; npm/bin/npm-cli.js runs it
#   Resources/node/LICENSE
#   Resources/node/TARGET                  "<version> darwin-universal", what's in place
#
# nodejs.org has no universal build, so the arm64 and x64 downloads are joined
# with lipo. Always both slices, whatever this build's ARCHS says: a universal
# .app has to carry a node that runs on either chip. lipo copies each slice
# verbatim, so both keep the signature they shipped with.
#
# Run by the Xcode "Fetch Node" build phase. Idempotent: a matching download
# already in place is kept. Resources/node is produced at build, not committed.
set -euo pipefail

# Persist and lavaduct need >=22.13. Same pin as the Tauri app's fetch-node.mjs.
VERSION="${LAVADUCT_APP_NODE_VERSION:-v22.23.4}"
TARGET="darwin-universal"

RESOURCES="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$RESOURCES/node"
MARKER="$DEST/TARGET"
WANTED="$VERSION $TARGET"

if [ -f "$MARKER" ] && [ "$(tr -d '\n' < "$MARKER")" = "$WANTED" ] && [ -x "$DEST/node" ] \
   && [ -f "$DEST/npm/bin/npm-cli.js" ]; then
  echo "fetch-node: $WANTED already present, skipping."
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

BASE="https://nodejs.org/dist/$VERSION"
# nodejs.org sits behind a CDN that drops a connection now and then.
download() {
  echo "fetch-node: downloading $1"
  curl -fsSL --retry 4 --retry-delay 2 --retry-all-errors --max-time 600 "$1" -o "$2"
}

download "$BASE/SHASUMS256.txt" "$work/SHASUMS256.txt"
for ARCH in arm64 x64; do
  NAME="node-$VERSION-darwin-$ARCH.tar.gz"
  download "$BASE/$NAME" "$work/$NAME"
  EXPECTED="$(awk -v f="$NAME" '$2 == f { print $1 }' "$work/SHASUMS256.txt")"
  [ -n "$EXPECTED" ] || { echo "error: fetch-node: $NAME isn't listed in SHASUMS256.txt"; exit 1; }
  ACTUAL="$(shasum -a 256 "$work/$NAME" | awk '{ print $1 }')"
  if [ "$ACTUAL" != "$EXPECTED" ]; then
    echo "error: fetch-node: $NAME has SHA-256 $ACTUAL, but SHASUMS256.txt says $EXPECTED. Refusing to use it."
    exit 1
  fi
  tar -xzf "$work/$NAME" -C "$work"
done

ARM="$work/node-$VERSION-darwin-arm64"
X64="$work/node-$VERSION-darwin-x64"
rm -rf "$DEST"
mkdir -p "$DEST"
lipo -create "$ARM/bin/node" "$X64/bin/node" -output "$DEST/node"
chmod 0755 "$DEST/node"
# npm is plain JavaScript, the same in both downloads.
cp -R "$ARM/lib/node_modules/npm" "$DEST/npm"
cp "$ARM/LICENSE" "$DEST/LICENSE"
echo "$WANTED" > "$MARKER"
echo "fetch-node: $WANTED ($(lipo -archs "$DEST/node")) → $DEST"
