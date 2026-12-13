# Lavaduct

Lavaduct converts Chrome extensions for Firefox and keeps them installed across
restarts. The repository root holds the Windows and Linux app: a Tauri 2 shell (Rust)
with a React and TypeScript interface that follows the design of the Mac app.
The conversion engine is [lavaduct](https://github.com/magicelk235/Lavaduct),
installed from npm as `@wodiom/lavaduct`.

The Mac app is a native SwiftUI app in `macos/` (see `macos/README.md`).
It needs Xcode and XcodeGen (`brew install xcodegen`):

```sh
cd macos
xcodegen generate
xcodebuild test -project Lavaduct.xcodeproj -scheme Lavaduct -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
./build.sh              # signed universal build, installed to /Applications
./release.sh            # notarized DMG and Sparkle appcast
```

### Problem reports on the Mac

Report this issue (a failed conversion), Report a Problem (an add-on's sheet)
and Settings → Support → Report a Bug open the same sheet: a box for what
happened, an email field, and the details Lavaduct adds. Send posts it to the
Wodiom report relay at `https://report.wodiom.com/`
([wodiom-report-relay](https://github.com/Wodiom/report-relay)), which files it
in the private `Wodiom/reports` repo. Nothing is public; the email goes into
that private issue and nowhere else.

A report carries the app and macOS versions, the Firefox and engine versions,
the extension's name (plus its store link, version or add-on ID where there is
one), what Lavaduct said, the agent's last error for a bug report, and the end
of the conversion log. The log's home folder becomes `~`. No license key, Mac
name or file paths go out beyond what the log already shows, and the user sees
all of it under "Details Lavaduct adds" before sending. When the relay doesn't
answer, the sheet offers the old prefilled GitHub issue instead
(`IssueReport.swift`). A Debug build sends to `LAVADUCT_REPORT_URL` when it's set.

## Development

Needs Node 22 or later and a Rust toolchain. On Linux, also install Tauri's
system packages (`libwebkit2gtk-4.1-dev`, `librsvg2-dev`, `libxdo-dev`,
`libssl-dev`, `libayatana-appindicator3-dev`).

The app bundles Node and persist.mjs. Fetch them once before building:
`node scripts/fetch-node.mjs` and
`node scripts/bundle-persist.mjs <c2f-persist checkout>`. Set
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
   its `latest.json`, plus copies named without the version
   (`Lavaduct-setup.exe`, `Lavaduct.AppImage`, `Lavaduct.deb`) that the
   website links to through `releases/latest/download/`.
3. On a Mac, build the Mac app with `cd macos && ./release.sh`, then run
   `./release.sh --upload v<version>` once the workflow is done. It attaches
   the DMG, the update zip and `appcast.xml` to the draft and publishes it.

## The Add to Firefox button

`store-button/` is a small Firefox add-on that puts an Add to Firefox button
on Chrome Web Store pages. Settings → Extensions installs it through persist
like any other add-on, stamped with the app's version so persist reloads it
after an update, and writes the native messaging manifest for
`com.wodiom.lavaduct` (`~/.mozilla/native-messaging-hosts` on Linux, a file in
the app's settings folder plus `HKCU\Software\Mozilla\NativeMessagingHosts` on
Windows).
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
