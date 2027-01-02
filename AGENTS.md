# Lino Browser — Repository Conventions & Agent Handbook

Lino Browser is a native macOS Swift + WebKit fingerprint browser. Follow this standard for every change so the repository stays clean, fast, and easy for both humans and coding agents to navigate.

---

## 1. Quick Routing (Read Only What You Touch)

| Area | Owning Doc |
| --- | --- |
| Repo layout, module map, vendored OSS build matrix | [docs/architecture.md](docs/architecture.md) |
| WebKit content perf, Speedometer, click/scroll, TrackerRadarKit + AdBlock, autofill, stealth isolation | [docs/webkit-content-perf.md](docs/webkit-content-perf.md) |
| App shell, launch, SwiftUI isolation, Sidebar/URLBar/Launcher, TabManager, History, L10n, Favicon | [docs/app-shell-perf.md](docs/app-shell-perf.md) |
| Multi-day endurance, window/memory leaks, SQLite/caches, single `sing-box` daemon, Release profiling | [docs/long-session-endurance-and-profiling.md](docs/long-session-endurance-and-profiling.md) |
| Release, unsigned ad-hoc packaging, entitlements, Sparkle 2 `.delta` auto-update | [docs/release-and-auto-update.md](docs/release-and-auto-update.md) |
| Documentation index & doc rules | [docs/README.md](docs/README.md) |

---

## 2. Repository Hygiene & Placement Rules

1. **Root stays minimal:** Only `AGENTS.md`, `README.md`, `README.zh-CN.md`, `LICENSE`, `THIRD_PARTY_NOTICES.md`, `project.yml`, and dotfiles (`.gitignore`, `.swiftlint.yml`, `.swiftformat`, `.env.example`). Never drop notes, logs, build artifacts, or scratch scripts at root.
2. **No website duplication in `main`:** Website source (`thelino.org`) lives exclusively on the `website` branch.
3. **Clean `assets/`:** Keep only images actively referenced by `README*`, `docs/`, or `scripts/make-dmg.sh`. Delete unreferenced icons/exports when replacing them.
4. **Generated files stay gitignored:** `Lino.xcodeproj` is generated from `project.yml` via `xcodegen`; never commit `.xcodeproj`, `DerivedData/`, `build/`, `rust/*/target/`, or signing keys (`*.pem`, `.env`).
5. **No dead code or legacy workarounds:** Delete unused helpers, obsolete tests, and unreferenced resources in the same commit that supersedes them.

---

## 3. Architecture & Coding Standards

- **Smallest complete change (Ponytail mode):** Solve the real root cause with the minimum new code. Reuse existing services, native macOS/WebKit APIs, or active open-source dependencies before building custom glue. No speculative abstractions, unrequested options, or drive-by refactors.
- **Open-source & build-from-source rule:** Prefer maintained OSS (`TrackerRadarKit`, `SafariConverterLib`, `duckduckgo/content-scope-scripts`, `duckduckgo-autofill`, `@adguard/extended-css`, `sing-box`, `Sparkle`). All vendored JS bundles must be built reproducibly from pinned upstream tags via `scripts/update-*.sh` + `scripts/patches/*.patch` — **never** add Swift runtime string-patching hacks over minified JS. Update `THIRD_PARTY_NOTICES.md` whenever adding/upgrading a dependency.
- **AppKit shell + isolated SwiftUI chrome:** AppKit owns window layout, hit-testing, `WKWebView` hosting, and drag-and-drop. SwiftUI views use `sizingOptions = []`, narrow publishers, and zero unrequested visual changes or AI-slop styling.
- **Modular extensions for large coordinators:** Split distinct responsibilities into focused extension files (e.g., `BrowserPage+WebKitPolicies.swift`, `BrowserPage+AnimatedSVG.swift`) rather than growing monolithic files.
- **SwiftData `@Model` rule:** Never declare `@Transient weak var` directly on a `@Model` class (the macro strips `weak`); wrap weak references in a plain non-`@Model` box (`TabWeakRefs`).
- **Comments:** Comment *why*, not *what*, in one line. Document known shortcuts as `// shortcut: <limit>, <when to upgrade>`.

