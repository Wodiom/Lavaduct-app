<div align="center">

# Lavaduct

Lavaduct turns Chrome extensions into Firefox add-ons that stay installed after Firefox quits, for Firefox users on Windows, Linux and macOS.

<img src="https://wodiom.com/lavaduct/assets/lavaduct-og.jpg" alt="Lavaduct: run Chrome extensions in Firefox" width="760">

**[Download](https://github.com/Wodiom/Lavaduct-app/releases/latest)** · [Website](https://wodiom.com/lavaduct/?utm_source=github&utm_medium=readme&utm_campaign=lavaduct)

[![macOS 13+ | Windows 10+ | Linux](https://img.shields.io/badge/platforms-macOS%2013%2B%20%7C%20Windows%2010%2B%20%7C%20Linux-000000)](https://wodiom.com/lavaduct/?utm_source=github&utm_medium=readme&utm_campaign=lavaduct)
[![Latest release](https://img.shields.io/github/v/release/Wodiom/Lavaduct-app)](https://github.com/Wodiom/Lavaduct-app/releases/latest)
[![License: PolyForm Shield 1.0.0](https://img.shields.io/badge/license-PolyForm%20Shield%201.0.0-blue)](LICENSE)

</div>

<p align="center">
  <video src="https://github.com/user-attachments/assets/224cd2f6-cd57-4146-ab83-49110d587348" width="380" controls muted></video>
</p>

Paste a Chrome Web Store link into Lavaduct, or drop in a `.crx`, `.zip` or
folder. Lavaduct converts the extension, fills in the Chrome APIs that Firefox
doesn't have, and installs it into the Firefox you already use. Release Firefox
takes it as it is, with nothing to sign and nothing to switch on.

## Install

**macOS**, with [Homebrew](https://brew.sh):

```sh
brew install --cask magicelk235/magicelklabs/lavaduct
```

Or download [Lavaduct.dmg](https://github.com/Wodiom/Lavaduct-app/releases/latest/download/Lavaduct.dmg),
open it and drag Lavaduct into Applications.

**Windows**: download [Lavaduct-setup.exe](https://github.com/Wodiom/Lavaduct-app/releases/latest/download/Lavaduct-setup.exe)
and open it. If Windows says it protected your PC, click More info, then Run anyway.

**Linux**: download the [AppImage](https://github.com/Wodiom/Lavaduct-app/releases/latest/download/Lavaduct.AppImage),
which runs on most distributions, or the [.deb](https://github.com/Wodiom/Lavaduct-app/releases/latest/download/Lavaduct.deb)
for Debian, Ubuntu and Mint.

```sh
cd ~/Downloads && chmod +x Lavaduct.AppImage && ./Lavaduct.AppImage
# or
sudo apt install ~/Downloads/Lavaduct.deb
```

## Requirements

- macOS 13 or later on Apple Silicon or Intel, Windows 10 or later, or Linux on x86-64.
- Firefox 153 or later: Release, Beta, Developer Edition, Nightly or ESR, and
  the Snap and Flatpak builds on Linux.
- On a Mac, Full Disk Access. Lavaduct asks for it the first time it opens,
  because macOS keeps Firefox's profiles out of reach without it. The same
  permission covers its agent.

## Features

- **Add-ons stay installed.** Release Firefox drops unsigned add-ons when it
  quits. A small agent starts with your computer and, a second or two after
  Firefox opens, loads your add-ons back with their settings and data.
- **Add to Firefox on the Chrome Web Store.** Turn the button on in Settings →
  Extensions and every extension's store page gets one. It shows progress on
  the page, opens Lavaduct if it isn't running, and takes the extension out
  again once it's installed.
- **Chrome APIs Firefox lacks.** Lavaduct rewrites each manifest for Firefox and
  adds a small layer on top: `chrome.sidePanel` opens in Firefox's sidebar, a
  service worker runs as an event page, `chrome.offscreen` runs in a hidden
  frame, `identity.getAuthToken` signs in through Firefox's own window, and
  websites listed in `externally_connectable` reach the add-on through a page
  bridge. When a desktop app's Chrome native host allows the extension,
  Lavaduct sets up the Firefox one too.
- **Your own Firefox and profile.** No Nightly or second profile needed.
  Add-ons go into Firefox's default profile, or any other you pick.
- **Store updates.** With a license, extensions from the Chrome Web Store
  update every week.

Most Manifest V2 and V3 extensions convert. When one can't work in Firefox,
the conversion stops and says why.

| Add to Firefox on the store page | Settings |
| --- | --- |
| <img src="https://github.com/user-attachments/assets/3baac398-9036-4b4b-8c9b-be979c4de9f5" alt="Chrome Web Store page with an Add to Firefox button" width="420"> | <img src="https://github.com/user-attachments/assets/d60562e1-c00b-428b-9b0c-5c1ed89c5415" alt="Lavaduct settings" width="420"> |

## Pricing

Two extensions are free. A one-time license unlocks unlimited conversions and
keeps them installed. Prices are on the [website](https://wodiom.com/lavaduct/?utm_source=github&utm_medium=readme&utm_campaign=lavaduct#pricing).

## Privacy

Converting happens on your computer. Lavaduct goes online to download
extensions from the Chrome Web Store, check your license with Polar, keep its
converter current from npm and look for a new version on GitHub. It has no
analytics.

### Problem reports

On the Mac, Report this issue (a failed conversion), Report a Problem (an
add-on's sheet) and Settings → Support → Report a Bug open the same sheet: a
box for what happened, an email field, and the details Lavaduct adds. Send
files the report in a private Wodiom repo. Nothing is public; the email goes
into that private issue and nowhere else.

A report carries the app and macOS versions, the Firefox and engine versions,
the extension's name (plus its store link, version or add-on ID where there is
one), what Lavaduct said, the agent's last error for a bug report, and the end
of the conversion log. The log's home folder becomes `~`. No license key, Mac
name or file paths go out beyond what the log already shows, and you see all
of it under "Details Lavaduct adds" before sending.

## Feedback

[Open an issue](https://github.com/Wodiom/Lavaduct-app/issues/new/choose) for
a bug or an extension that didn't convert, or email support@wodiom.com. See
[CONTRIBUTING.md](CONTRIBUTING.md) if you want to send a fix.

## Internals

How problem reports and the Add to Firefox button work, and how the code is
laid out, is in [docs/INTERNALS.md](docs/INTERNALS.md).
The conversion engine is the [lavaduct CLI](https://github.com/Wodiom/Lavaduct),
installed from npm as `@wodiom/lavaduct`.

## License

PolyForm Shield 1.0.0: free to use and modify, but you can't use it to build a
competing product. See [LICENSE](LICENSE). Inter is under the SIL Open Font
License, see `src/assets/fonts/OFL.txt`.
