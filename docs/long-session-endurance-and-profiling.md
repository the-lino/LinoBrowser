# Long-Session Endurance, Leak Guardrails & Live macOS Profiling

Load this when changing: window/tab/Space lifecycle, memory reclamation (`TabManager`, `BrowserPage`, `BrowserEngine`), persistence (`HistoryManager`, `DownloadManager`, SwiftData), caches (`FaviconService`, `AdBlockEngine`, `UserscriptStore`), proxy (`SingBoxManager`), or diagnosing stutters that appear after hours/days of daily browsing.

Companion docs:
- [architecture.md](architecture.md) — Repo layout and runtime architecture.
- [webkit-content-perf.md](webkit-content-perf.md) — WebKit content-process, AdBlock, isolation, and scroll invariants.
- [app-shell-perf.md](app-shell-perf.md) — App-shell, SwiftUI isolation, and Launcher/History/Favicon invariants.

---

## Hard Endurance & Anti-Leak Invariants

### 1. Closed Windows Release Their Entire Controller & Service Graph

- **SwiftData `@Model` trap:** Never write `@Transient weak var` directly on a `@Model` class — SwiftData's macro strips `weak`, creating a permanent `TabManager → ModelContext → Tab → TabManager` retain cycle. Keep `Tab.tabManager`, `historyManager`, `downloadManager`, and `openerTab` inside the non-`@Model` `TabWeakRefs` box (`Tab.swift`) and clear them in `TabManager.shutdown()`.
- `WindowServicesHost.unregisterHandlers()` calls `keyModifierListener.stop()`, `downloadManager.shutdown()`, and `tabManager.shutdown()`.
- `LauncherViewModel.detachDependencies()` runs on `LauncherView.onDisappear` and `URLBarInlineEditor.cleanupInlineLauncher()`.
- `BrowserShellViewController.teardownOnWindowClose` (and pane/slot teardown) cancels timers/Combine subscriptions, detaches all warm views (`pageHostView.detachAllWarmBackgroundViews()`), tears down `CornerSpandrelNSView` masks, flushes `layoutSubtreeIfNeeded()` after clearing `rootView` so SwiftUI runs `.onDisappear` synchronously, and clears `closingWindow.contentViewController = nil` inside `autoreleasepool` on the next runloop turn.
- **Trap:** Never assign `@Published orderedContainers = []` inside `TabManager.shutdown()` while `NSPageView` is tearing down (`NSPageController` index-out-of-range crash).
- **Guardrail test:** `BrowserPageHostViewTests.closingWindowReleasesTabManagerAndBreaksTabRetainCycle()`.

### 2. Three-State Tab Lifecycle, Bounded Network Grace & `.suspend` Demotion

- **Process pool defaults (`BrowserEngine.swift`):** `setProcessSwapsOnNavigation: true` (PSON), `setUsesWebProcessCache: false`, `setPrewarmsProcessesAutomatically: true`, `setSuspendsWebProcessesAggressivelyOnMemoryPressure: true`; `timeZoneProcessPools` LRU-capped at 6.
- **Three-state lifecycle (`BrowserPage`, `TabManager`):** Active → Deep Frozen (`_suspendPage:` + `setAllMediaPlaybackSuspended(true)` + `_clearBackForwardCache`, 0% CPU, guarded against `CRASH_IF_SUSPENDED` via `PageFreezeState` + 8 s watchdogs) → Pressure/Ceiling Discard gated by real macOS VM headroom (`host_statistics64`, `vm.swapusage`, `memorystatus_vm_pressure_level`).
- **Background `.suspend` demotion:** Detach and demote idle background tabs from `.throttle` → `.suspend` after **90 s** normally / **30 s** under `.warning` / **15 s** under `.critical`; restore `.throttle` on background popup tabs (`tab.isPopupTab`) after **5 min** idle.
- **Time-bounded active-network immunity:** Cap streaming/WebSocket/EventSource protection at **5 min** (normal) / **10 min** (pinned) routinely, tightened under pressure to **60 s / 120 s** for Deep Freeze and **2 min / 5 min** for eviction (permanent keep-alive uses `alwaysActiveDomains`). Reap GC'd realtime handles on `visibilitychange` via WeakRefs.
- **8 GB `.balanced` calibration:** `backgroundSoftBudgetBytes = 900 MiB`, `backgroundHardCeilingBytes = 1400 MiB`, `runawayTabFootprintBytes = 600 MiB`, `swapCriticalCeilingBytes = 4000 MiB`. Defer hot-swap config/userscript updates on frozen tabs until `resumePageIfNeeded()`, and never wake frozen tabs inside `FloatingTabSwitcher`.

