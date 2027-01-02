# Lino Browser Architecture

A fast map of the repository so contributors and agents can locate code, boundaries, and build/test workflows without scanning all ~245 Swift files.

---

## 1. Repository Layout

| Path | Role |
| --- | --- |
| `project.yml` | **Single source of truth** for Xcode targets (`lino`, `linoTests`), SPM packages, version numbers, and `Info.plist` keys (`xcodegen` generates gitignored `Lino.xcodeproj`) |
| `lino/App/` | App entry (`LinoApp`, `LinoRoot`, `WindowServicesHost`, `WindowFactory`, commands) |
| `lino/Core/BrowserEngine/` | WebKit engine wrapper (`BrowserEngine`, `BrowserPage`, `BrowserPage+WebKitPolicies`, `BrowserPage+AnimatedSVG`, `AnimatedSVGImageGuard`, `BrowserPageHostView`, `LinoWKWebView`, `Scripts/LinoBrowserScripts`) |
| `lino/Core/` | Shared platform primitives (`Services/App`, `Services/Web`, `Extensions`, `Utilities`, `Constants`, `Domain`) |
| `lino/Features/` | Vertical feature slices (Models / Services / State / Views): `Agent`, `Browser`, `Downloads`, `Environment`, `FindInPage`, `History`, `Importer`, `Launcher`, `Onboarding`, `Passwords`, `Player`, `Privacy`, `Proxy`, `Search`, `Settings`, `Sidebar`, `Tabs`, `Userscripts`, `WebExtensions` |
| `lino/Shared/` | Reusable UI components, icons, toast, dialogs, modifiers |
| `lino/Resources/` | Bundled static assets: `AdBlock/` (`macos-tds.json.gz`, baseline filter lists, `extended-css.min.js`), `WebScripts/` (`ddg-content-scope-fingerprint.js`, `duckduckgo-autofill.js`), `bin/sing-box`, `lib/` (Rust Passkey caBLE static lib) |
| `lino-agent/` | Standalone Swift CLI & local MCP stdio bridge talking to the running app over Unix domain socket (`~/Library/Application Support/Lino/agent.sock`) |
| `rust/lino-cable/` | Minimal Rust FFI library for FIDO2/Passkey hybrid (caBLE) QR authentication |
| `scripts/` | Setup, build/packaging (`build-unsigned.sh`, `build.sh`, `make-dmg.sh`), vendored OSS script updaters (`update-*.sh`, `update-adblock-baseline.py`), and pinned upstream patches (`scripts/patches/*.patch`, `scripts/privacy/*`) |
| `linoTests/` | Unit & WebKit integration tests (Swift Testing + XCTest) |
| `assets/` | Actively referenced repo/README/DMG images only (`icon.png`, `lino-browser-benchmark-zh.jpg`, `dmg/*`) |
| `Vendor/SplitView/LICENSE` | Historical MIT license attribution only (window chrome uses native AppKit `NSSplitView`) |

---

## 2. Runtime & Process Architecture

### App Shell & View Hierarchy (AppKit-First + Scoped SwiftUI)

```
LinoApp / WindowServicesHost (one per NSWindow; owns TabManager, HistoryManager, DownloadManager, MediaController)
 └─ BrowserShellViewController (AppKit NSSplitViewController-style shell, sidebar + content pane)
     ├─ SidebarHostingController (IsolatedSidebarContentView — narrow Combine subscriptions only)
     └─ BrowserContentPaneViewController (manages 1–4 SplitView panes + overlays)
         └─ BrowserPaneSlot (unclipped cardClipView + shadow-matched CornerSpandrelNSView + IsolatedURLBarView)
             └─ BrowserPageHostView (Ora-style bounded MRU warm-tab stack, zero reparenting across recent tabs)
                 └─ LinoWKWebView (native AppKit gestures, hardware scroll-phase tracking, native Finder file-drop)
```

Key design rules:
- **AppKit owns window geometry, hit-testing, and `WKWebView` hosting**; SwiftUI renders isolated chrome leaves with `sizingOptions = []` and narrow publishers.
- **`BrowserPage` is modularized by responsibility**: core navigation/lifecycle (`BrowserPage.swift`), native WebKit privacy/perf/allowlist SPIs (`BrowserPage+WebKitPolicies.swift`), and on-demand animated SVG rasterization (`BrowserPage+AnimatedSVG.swift`).

### Privacy, AdBlock & Space Isolation Stack

