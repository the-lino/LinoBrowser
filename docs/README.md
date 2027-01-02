# Documentation Index & Rules

## Index

| Document | Scope | When to read |
| --- | --- | --- |
| [AGENTS.md](../AGENTS.md) | **Unified repository standard**: layout, open-source-first rules, coding/testing/doc/commit conventions, invariant routing | Before any task in this repo |
| [architecture.md](architecture.md) | Module map, AppKit/SwiftUI/WebKit layers, Space isolation, proxy daemon, vendored OSS scripts | Navigating the codebase or adding/refactoring modules |
| [webkit-content-perf.md](webkit-content-perf.md) | WebKit content process, click/scroll path, TrackerRadarKit + AdBlock, autofill, stealth isolation, multi-tab memory | Changing `BrowserEngine`/`BrowserPage`, `LinoBrowserScripts`, AdBlock, autofill, isolation scripts, or tab memory |
| [app-shell-perf.md](app-shell-perf.md) | Main-process launch, SwiftUI isolation, Sidebar/URLBar/Launcher, `TabManager`, `HistoryManager`, `L10n`/`Theme`/Favicon | Changing app startup, shell view controllers, SwiftUI chrome, tab/history/launcher hot paths |
| [long-session-endurance-and-profiling.md](long-session-endurance-and-profiling.md) | Multi-day endurance guardrails, leak prevention, bounded caches/SQLite, and macOS Release profiling runbook | Changing window/tab/Space lifecycles, caches, persistence, `SingBoxManager`, or diagnosing lag/memory growth |
| [release-and-auto-update.md](release-and-auto-update.md) | Unsigned ad-hoc Release packaging, Sparkle 2 `.delta` updates, EdDSA keys, CI workflow | Changing `project.yml` versions, signing, entitlements, Sparkle, or release scripts |
| [benchmarks/browser-benchmark/README.md](benchmarks/browser-benchmark/README.md) | `lino-agent` automation benchmark data and independent verification scripts | Reproducing or updating agent benchmark figures |
| [release-notes/](release-notes/) | Sparkle in-app update notes (`v<version>.en.html`, `v<version>.zh-Hans.html`) | Cutting a release |
| [README.md](../README.md) / [README.zh-CN.md](../README.zh-CN.md) | User-facing overview, installation, and quick start | Updating user-facing product info |
| [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) | Third-party open-source attributions & licenses | Adding or upgrading any dependency |

> Website source (`thelino.org`, Astro 5 on Cloudflare Pages) lives exclusively on the standalone `website` branch — never duplicate website source into `main`.

## Documentation Rules

1. **Placement**: Root holds only `AGENTS.md`, `README.md`, `README.zh-CN.md`, `LICENSE`, and `THIRD_PARTY_NOTICES.md`. All engineering docs live in `docs/` with `kebab-case.md` filenames.
2. **Single owner per topic**: Never copy-paste the same invariant paragraph into multiple docs; keep it in its owning doc and cross-link from others. Update existing docs before creating new ones, and register any new doc in the index above.
3. **Record only what code cannot show**: Invariants, trade-offs, traps, runbooks, and verified Release baselines. Never commit scratch notes, session logs, or speculative benchmarks.
4. **Update in the same commit**: Changing behavior described by a doc requires updating that doc in the same commit. Delete obsolete sections outright instead of leaving "deprecated" blocks.
5. **Bilingual scope**: Only user-facing `README*` and `docs/release-notes/*` maintain EN + ZH pairs (kept in sync). Engineering docs are single-language.
6. **Release notes naming**: `docs/release-notes/v<MARKETING_VERSION>.<lang>.html` (`en`, `zh-Hans`); CI injects them into `appcast*.xml` automatically.