---

## 4. Critical Engineering Guardrails

- **Measure on Release, never fake scores:** Profile on an ad-hoc signed Release build with real input (`sample`, `footprint`, `/usr/bin/heap`, `CGEvent` trackpad scroll) before optimizing. Report honest before/after numbers; never degrade UI or features to chase benchmarks.
- **Dual-check sensitive regressions:**
  - Privacy / anti-fingerprinting edits must verify **both** fingerprint detection suites (**CreepJS** WebGL/Canvas 2d/Audio/Timezone/Intl green, **PixelScan** Browser/Location/Fingerprint/Bot green, **BrowserScan** 100%) **and** real Cloudflare Turnstile pass-through, with zero Speedometer 3.1 regression (`~35–36` on M1 8 GB, within ~1–2% of stock Safari).
  - Overlay / hit-test edits must verify native trackpad link clicks and Finder-to-page file drag-and-drop (including after fullscreen toggle).
- **Live-app & user-data safety:** Never kill or restart the user's active `Lino.app` without consent, and always back up `~/Library/Application Support/Lino/LinoData.sqlite*` before destructive or clean-profile tests.
- **Copy & visuals:** Write all user-facing copy (UI labels, Settings subtitles, README, release notes) in plain, restrained human language:
  - **Use domain shorthand, don't unpack encyclopedia entries:** Say the familiar term directly (e.g. "指纹浏览器") instead of expanding it into a manual-style feature list.
  - **Don't over-prove; leave whitespace:** Say only what the user needs right here. Never cram implementation details or every selling point into one sentence.
  - **Ban AI summary templates:** Avoid `"Concept — explanation (Term A, Term B, Term C, Term D)"`, parenthetical lists of 3+ proper nouns, and redundant subtitles that repeat the rows below.
  - Redact private screenshot areas with solid black bars (never blur/mosaic).

---

## 5. Testing Standards

- **Build & run commands** (scheme is lowercase `lino`, test target is `linoTests`):
  ```bash
  xcodegen generate   # required whenever files or project.yml change
  xcodebuild build-for-testing -project Lino.xcodeproj -scheme lino -destination 'platform=macOS' -skipPackagePluginValidation -quiet
  xcodebuild test-without-building -project Lino.xcodeproj -scheme lino -destination 'platform=macOS' -only-testing:linoTests/<TestSuite> -quiet
  ```
- **Invariant tests, not Debug timing-print benchmarks:** Unit tests assert deterministic invariants (zero broadcasts, bounded caches, native SPI availability, script hygiene, privacy/proxy behavior). Do **not** add multi-hundred-line Debug wall-clock timing loops or verbose `print()` benchmark tables to `linoTests/`; run real benchmarks on Release builds in a scratch folder outside the repo.
- **Zero persistent `WKWebsiteDataStore` disk leaks:** Always pass `isPrivate: true` when creating `BrowserEngineProfile` in tests. If a test explicitly tests persistent storage (`isPrivate: false`), clean up via `defer { WKWebsiteDataStore.remove(forIdentifier: spaceID) { _ in } }`.
- **Colocate by feature:** Add new tests to the matching `<Feature>Tests.swift` file (do not pile unrelated tests into `linoTests.swift`). Prefer Swift Testing (`@Test`, `#expect`) for new test files.

---

## 6. Documentation & Commit Conventions

- **Docs:** Follow [docs/README.md](docs/README.md) — single owner per topic, cross-link instead of duplicating, update in the same commit as code changes.
- **Commits:** Use Conventional Commits (`feat(scope):`, `fix(scope):`, `perf(scope):`, `refactor(scope):`, `docs:`, `chore(scope):`) in clean, buildable logical batches. Never commit/push unless asked.
- **Final reply:** Keep replies concise, include clickable `file://` links for referenced files, and end with 1–2 lines noting anything skipped/unchecked and any risk the user should know.