| Layer | Implementation | Key Files |
| --- | --- | --- |
| **Tracker blocking** | Official `duckduckgo/TrackerRadarKit` (SwiftPM) compiling bundled `macos-tds.json.gz` into a compact `~8.2 MB` entity-aware WebKit DFA | `TrackerRadarEngine.swift`, `BrowserPrivacyService.swift` |
| **Ad blocking** | `AdguardTeam/SafariConverterLib` (SwiftPM) compiling network-first lean v15 DFAs (`~15 MB`, `0` global `css-display-none` rules); optional `advancedBlocking` loads `@adguard/extended-css` + `@adguard/scriptlets` only when enabled | `AdBlockBucket.swift`, `AdBlockEngine.swift`, `AdBlockFilterUpdater.swift`, `AdBlockScriptletRuntime.swift` |
| **Per-site allowlisting** | Native `WKWebpagePreferences._setContentRuleListsEnabled:exceptions:` (0 XPC rule-list swaps per navigation) | `BrowserPage+WebKitPolicies.swift`, `BrowserPrivacyService.swift` |
| **Space storage & proxy** | Per-Space `WKWebsiteDataStore(forIdentifier:)`, per-Space loopback proxy port served by **one single shared multi-inbound `sing-box` daemon** routing `inbound -> outbound` via native `route.rules` | `BrowserEngine.swift`, `SingBoxManager.swift`, `SingBoxConfigBuilder.swift` |
| **Native C++ isolation** | `_WKProcessPoolConfiguration.setTimeZoneOverride:`, `_setShouldAllowUserInstalledFonts:`, `_setICECandidateFilteringEnabled:`, `_setEnumeratingAllNetworkInterfacesEnabled:`, `WebRTCSocketsProxyingEnabled`, `WebRTCRelayBypassDisabled`, Link Tracking Protection, GPC | `BrowserEngine.swift`, `BrowserPage+WebKitPolicies.swift` |
| **Stealth JS fingerprint layer** | Single unified `ddg-content-scope-fingerprint.js` (`~34 KB`, built from `duckduckgo/content-scope-scripts@26.3.0` + `scripts/privacy/*`) parameterized by 96-line `BrowserEnvironmentScriptBuilder`: ES6 method-shorthand `wrapNative` (zero WebKit `ProxyObject` leaks), readout-only Canvas (`>= 16×16` & `>= 16` colors, skipping WebGL & `1×1` probes), idempotent `OfflineAudioContext`-only perturbation, full `Intl.*` + `Date.toString` locale alignment, challenge-frame exemption | `BrowserEnvironmentScriptBuilder.swift`, `scripts/privacy/lino-content-feature.js`, `scripts/privacy/lino-ddg-fingerprint-entry.js` |
| **Password managers & Native Messaging** | Dual-track `PasswordManagerProviderRegistry` (`.lino` built-in Keychain vault vs `.externalExtension`, with `PasswordVaultProvider` contract for future native adapters). External password managers (Bitwarden, KeePassXC, 1Password, Proton Pass, etc.) run per-Space via `WKWebExtension`, yield built-in autofill & Passkey interception cleanly, and bridge to macOS desktop helpers over standard 4-byte LE JSON `stdio` Native Messaging (`NativeMessagingHostBridge`) with first-use trust prompts | `PasswordManagerProviderRegistry.swift`, `ExternalPasswordManagerCatalog.swift`, `NativeMessagingHostBridge.swift`, `WebExtensionManager.swift`, `ExternalPasswordManagersSettingsSection.swift` |

---

## 3. Vendored Open-Source Web Bundles (Build-From-Source Only)

Never add Swift runtime string-patching hacks over minified JS. All bundled WebKit scripts are reproducibly built from pinned upstream tags + versioned `git diff` patches so routine `xcodebuild` needs no Node.js:

| Bundled Resource | Upstream & Pinned Tag | Rebuild Script | Patch / Entry |
| --- | --- | --- | --- |
| `lino/Resources/WebScripts/ddg-content-scope-fingerprint.js` | `duckduckgo/content-scope-scripts@26.3.0` | `scripts/update-privacy-scripts.sh` | `scripts/patches/ddg-content-scope-scripts-26.3.0.patch` + `scripts/privacy/*` |
| `lino/Resources/WebScripts/duckduckgo-autofill.js` | `duckduckgo/duckduckgo-autofill@19.4.0` | `scripts/update-autofill-engine.sh` | `scripts/patches/duckduckgo-autofill-19.4.0.patch` |
| `lino/Resources/AdBlock/extended-css.min.js` | `AdguardTeam/ExtendedCss@v2.3.0` | `scripts/update-extended-css.sh` | `scripts/patches/adguard-extended-css-2.3.0.patch` |
| `lino/Resources/AdBlock/macos-tds.json.gz` + baseline `.txt.gz` | DuckDuckGo Tracker Radar `v6` + AdGuard filter lists | `scripts/update-adblock-baseline.py` | — |

Upgrade workflow: bump the tag in `scripts/update-*.sh`, rebase the matching `.patch`, run the updater + `node --check`, update `THIRD_PARTY_NOTICES.md`, and run affected tests.
