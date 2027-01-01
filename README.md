<div align="center">
  <img width="128" height="128" src="assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p><strong>A fast, native WebKit fingerprint browser for macOS — Spaces, extensions, and a built-in AI Agent.</strong></p>

  <p>
    <a href="https://thelino.org">Website</a>
    ·
    <a href="https://thelino.org/docs/">Docs</a>
    ·
    <a href="https://thelino.org/agent/">AI Agent (MCP)</a>
    ·
    <a href="https://github.com/the-lino/LinoBrowser/releases/latest">Releases</a>
    ·
    <a href="README.zh-CN.md">简体中文</a>
  </p>

  <p>
    <a href="https://github.com/the-lino/LinoBrowser/releases/latest"><img src="https://img.shields.io/github/v/release/the-lino/LinoBrowser?style=flat-square&label=Release&color=2ea44f" alt="Latest Release"></a>
    <a href="https://github.com/the-lino/LinoBrowser/releases"><img src="https://img.shields.io/github/downloads/the-lino/LinoBrowser/total?style=flat-square&label=Downloads&color=0969da" alt="Total Downloads"></a>
    <img src="https://img.shields.io/badge/macOS-15%2B%20(Apple%20Silicon%20%26%20Intel)-0969da?style=flat-square" alt="macOS 15+">
    <img src="https://img.shields.io/badge/Swift-5.9-f05138?style=flat-square" alt="Swift 5.9">
    <a href="LICENSE"><img src="https://img.shields.io/github/license/the-lino/LinoBrowser?style=flat-square&color=2ea44f" alt="GPL-3.0 License"></a>
  </p>
</div>

Lino Browser is built natively for macOS with SwiftUI, AppKit, and WebKit — no Chromium or Electron overhead — aiming for a calm, low-friction browsing experience.

## Highlights

- **Native Fingerprint Browser** — Each Space runs as an independent fingerprint and proxy profile, with sidebar tabs, favorites, and collapsible pinned folders
- **3-State Tab Freezing** — Deep-freeze idle tabs at 0% CPU with instant restore, selectable memory modes, RAM-scaled reclamation, and an Always-Active whitelist
- **Extensions & Userscripts** — Per-Space Chrome/Firefox/Safari Web Extensions (macOS 15.4+) and `.user.js` userscripts with one-click install/update
- **Built-in Ad Blocking** — Native WebKit content blocking with AdGuard / EasyList filters, scriptlets, and extended CSS rules
- **Built-in AI Agent** — `lino-agent` CLI & stdio MCP server with parallel session leases and human handoff ([guide](https://thelino.org/agent/))
- **Omnibox Launcher** — Blended history, bookmarks, search engines, URL suggestions, and Chinese Pinyin search
- **Native macOS Integration** — Touch ID & phone QR passkeys, password autofill, browser data import, downloads, find in page, floating media player, and Picture in Picture
- **In-App Delta Updates** — EdDSA-verified Sparkle 2 updates for both Apple Silicon and Intel Macs

## Download & Installation

1. Download the DMG for your Mac from [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest):
   - **Apple Silicon (M-series):** `Lino-Browser-x.y.z.dmg`
   - **Intel (`x86_64`):** `Lino-Browser-x.y.z-intel.dmg`
2. Open the DMG and drag **Lino.app** into **Applications**.
3. **First launch (Gatekeeper):** Release builds are ad-hoc signed rather than Apple notarized, so allow it once using any method below:
   - Double-click **`打开 Lino · Open Lino.command`** inside the DMG's `打不开？ Can't open?` folder, or
   - Open **System Settings → Privacy & Security** and click **Open Anyway**, or
   - Run in Terminal:
     ```bash
     xattr -dr com.apple.quarantine "/Applications/Lino.app"
     open "/Applications/Lino.app"
     ```
4. Subsequent updates arrive in-app via Sparkle 2 and do not trigger Gatekeeper again.

## Quick Start

Requires macOS 15+, Xcode 26+, and [Homebrew](https://brew.sh):

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

`./scripts/setup.sh` installs required tooling via Homebrew and generates `Lino.xcodeproj` from `project.yml`.

## Development

- Regenerate Xcode project after editing `project.yml`: `xcodegen`
- Debug build: `./scripts/xcbuild-debug.sh`
- Run tests: `xcodebuild test -scheme lino -destination "platform=macOS"`
- Unsigned release + Sparkle 2 delta: `./scripts/build-unsigned.sh` (CI: `.github/workflows/release.yml`)
- Developer ID signed & notarized build: `./scripts/build.sh` (requires `.env`; see `.env.example`)
- AI Agent CLI/MCP setup: `"/Applications/Lino.app/Contents/Helpers/lino-agent" setup` ([docs](https://thelino.org/agent/))
- Official website source lives on the standalone `website` branch (Astro 5 on Cloudflare Pages)
- Engineering docs and invariants: [docs/README.md](docs/README.md)

## License

Lino Browser is licensed under [GPL-3.0](LICENSE). It is a modified fork of [Ora Browser](https://github.com/the-ora/browser) (GPL-3.0). Third-party libraries remain subject to their respective open-source licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project acknowledges the [Linux.do](https://linux.do/) community.
