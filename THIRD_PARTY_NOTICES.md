# Third-Party Notices

Lino Browser is licensed under [GPL-3.0](LICENSE). This repository redistributes and/or depends on third-party software that remains subject to its own licenses. This file lists the projects Lino uses so attribution stays complete.

Unless noted otherwise, versions are what currently ships: SwiftPM versions as resolved in `Package.resolved` (constraint in `project.yml`), Rust crates as locked in `rust/lino-cable/Cargo.lock`, and others as pinned in build scripts or bundled resource headers / manifests. Last checked: 2026-12-31.

---

## Upstream project

### Ora Browser

Lino Browser is a modified fork of **Ora Browser**. Substantial portions of the application architecture, UI, and feature code originated there and remain covered by the same GPL-3.0 terms.

- Project: [the-ora/browser](https://github.com/the-ora/browser)
- Website: [orabrowser.com](https://orabrowser.com/)
- License: GPL-3.0
- Relationship: Lino started from Ora and has since been rebranded and modified (including engine/UI changes). This notice exists so Ora’s authorship and license obligations are not lost after the local history rewrite.

Ora’s own third-party dependencies (Sparkle, Inject, SafariConverterLib, DuckDuckGo Autofill, AdGuard filter tooling, SplitView, and related assets) are listed in the sections below insofar as Lino still uses them.

---

## Swift Package Manager dependencies

Declared in `project.yml` and linked into the app (or Debug builds).

### Sparkle

- Project: [sparkle-project/Sparkle](https://github.com/sparkle-project/Sparkle)
- Version: `2.10.1` (constraint `from: 2.6.0`; release CI also uses the `2.10.1` `generate_appcast` CLI)
- Use: in-app software updates (`UpdateService`, embedded `Sparkle.framework`)
- License: MIT (plus Sparkle’s bundled external notices for bsdiff/sais/etc.)

### Inject

- Project: [krzysztofzablocki/Inject](https://github.com/krzysztofzablocki/Inject)
- Version: `1.6.0` (constraint `from: 1.5.2`)
- Use: Debug-only SwiftUI/AppKit hot reloading (`@ObserveInjection` / `enableInjectionIfDebug()`)
- License: MIT
- Note: intended for local Debug workflows with InjectionIII; not a shipping Release feature dependency beyond the SPM link

### AdGuard SafariConverterLib

- Project: [AdguardTeam/SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib)
- Version: `4.3.4` (constraint `from: 4.3.2`)
- Products used: `ContentBlockerConverter` (linked), `FilterEngine` (imported by the AdBlock engine)
- Use: compile AdGuard/EasyList-compatible rules into WebKit content-blocker / advanced blocking payloads
- License: GPL-3.0

#### Transitive SwiftPM packages (via SafariConverterLib)

- **[ameshkov/swift-psl](https://github.com/ameshkov/swift-psl)** (`1.1.218`, MIT) — Public Suffix List lookup and bundled `swift-psl_PublicSuffixList.bundle`
- **[gumob/PunycodeSwift](https://github.com/gumob/PunycodeSwift)** (`3.0.0`, MIT) — IDNA / Punycode domain conversion
- **[apple/swift-argument-parser](https://github.com/apple/swift-argument-parser)** (`1.5.0`, Apache-2.0) — transitive package dependency of `SafariConverterLib`

### FaviconFinder

- Project: [will-lumley/FaviconFinder](https://github.com/will-lumley/FaviconFinder)
- Version: `5.1.5` (constraint `from: 5.1.5`)
- Use: website favicon discovery across HTML `<link>` tags, Web Application Manifests, and `/favicon.ico`
- License: MIT

#### Transitive SwiftPM packages (via FaviconFinder)

- **[scinfu/SwiftSoup](https://github.com/scinfu/SwiftSoup)** (`2.15.1`, MIT) — HTML5 DOM parser used by `FaviconFinder`

### DuckDuckGo TrackerRadarKit

- Project: [duckduckgo/TrackerRadarKit](https://github.com/duckduckgo/TrackerRadarKit)
- Version: `4.1.0` (constraint `from: 4.1.0`)
- Use: compiles DuckDuckGo's entity-aware Tracker Radar dataset (`lino/Resources/AdBlock/macos-tds.json.gz`, fetched from `staticcdn.duckduckgo.com/trackerblocking/v6/current/macos-tds.json`) into a compact native WebKit `WKContentRuleList`
- License: Apache-2.0

---

## Bundled native binary & static library

### sing-box

- Project: [SagerNet/sing-box](https://github.com/SagerNet/sing-box)
- Version: `1.14.7` (override with `SING_BOX_VERSION` / `SING_BOX_REF`)
- Local path: `lino/Resources/bin/sing-box`
- Build script: `scripts/build-sing-box.sh`
- Default build tags: `with_quic,with_utls,with_clash_api` (`CGO_ENABLED=0`; built separately for arm64 and x86_64 release DMGs)
- Use: embedded proxy / tunnel helper shipped inside the app bundle
- License: GPL-3.0-or-later (upstream also adds a name/association restriction; see upstream `LICENSE`)

### Rust crates in `liblino_cable.a` (`rust/lino-cable`)

Lino’s first-party `rust/lino-cable` static library (`lino/Resources/lib/liblino_cable.a`, built via `scripts/build-passkey-cable.sh`) implements FIDO caBLE v2 / Hybrid Passkey transport and links the following direct Rust crates (exact locked versions from `rust/lino-cable/Cargo.lock`):

| Crate | Version | License | Project |
| --- | --- | --- | --- |
| `base64` | `0.23.1` | MIT OR Apache-2.0 | [marshallpierce/rust-base64](https://github.com/marshallpierce/rust-base64) |
| `btleplug` | `0.11.8` | MIT / Apache-2.0 / BSD-3-Clause | [deviceplug/btleplug](https://github.com/deviceplug/btleplug) |
| `crypto-glue` | `0.2.3` | MPL-2.0 | [kanidm/crypto-glue](https://github.com/kanidm/crypto-glue) |
| `futures` | `0.3.34` | MIT OR Apache-2.0 | [rust-lang/futures-rs](https://github.com/rust-lang/futures-rs) |
| `hex` | `0.4.3` | MIT OR Apache-2.0 | [KokaKiwi/rust-hex](https://github.com/KokaKiwi/rust-hex) |
| `serde` | `1.0.230` | MIT OR Apache-2.0 | [serde-rs/serde](https://github.com/serde-rs/serde) |
| `serde_cbor_2` | `0.13.0` | MIT OR Apache-2.0 | [kanidm/cbor](https://github.com/kanidm/cbor) |
| `serde_json` | `1.0.157` | MIT OR Apache-2.0 | [serde-rs/json](https://github.com/serde-rs/json) |
| `tokio` | `1.54.2` | MIT | [tokio-rs/tokio](https://github.com/tokio-rs/tokio) |
| `tokio-tungstenite` | `0.28.0` | MIT | [snapview/tokio-tungstenite](https://github.com/snapview/tokio-tungstenite) |
| `url` | `2.5.9` | MIT OR Apache-2.0 | [servo/rust-url](https://github.com/servo/rust-url) |
| `uuid` | `1.29.3` | Apache-2.0 OR MIT | [uuid-rs/uuid](https://github.com/uuid-rs/uuid) |

The full dependency graph (258 crates locked in `rust/lino-cable/Cargo.lock`) uses MIT, Apache-2.0, BSD-2/3-Clause, MPL-2.0, Unicode-3.0, and Unlicense terms.

---

## Vendored / bundled web scripts

### DuckDuckGo Autofill

- Project: [duckduckgo/duckduckgo-autofill](https://github.com/duckduckgo/duckduckgo-autofill)
- Version / tag: `19.4.0` (built from source with `scripts/patches/duckduckgo-autofill-19.4.0.patch`)
- Local path: `lino/Resources/WebScripts/duckduckgo-autofill.js`
- Build script: `scripts/update-autofill-engine.sh`
- Use: password / autofill WebKit user script
- License: Apache-2.0

### DuckDuckGo Content Scope Scripts

- Project: [duckduckgo/content-scope-scripts](https://github.com/duckduckgo/content-scope-scripts)
- Version / tag: `26.3.0` (fingerprinting-hardware, fingerprinting-canvas, fingerprinting-audio, fingerprinting-battery, fingerprinting-temporary-storage modules; built from source with `scripts/patches/ddg-content-scope-scripts-26.3.0.patch`)
- Local path: `lino/Resources/WebScripts/ddg-content-scope-fingerprint.js`
- Build script: `scripts/update-privacy-scripts.sh` (entry: `scripts/privacy/lino-ddg-fingerprint-entry.js`)
- Use: anti-fingerprinting WebKit user script
- License: Apache-2.0

### mark.js

- Project: [julmot/mark.js](https://github.com/julmot/mark.js) ([markjs.io](https://markjs.io/))
- Version: `8.11.1`
- Local path: `lino/Resources/WebScripts/mark.js`
- Use: text highlighting helper bundled under `WebScripts`
- License: MIT
- Copyright: Julian Kühnel

### AdGuard Scriptlets

- Package: [`@adguard/scriptlets`](https://github.com/AdguardTeam/Scriptlets) `3.0.2`
- Local path: `lino/Resources/AdBlock/scriptlets.corelibs.json.gz`
- Update script: `scripts/update-adblock-baseline.py`
- Use: AdGuard scriptlet payloads for advanced cosmetic / anti-adblock rules
- License: GPL-3.0

### AdGuard ExtendedCss

- Package: [`@adguard/extended-css`](https://github.com/AdguardTeam/ExtendedCss) `2.3.0` (built from TypeScript source with `scripts/patches/adguard-extended-css-2.3.0.patch`)
- Local path: `lino/Resources/AdBlock/extended-css.min.js`
- Build script: `scripts/update-extended-css.sh`
- Use: extended CSS selectors for cosmetic filtering (`:contains`, `:upward`, `:remove-attr`, `:remove-class`, etc.)
- License: GPL-3.0 (per the bundled file header)

---

## Ad blocking filter lists

Baseline Safari-optimized lists are fetched from AdGuard’s filter CDN, packaged under `lino/Resources/AdBlock/`, and described by `baseline-manifest.json` (current snapshot: 2026-12-07). Update with `scripts/update-adblock-baseline.py`.

| Local asset | Upstream ID / URL | Title (as published upstream) | Role in Lino |
| --- | --- | --- | --- |
| `2_optimized.txt.gz` | [filters/2_optimized.txt](https://filters.adtidy.org/extension/safari/filters/2_optimized.txt) | AdGuard Base filter (Optimized) — EasyList + AdGuard English | Ads |
| `204_optimized.txt.gz` | [filters/204_optimized.txt](https://filters.adtidy.org/extension/safari/filters/204_optimized.txt) | Peter Lowe’s Blocklist (Optimized) | Ads |
| `3_optimized.txt.gz` | [filters/3_optimized.txt](https://filters.adtidy.org/extension/safari/filters/3_optimized.txt) | AdGuard Tracking Protection filter (Optimized) | Trackers & analytics |
| `118_optimized.txt.gz` | [filters/118_optimized.txt](https://filters.adtidy.org/extension/safari/filters/118_optimized.txt) | EasyPrivacy (Optimized) | Trackers & analytics |
| `224_optimized.txt.gz` | [filters/224_optimized.txt](https://filters.adtidy.org/extension/safari/filters/224_optimized.txt) | AdGuard Chinese filter (Optimized) — EasyList China + AdGuard Chinese | Chinese regional |
| `14_optimized.txt.gz` | [filters/14_optimized.txt](https://filters.adtidy.org/extension/safari/filters/14_optimized.txt) | AdGuard Annoyances filter (Optimized) | Annoyances / cookie banners |

Filter list licensing follows the upstream AdGuard / EasyList / community list terms (commonly GPL-3.0 and/or CC BY-SA 3.0, depending on the specific list). See each list header and the AdGuard / EasyList project documentation for authoritative terms.

Related upstream projects:

- [AdguardTeam/AdguardFilters](https://github.com/AdguardTeam/AdguardFilters)
- [easylist/easylist](https://github.com/easylist/easylist) (EasyList / EasyPrivacy / EasyList China components incorporated into AdGuard Safari-optimized lists)
- Peter Lowe’s Hosts / blocklist — [pgl.yoyo.org](https://pgl.yoyo.org/adservers/)

---

## Retained license text (no longer shipped as product code)

### SplitView

- Upstream project: [stevengharris/SplitView](https://github.com/stevengharris/SplitView)
- License: MIT
- Included license text: `Vendor/SplitView/LICENSE`
- Status: Lino’s window chrome now uses native AppKit `NSSplitView` / `NSSplitViewController`. The vendored SplitView **source is no longer part of the app**; only the upstream license text remains in-tree for historical attribution.

---

## First-party bundled scripts (not third-party)

These are Lino’s own resources and are listed here only to avoid confusion with vendored scripts in the same folders:

- `lino/Resources/WebScripts/agent-runtime.js` — Lino agent browser runtime
- Inline user scripts in `lino/Core/BrowserEngine/Scripts/LinoBrowserScripts.swift`

---

## Apple system frameworks

Lino links Apple-provided frameworks such as WebKit, AuthenticationServices, Network, LocalAuthentication, CoreBluetooth, Security, SwiftUI, AppKit, and SwiftData. Those remain subject to Apple’s applicable SDK / OS terms and are not reproduced here.

---

## How to refresh attributions

When adding or bumping a dependency:

1. Update the pin in `project.yml`, the relevant `scripts/*.sh` / `scripts/*.py`, or the bundled asset.
2. Add or revise the matching section in this file (project URL, version, local path, license) in the same commit, and bump "Last checked" at the top.
3. Keep license texts that must be redistributed (for example MIT notices) next to the vendored copy when required.