### 3. Ora-Style Warm-Tab Stack & Scroll-Guard Budget

- `BrowserPageHostView` keeps a bounded MRU ring (`maxWarmAttachedViews = 4` on ≤8 GB RAM, `6` on ≥16 GB) of recent hidden tabs attached (`isHidden = true`, `receivesPointerEvents = false`) to avoid `viewDidMoveToWindow` `waitForDidUpdateActivityState` stalls across active working tabs.
- Always detach warm views via `BrowserPage.detachFromHostIfWarm()` before `.suspend` demotion, Deep Freeze, and `TabManager.purgeInMemoryCaches`, and via `BrowserPageHostView.detach(contentView:)` in `BrowserPage.teardown()` (never bare `webView.removeFromSuperview()`).
- On cold attaches, set `newContentView.isHidden = false` **before** `addSubview(newContentView)` and transfer first responder before hiding the previous view.
- Keep `__linoScrollGuard.collectScrolledContainers()` bounded at `MAX_NODES = 6000` / `MAX_SCAN_MS = 6`.

### 4. AdBlock, TrackerRadar, SQLite, Caches & Proxy Hygiene

- **AdBlock 24 h updates (`AdBlockEngine.swift`, `AdBlockFilterUpdater.swift`):** Compile deterministic `.sortedKeys` combined masks for active Space settings only (`activeMasks(from:fallbackMetadata:)`), keep existing caches readable during recompile, swap atomically, then prune stale per-bucket lists and >10 min orphaned `ContentRuleListXXXXXX` temp files off-main-thread. Gate `AdBlockScriptletRuntime` / `FilterEngine` prewarm strictly on `advancedBlocking == true`.
- **Single shared `sing-box` daemon (`SingBoxManager.swift`, `SingBoxConfigBuilder.swift`):** Route all proxied Spaces through one shared multi-inbound `sing-box` child process (`route.rules` matching `inbound -> outbound`), never spawn N daemons for N Spaces, never `usleep` on `@MainActor` when stopping (off-main-thread `SIGTERM` → `SIGKILL` escalation), and ignore transient virtual interfaces (`awdl*`, `llw*`, `anpi*`, `ap*`, `bridge*`) in `NWPathMonitor`.
- **SQLite & `WKWebsiteDataStore` bounds:**
  - `HistoryManager`: recurring **24 h** maintenance loop pruning >180-day `History` and >24 h `ACHANGE`/`ATRANSACTION` rows; `recentCacheByContainer` LRU-capped at 4 Spaces; SQLite fallback search gated on `trimmedText.count >= 3 && candidates.count < min(limit, 8)`.
  - `DownloadManager`: clear across the entire `Download` table and prune >500 non-active rows on startup.
  - Deleting a persistent Space calls `PrivacyService.purgeDeletedSpaceWebsiteData(for:)` (`releaseProfile` + `WKWebsiteDataStore.remove(forIdentifier:)`).
  - `TabManager.pruneStaleInteractionStates`: 6 h max age / 32 MB cap (2 h / 8 MB on `.critical`).
- **Subsystems:**
  - `WebExtensionManager`: attach `WKWebExtensionController` to page `WKWebView`s only when enabled extensions have page-interacting capabilities (popup-only extensions stay detached until clicked).
  - `UserscriptXHRService`: always invoke `WKScriptMessageHandlerWithReply` completion (including on `abort`/`teardown`) and pool `URLSession`s per Space/proxy key; `UserscriptStore` coalesces storage writes off `@MainActor` and flushes synchronously on `willTerminate`.
  - `AnimatedSVGImageGuard`: cap `inspectedSVGURLsForCurrentNav` (512), `__linoStaticSvgMap` (256), and `checkedCleanHosts` (256).
  - `MediaController`: throttle CORS/DRM PiP `takeSnapshot` fallback to `>= 2.0 s` and clear idle frames under memory pressure.
