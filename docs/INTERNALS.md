# Lavaduct internals

The repository root holds the Windows and Linux app: a Tauri 2 shell (Rust)
with a React and TypeScript interface that follows the design of the Mac app.
The Mac app is a native SwiftUI app in `macos/` (see `macos/README.md`).
The conversion engine is [lavaduct](https://github.com/Wodiom/Lavaduct),
installed from npm as `@wodiom/lavaduct`.

## Problem reports on the Mac

Report this issue (a failed conversion), Report a Problem (an add-on's sheet)
and Settings → Support → Report a Bug open the same sheet. Send posts it to the
Wodiom report relay at `https://report.wodiom.com/` (wodiom-report-relay, in
the private `Wodiom/report-relay` repo), which files it
in the private `Wodiom/reports` repo. What a report contains is described under
Privacy in the [README](../README.md#problem-reports).

When the relay doesn't answer, the sheet offers the old prefilled GitHub issue
instead (`IssueReport.swift`). A Debug build sends to `LAVADUCT_REPORT_URL`
when it's set.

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
