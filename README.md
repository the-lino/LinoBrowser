<div align="center">
  <img width="128" height="128" src="assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p><strong>A fast, native Mac fingerprint browser built on WebKit.</strong></p>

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

Lino is built natively for macOS in Swift and WebKit—no Chromium, no Electron, no account.

## What's inside

- Built-in fingerprint browser with a clean sidebar, favorites, and folders
- Split view for up to 4 tabs in columns, rows, or a grid
- Idle tabs freeze at 0% CPU and wake up instantly
- Chrome, Firefox, and Safari extensions (macOS 15.4+), userscripts, and built-in ad blocking
- Native command launcher for tabs, bookmarks, history, and search
- Touch ID passkeys, password autofill, browser import, and Picture in Picture
- Optional `lino-agent` CLI and local MCP server ([docs](https://thelino.org/agent/))
- Automatic in-app updates for both Apple Silicon and Intel Macs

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
- Engineering docs, architecture, and repo conventions: [docs/README.md](docs/README.md), [docs/architecture.md](docs/architecture.md), [AGENTS.md](AGENTS.md)

## License

Lino Browser is licensed under [GPL-3.0](LICENSE). It is a modified fork of [Ora Browser](https://github.com/the-ora/browser) (GPL-3.0). Third-party libraries remain subject to their respective open-source licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project acknowledges the [Linux.do](https://linux.do/) community.