- **Test disk hygiene:** Unit tests must use `isPrivate: true` for `BrowserEngineProfile` unless explicitly testing persistence, in which case they must call `WKWebsiteDataStore.remove(forIdentifier:)` in `defer`.

---

## Live macOS Release Profiling Runbook (SIP-Off)

Always profile an **ad-hoc signed Release build** (Debug Swift/SwiftUI is 3–10× slower and distorts WebKit/IPC ratios).

### 1. Check On-Disk Endurance Health

```bash
sqlite3 -readonly "$HOME/Library/Application Support/Lino/LinoData.sqlite" \
  "SELECT 'History', count(*) FROM ZHISTORY UNION ALL SELECT 'ACHANGE', count(*) FROM ACHANGE UNION ALL SELECT 'Download', count(*) FROM ZDOWNLOAD UNION ALL SELECT 'Tab', count(*) FROM ZTAB;"
ls -1 "$HOME/Library/WebKit/com.linobrowser.app/WebsiteDataStore" | wc -l
ls -lh "$HOME/Library/WebKit/com.linobrowser.app/ContentRuleLists"
```

Red flags: `ACHANGE > 5,000`, duplicate/unmerged per-bucket AdBlock DFAs, or `WebsiteDataStore` count growing after deleting Spaces or running tests.

### 2. Sample Live Browsing & Real Trackpad Input

Drive real continuous `CGEvent` pixel scroll phases (never `window.scrollBy`) and sample `Lino`, active `WebContent`, and `WebKit.GPU` concurrently for 4 s at 1 ms:

```bash
/usr/bin/sample <LinoPID> 4 1 -file lino.sample.txt &
/usr/bin/sample <WebContentPID> 4 1 -file webcontent.sample.txt &
/usr/bin/sample <WebKitGPUPID> 4 1 -file gpu.sample.txt &
wait
```

Inspect for: `waitForDidUpdateActivityState` / `AG::Graph` / `sqlite3_step` on Lino main thread; `DFABytecodeInterpreter` / `Style::TreeResolver` / `MutationObserver` on WebContent; `CGPathApplyStrokedDashedPath` on WebKit.GPU.

### 3. Detect Window & Memory Leaks

Never rely on `/usr/bin/leaks` alone (RunLoop-rooted timers hide leaked `TabManager`s from `leaks`). Pair `footprint` with `/usr/bin/heap` across 3–5 `Cmd+N` → `Cmd+Shift+W` cycles and verify all 7 window-scoped classes return strictly `1 → 2 → 1`:

```bash
footprint --sort dirty <LinoPID> $(pgrep -f com.apple.WebKit)
/usr/bin/heap <LinoPID> | grep -E "   (BrowserShellViewController|WindowServicesHost|TabManager|DownloadManager|HistoryManager|LauncherViewModel|BrowserContentPaneViewController)  "
sysctl vm.swapusage
```

### 4. Inspect Unified WebKit & Hang Logs

```bash
/usr/bin/log show --last 5m --style compact \
  --predicate '(process == "Lino" OR subsystem CONTAINS "linobrowser" OR subsystem == "com.apple.WebKit" OR subsystem == "com.apple.hangtracer") AND (messageType >= 16 OR eventMessage CONTAINS[c] "activityStateDidChange" OR eventMessage CONTAINS[c] "ProcessSuspension" OR eventMessage CONTAINS[c] "hang")'
```

---

## Verified Endurance Baselines (Apple M1 8 GB Release)

- **Multi-window lifecycle (5 `Cmd+N` → `Cmd+Shift+W` cycles):** all 7 window-scoped classes `1 → 2 → 1` (`0` leaks), `phys_footprint` flat (`70 MB → 78 MB`).
- **8-tab + 210 s idle endurance:** T0 `73 MB` / T1 `1,017 MB` / T4 `624 MB` (`-48%` vs baseline), `Suspended` thrash logs `109 → 3` (`-97%`).
- **Multi-Space proxy (2 active proxied Spaces):** `sing-box` processes `2 → 1` (`20.0 MB` RSS shared vs `32.0 MB` split; scales `~29.8 MB` for 3 Spaces vs `~89 MB`).
