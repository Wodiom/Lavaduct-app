#!/bin/bash
# Build persist.mjs from a lavaduct-persist checkout into Resources/firefox, the file
# the app runs on its bundled node for every Firefox install. This is the
# checkout's `npm run bundle`, as the Tauri app's scripts/bundle-persist.mjs runs it.
#
# The checkout is $PERSIST_REPO, else lavaduct-persist next to this repo (../../lavaduct-persist
# from macos/). Its dependencies are installed first when they're missing.
#
# Run by the Xcode "Build Persist" phase, right after "Fetch Node", whose node and
# npm it uses. Skips the bundle when persist.mjs is newer than everything it's
# built from.
set -euo pipefail

ROOT="${SRCROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
PERSIST="${PERSIST_REPO:-$ROOT/../../lavaduct-persist}"
OUT="$ROOT/Resources/firefox/persist.mjs"
NODE_DIR="$ROOT/Resources/node"

# Persist's source lives in a private repo. A checkout without it builds an app
# without Firefox support; release.sh refuses to ship that build. Xcode copies
# Resources/firefox whether or not it holds anything, so the folder must exist,
# and an earlier build's persist.mjs must not ship in a build without persist.
if [ ! -f "$PERSIST/scripts/bundle.mjs" ]; then
  echo "warning: build-persist: $PERSIST isn't a lavaduct-persist checkout. This build has no Firefox support. Set PERSIST_REPO to build it."
  mkdir -p "$(dirname "$OUT")"
  rm -f "$OUT"
  exit 0
fi
PERSIST="$(cd "$PERSIST" && pwd)"

# The bundled node and npm from fetch-node.sh. Xcode runs build phases with a bare
# PATH, so node's own folder goes first for anything npm starts.
[ -x "$NODE_DIR/node" ] && [ -f "$NODE_DIR/npm/bin/npm-cli.js" ] \
  || { echo "error: build-persist: no node in $NODE_DIR. Run Resources/bin/fetch-node.sh first."; exit 1; }
export PATH="$NODE_DIR:$PATH"
node() { "$NODE_DIR/node" "$@"; }
npm() { "$NODE_DIR/node" "$NODE_DIR/npm/bin/npm-cli.js" "$@"; }

cd "$PERSIST"
if [ ! -d node_modules/esbuild ]; then
  npm ci --no-audit --no-fund
fi
if [ -f "$OUT" ] && [ -z "$(find src scripts/bundle.mjs package.json package-lock.json -newer "$OUT" -print -quit 2>/dev/null)" ]; then
  echo "build-persist: $OUT is up to date, skipping."
  exit 0
fi
mkdir -p "$(dirname "$OUT")"
node scripts/bundle.mjs "$OUT"
echo "build-persist: $(node "$OUT" --version) → $OUT"
