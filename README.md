<div align="center">
  <img width="150" height="150" src="/assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p>Fast, native WebKit browser for macOS.</p>
  <p>
    <a href="https://thelino.org">Website</a>
    ·
    <a href="https://thelino.org/docs/">Docs</a>
    ·
    <a href="https://thelino.org/agent/">AI Agent (MCP)</a>
    ·
    <a href="README.md">English</a>
    ·
    <a href="README.zh-CN.md">简体中文</a>
  </p>
</div>
<br/>
<p align="center">
  <a href="https://github.com/the-lino/LinoBrowser/releases/latest"><img src="https://badgen.net/badge/Release/v1.4.0/brightgreen" alt="Release v1.4.0"></a>
  <a href="https://www.apple.com/macos/"><img src="https://badgen.net/badge/macOS/15+/blue" alt="macOS 15+"></a>
  <a href="https://developer.apple.com/xcode/"><img src="https://badgen.net/badge/Xcode/26+/blue" alt="Xcode 26+"></a>
  <a href="https://swift.org"><img src="https://badgen.net/badge/Swift/5.9/orange" alt="Swift 5.9"></a>
  <a href="LICENSE"><img src="https://badgen.net/badge/License/GPL-3.0/green" alt="GPL-3.0"></a>
</p>

## Overview

Lino Browser is a macOS browser built with SwiftUI, AppKit, and WebKit. The project aims for a native, low-friction browsing experience without layering on unnecessary product surface area.

- Website: [Lino Browser (thelino.org)](https://thelino.org)
- Download: [Latest Release (DMG)](https://github.com/the-lino/LinoBrowser/releases/latest)
- Repository: [the-lino/LinoBrowser](https://github.com/the-lino/LinoBrowser)
- Organization: [the-lino](https://github.com/the-lino)
- Current version: `1.4.0`
- Platform: macOS 15 or later (Apple Silicon & Intel)

## Download & Installation

1. Download the DMG for your Mac from [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest):
   - **Apple Silicon (M-series):** `Lino-Browser-x.y.z.dmg`
   - **Intel (`x86_64`):** `Lino-Browser-x.y.z-intel.dmg`
2. Open the DMG and drag **Lino.app** into **Applications**.
3. **First launch (Gatekeeper):** Because release builds are ad-hoc signed (not Apple notarized), macOS may block the first launch. Use any of these one-time methods:
   - Double-click **`打开 Lino · Open Lino.command`** inside the DMG's `打不开？ Can't open?` folder, or
   - Open **System Settings → Privacy & Security** and click **Open Anyway**, or
   - Run in Terminal:
     ```bash
     xattr -dr com.apple.quarantine "/Applications/Lino.app"
     open "/Applications/Lino.app"
     ```
4. Subsequent updates for both Apple Silicon and Intel builds are delivered in-app via Sparkle 2 (EdDSA-verified delta updates) and do not trigger Gatekeeper again.

## Highlights

- Native macOS UI (SwiftUI + AppKit) and WebKit-based browsing
- Space isolation with sidebar tabs, favorites, and pinned tabs
- Per-Space proxy / tunnel routing powered by embedded `sing-box` (Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP/SOCKS5, custom nodes, proxy chains, and bypass rules)
- Per-Space browser environment & fingerprint isolation (device presets, timezone, language, font isolation, WebRTC IP leak protection — decoupled from proxy selection)
- Built-in ad blocking & privacy protections (AdGuard / EasyList filters, scriptlets, cosmetic rules)
- Built-in AI agent interface (`lino-agent` CLI & stdio MCP bridge)
- Search engine customization, URL suggestions, and quick launcher
- Bookmark, history, and browser data import
- Downloads, find in page, native passkeys (Touch ID & hybrid phone QR), passwords, and autofill
- Media playback, floating player, Picture in Picture, and RAM-scaled background tab reclamation
- In-app Sparkle 2 EdDSA-verified delta auto-updates

## Quick Start

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

The setup script installs required tooling via Homebrew and regenerates the Xcode project.

## Development

- Main app target: `lino`
- Project configuration is managed with `XcodeGen` in `project.yml`
- Regenerate the project after config changes with `xcodegen`
- Debug builds can be produced with `./scripts/xcbuild-debug.sh`
- Run tests in Xcode with `Product > Test` or via `xcodebuild test -scheme lino -destination "platform=macOS"`
- Unsigned (ad-hoc) releases with Sparkle 2 delta auto-updates run via GitHub Actions (`.github/workflows/release.yml`) and `./scripts/build-unsigned.sh`. See [docs/release-and-auto-update.md](docs/release-and-auto-update.md).
- Developer ID signed & notarized packaging uses `./scripts/build.sh` and requires local signing credentials from `.env`. See `.env.example`.
- Official website source lives on the standalone `website` branch (Astro 5 static site deployed via Cloudflare Pages)
- Engineering docs and documentation rules: [docs/README.md](docs/README.md)

## License

Lino Browser is licensed under [GPL-3.0](LICENSE). It is a modified fork of [Ora Browser](https://github.com/the-ora/browser) (GPL-3.0). Third-party libraries used by this project are licensed under their own open-source licenses. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project acknowledges the [Linux.do](https://linux.do/) community.

