# Lavaduct

Lavaduct converts Chrome extensions for Firefox and keeps them installed across
restarts. It runs on Windows, Linux and macOS 13 or later (a universal app for
Apple Silicon and Intel): a Tauri 2 shell (Rust) with a React and TypeScript
interface that follows the design of Viaduct for macOS. The conversion engine
is [lavaduct](https://github.com/magicelk235/Lavaduct), installed from npm as
`@wodiom/lavaduct`.

## Development

Needs Node 22 or later and a Rust toolchain. On Linux, also install Tauri's
system packages (`libwebkit2gtk-4.1-dev`, `librsvg2-dev`, `libxdo-dev`,
`libssl-dev`, `libayatana-appindicator3-dev`).

The app bundles Node and persist.mjs. Fetch them once before building:
`node scripts/fetch-node.mjs` (add `darwin-universal` for a universal Mac
build) and `node scripts/bundle-persist.mjs <c2f-persist checkout>`. Set
`LAVADUCT_APP_ENGINE_PACK=<path to .tgz>` to install an engine from a local
`npm pack` instead of npm.

```sh
npm install
npm run tauri dev       # run the app with hot reload
npm test                # Vitest
cd src-tauri && cargo test
npx tauri build --debug --no-bundle
```

The dev build serves a component gallery at `#/gallery`
(<http://localhost:1420/#/gallery> under `npm run dev`), showing every shared
component in light and dark.

## Releasing

1. `node scripts/release.mjs <version>` sets the version, commits and tags.
   Push with `git push origin main v<version>`.
2. The Release workflow builds Windows and Linux into a draft release and
   its `latest.json`.
3. On a Mac with the Developer ID certificate and the `viaduct-notary`
   notarytool profile, with the updater key in `TAURI_SIGNING_PRIVATE_KEY`
   (and `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`) and a persist checkout in
   `PERSIST_REPO`:
   `node scripts/release-mac.mjs build`. It signs the bundled Node and the
   app, makes the DMG, notarizes and staples both, and signs the updater
   archive.
4. Once the workflow is done: `node scripts/release-mac.mjs publish v<version>`
   uploads the Mac files, adds macOS to `latest.json` and publishes the
   release.

On a Mac that had Viaduct 1.5, Lavaduct shares persist's state folder, so the
Firefox add-ons Viaduct kept show up in Lavaduct. While Viaduct 1.5's Firefox
agent still runs, Lavaduct installs nothing and says to update Viaduct: two
agents would load every add-on twice, and only Viaduct can remove its own.
Once Viaduct 1.6 has removed it, Lavaduct drops Viaduct's Add to Firefox
button, brings over Viaduct's records of the kept add-ons and sets up its own
agent, then puts its own Add to Firefox button where Viaduct's was.

## The Add to Firefox button

`store-button/` is a small Firefox add-on that puts an Add to Firefox button
on Chrome Web Store pages. Settings → Extensions installs it through persist
like any other add-on, stamped with the app's version so persist reloads it
after an update, and writes the native messaging manifest for
`com.wodiom.lavaduct` (`~/Library/Application Support/Mozilla/NativeMessagingHosts`
on macOS, `~/.mozilla/native-messaging-hosts` on Linux, a file in the app's
settings folder plus `HKCU\Software\Mozilla\NativeMessagingHosts` on Windows).
Each launch points that manifest at the running copy and updates old copies of
the add-on.

Firefox starts `lavaduct-app` itself as the host (`native_host.rs`), once per
message. An install or removal starts the app with `--store install <id>` or
`--store remove <id>`; a running Lavaduct gets the request through the
single-instance plugin. Installs run in the main window like a pasted store
link, and every step goes to `store-status.json` in the settings folder, which
the host reads when the page polls for progress. The Snap and Flatpak builds
of Firefox run in a sandbox that may not let them start a host outside it, so
the button may not reach Lavaduct there; pasting the link still works.

## Layout

- `src-tauri/`: the Rust shell. Window chrome lives in `window.rs` (Mica on
  Windows 11, a solid surface elsewhere).
- `src/theme/`: design tokens from the Mac app's `DESIGN.md` (`tokens.css`),
  the base styles, and the spring curves (`spring.ts`).
- `src/components/`: the shared components ported from the Mac app's
  `Theme.swift`.
- `src/screens/`: app screens, plus the dev gallery.

App icons come from `app-icon.png`: `AppIcon.icon` (Icon Composer) exported
with `ictool --rendition Default` at 1024 px, then shrunk to the 824 px macOS
icon body on a transparent 1024 canvas. Regenerate the set with
`npx tauri icon app-icon.png -o src-tauri/icons`, then delete the `android/`
and `ios/` folders it adds.

## License

PolyForm Shield 1.0.0, see `LICENSE`. Inter is under the SIL Open Font
License, see `src/assets/fonts/OFL.txt`.
