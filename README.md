<div align="center">
  <img width="128" height="128" src="assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p><strong>A fast, native WebKit browser for macOS — with isolated Spaces, per-Space proxy routing, extensions, and a built-in AI Agent.</strong></p>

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

---

Lino Browser is built natively for macOS with **SwiftUI**, **AppKit**, and **WebKit** — no Chromium or Electron overhead. It keeps a calm, low-friction interface while giving each **Space** its own tabs, proxy route, browser environment, extensions, and userscripts.

## Features

### Spaces & Tab Performance
- **Isolated Spaces** — Separate work, personal, and research contexts with sidebar tabs, favorites, collapsible pinned folders, and optional bookmark mirroring into Private windows.
- **3-State Tab Freezing** — Deep-freeze idle tabs at 0% CPU with instant restore, selectable memory modes, RAM-scaled reclamation, and an Always-Active site whitelist.
- **Omnibox Launcher** — Blended history, favorites, pinned tabs, search engine shortcuts, URL suggestions, and Chinese Pinyin search.

### Per-Space Proxy & Environment Isolation
- **Embedded `sing-box` Routing** — Assign Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 nodes per Space with custom nodes, proxy chains, bypass rules, and single-process concurrent latency testing via Clash API.
- **Browser Environment Isolation** — Configure device presets, timezone, language, font isolation, and WebRTC IP leak protection independently from your proxy selection, and switch routes directly from the URL bar.

### Extensions, Userscripts & Privacy
- **Web Extensions (macOS 15.4+)** — Install Chrome, Firefox, and Safari extensions per Space from store URLs, archives, or installed browsers, complete with popups, options pages, and custom shortcuts.
- **Userscripts** — Tampermonkey-style `.user.js` scripts with automatic detection and one-click install/update on Greasy Fork, GitHub, and OpenUserJS, scoped per Space with isolated storage.
- **Built-in Ad Blocking** — Native WebKit content blocking powered by AdGuard and EasyList filters, scriptlets, and extended CSS cosmetic rules.

### Built-in AI Agent (`lino-agent`)
- **CLI & stdio MCP Server** — Let coding assistants browse, click, fill forms, inspect semantic page trees, handle iframes/dialogs/uploads, and read network logs over a local Unix domain socket.
- **Parallel-Safe Sessions** — Each MCP connection and terminal receives its own session and isolated tab leases, with ephemeral Spaces and human handoff support.

### Native macOS Experience
- **System Integration** — Native gestures, Touch ID & hybrid phone QR passkeys, password autofill, find in page, downloads, floating media player, and Picture in Picture.
- **Data Migration** — Import bookmarks (HTML), history, and browser data from Chrome, Safari, and Firefox.
- **Seamless Updates** — In-app Sparkle 2 binary delta updates verified with EdDSA for both Apple Silicon and Intel Macs.

## Installation

Download the DMG for your Mac from [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest):

| Architecture | Package | Requirement |
| :--- | :--- | :--- |
| **Apple Silicon** (M-series) | `Lino-Browser-x.y.z.dmg` | macOS 15.0+ |
| **Intel** (`x86_64`) | `Lino-Browser-x.y.z-intel.dmg` | macOS 15.0+ |

1. Open the downloaded `.dmg` and drag **Lino.app** into **Applications**.
2. Launch **Lino.app**.

> [!NOTE]
> **First launch (Gatekeeper):** Release builds are ad-hoc signed rather than Apple notarized, so macOS may block the first launch. Allow it once using any method below:
> - Double-click **`打开 Lino · Open Lino.command`** inside the DMG's `打不开？ Can't open?` folder, **or**
> - Open **System Settings → Privacy & Security** and click **Open Anyway**, **or**
> - Run in Terminal:
>   ```bash
>   xattr -dr com.apple.quarantine "/Applications/Lino.app"
>   open "/Applications/Lino.app"
>   ```
>
> Subsequent updates arrive in-app via Sparkle 2 (EdDSA-verified delta updates) and do not trigger Gatekeeper again.

## AI Agent (CLI & MCP)

Lino ships with a bundled `lino-agent` helper for terminal workflows and MCP-compatible clients (Claude, Codex, Cursor, etc.):

```bash
# Link ~/.local/bin/lino-agent and install/refresh the lino-browser skill
"/Applications/Lino.app/Contents/Helpers/lino-agent" setup
```

To connect via stdio MCP, point your MCP client to `lino-agent mcp`:

```json
{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<you>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}
```

See the full [AI Agent (MCP) Guide](https://thelino.org/agent/) for CLI commands, parallel session leases, and Space bindings.

## Building from Source

### Prerequisites
- macOS 15 or later
- Xcode 26 or later
- [Homebrew](https://brew.sh)

### Quick Start

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

`./scripts/setup.sh` installs required tooling (`xcodegen`, `swiftlint`, `swiftformat`, `xcbeautify`) via Homebrew and generates `Lino.xcodeproj` from `project.yml`.

### Common Commands

| Task | Command |
| :--- | :--- |
| Regenerate Xcode project | `xcodegen` |
| Debug build | `./scripts/xcbuild-debug.sh` |
| Run unit tests | `xcodebuild test -scheme lino -destination "platform=macOS"` |
| Unsigned release + Sparkle delta | `./scripts/build-unsigned.sh` (CI: `.github/workflows/release.yml`) |
| Developer ID signed & notarized build | `./scripts/build.sh` (requires `.env`; see `.env.example`) |

### Engineering Docs
- [docs/README.md](docs/README.md) — Documentation index and rules
- [docs/webkit-content-perf.md](docs/webkit-content-perf.md) — WebKit content-process, scrolling, and memory invariants
- [docs/app-shell-perf.md](docs/app-shell-perf.md) — SwiftUI shell isolation, startup prewarm, and search invariants
- [docs/release-and-auto-update.md](docs/release-and-auto-update.md) — Unsigned releases, Sparkle 2 delta updates, and EdDSA keys
- Official website source lives on the standalone `website` branch (Astro 5 deployed via Cloudflare Pages)

## Contributing

Contributions, bug reports, and feature requests are welcome:

- **Bug reports & feature requests:** Open an issue using the [GitHub Issues](https://github.com/the-lino/LinoBrowser/issues) templates.
- **Pull requests:** Read the relevant architecture invariants in [docs/README.md](docs/README.md) before modifying WebKit, app-shell, or release code, and regenerate `Lino.xcodeproj` with `xcodegen` if you edit `project.yml`.

## License & Acknowledgments

Lino Browser is licensed under [GPL-3.0](LICENSE). It is a modified fork of [Ora Browser](https://github.com/the-ora/browser) (GPL-3.0). Third-party libraries and filter lists remain subject to their respective open-source licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project acknowledges the [Linux.do](https://linux.do/) community.
