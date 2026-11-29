# IPA Downloader

<p align="center">
  <img src="icon.png" width="110" alt="IPA Downloader Icon" style="border-radius: 24px;" />
</p>

<p align="center">
  <a href="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/release-build.yml"><img src="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/release-build.yml/badge.svg" alt="Release Build" /></a>
  <a href="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/nightly-build.yml"><img src="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/nightly-build.yml/badge.svg" alt="Nightly Build" /></a>
  <a href="https://github.com/manhchu2904/IPA-Downloader/releases"><img src="https://img.shields.io/github/v/release/manhchu2904/IPA-Downloader?include_prereleases&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/iOS-15.0%2B-blue" alt="iOS 15.0+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--only-blue.svg" alt="License: GPL-2.0-only" /></a>
</p>

<p align="center">
  <a href="README.md">Tiếng Việt</a> | <b>English</b>
</p>

A native SwiftUI iOS app for searching the App Store, browsing purchased apps, downgrading to older versions, downloading `.ipa` files directly from Apple, and installing them on-device without a computer.

Built on top of [`majd/ipatool`](https://github.com/majd/ipatool) via `gomobile` alongside **Unicorn Engine 2.1.4** (running in TCI interpreter mode) for on-device FairPlay SAP signing.

---

## Features

- **Direct Apple Connection**: Sign in with your Apple ID (2FA supported) and download straight from Apple's servers. Credentials and session tokens are stored locally and refreshed automatically when expired.
- **Search & Purchased Apps**: Search the App Store, switch storefronts quickly, and browse apps your account owns (including apps removed from the public App Store).
- **Version History & Downgrade**: Browse older builds with resolved version numbers (e.g. `v1.2.3`) or enter an External Version ID directly.
- **Resumable & Background Downloads**: Pause and resume downloads right where they left off, track real-time speed, and keep downloads running when backgrounded or locked with completion notifications.
- **Multi-Account Support & Backups**:
  - Sign in with multiple Apple IDs; downloaded `.ipa` files are organized into per-account folders (`Documents/IPAs/<Apple_ID>/`) to keep licenses clear.
  - Import existing `.ipa` files from the Files app, and export/import encrypted account backups (`.ipadlbackup`).
- **On-Device OTA Installer**:
  - Install downloaded `.ipa` packages directly via `itms-services://`, with two modes configurable in the **Accounts** tab:
    1. **Direct Mode (Recommended)**: No certificate setup required. Sends only basic metadata (`Bundle ID`, app name, version, local port) to generate an HTTPS manifest while streaming the `.ipa` locally from `http://127.0.0.1:<port>/payload.ipa`.
    2. **Local HTTPS Mode (Experimental)**: Generates an on-device RSA-2048 Root CA to serve both the manifest and `.ipa` over local HTTPS (requires installing and trusting the CA profile under *Settings → General → About → Certificate Trust Settings*).

---

## Requirements & Notes

- **OS**: iOS / iPadOS 15.0 or later.
- **Installation**: No JIT required — works cleanly via TrollStore, SideStore, AltStore, Sideloadly, or personal/enterprise signing.
- **GitHub Actions Builds**: Nightly builds let you choose `.ipa` (for real devices), `.app` (for iOS Simulator `arm64`), or both.

---

## Credits

- **[majd/ipatool](https://github.com/majd/ipatool)** by [Majd Alfhaily](https://github.com/majd) — core App Store API and IPA download engine.
- **[Unicorn Engine](https://www.unicorn-engine.org/)** — CPU emulator used for FairPlay SAP signing.

---

## License

Released under the **GNU General Public License v2.0 only (`GPL-2.0-only`)** — version 2.0 only (without "or any later version"), see [LICENSE](LICENSE). `GPL-2.0-only` is used to match static linking with **Unicorn Engine**.

**Third-party components:**
- **[Unicorn Engine 2.1.4](https://github.com/unicorn-engine/unicorn)** (and patches in [`scripts/patches/unicorn-ios.patch`](scripts/patches/unicorn-ios.patch)): `GPL-2.0-only`
- **[majd/ipatool](https://github.com/majd/ipatool)**: `MIT`

## Disclaimer

This project is intended for educational use and personal app backups. It is not affiliated with Apple Inc.; users are responsible for how they use it.
