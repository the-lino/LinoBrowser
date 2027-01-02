# Long-Session Endurance, Anti-Regression Guardrails & Live macOS Profiling

Load this when changing: window/tab/Space lifecycle, memory reclamation (`TabManager`, `BrowserPage`, `BrowserEngine`), persistence (`HistoryManager`, `DownloadManager`, SwiftData), caches (`FaviconService`, `AdBlockEngine`, `UserscriptStore`), proxy (`SingBoxManager`), or diagnosing stutters that appear after hours/days of daily browsing.

Companion docs:
- [webkit-content-perf.md](webkit-content-perf.md) — WebKit content process, scrolling, clicking, AdBlock, autofill, and multi-tab memory invariants.
- [app-shell-perf.md](app-shell-perf.md) — App-shell, SwiftUI isolation, launch, Launcher/history search, and favicon decoding invariants.

---

## Why browsers feel smooth on day 1 and stutter by day 3

Fresh-launch micro-benchmarks miss cumulative decay. On 8 GB Apple Silicon Macs (where macOS routinely runs with 3–5 GB of encrypted swap), small leaks and unbounded structures compound across hours and days until routine scrolling, typing, and tab switches trigger swap thrashing, full-table SQLite scans, or multi-hundred-millisecond IPC stalls.

Every invariant below guards a failure mode proven either by live macOS profiling (`sample`, `footprint`, `/usr/bin/log`) or full-codebase lifecycle analysis.

---

## Hard Endurance & Anti-Stutter Invariants

### 1. Closed browser windows must release their entire controller & service graph

- **Failure mode:** Strong references from `Tab` → `TabManager`/`HistoryManager`/`DownloadManager` combined with `WindowFactory.makeMainWindow` setting `isReleasedWhenClosed = false` permanently retained closed windows, their `BrowserShellViewController`, their SwiftUI `NSHostingController` trees, their `HistoryStoreActor` RAM caches, and `TabManager`'s 60 s `cleanupTimer` on `RunLoop.main` (~7–10 MB + 1 redundant cleanup pass/min leaked per closed window).
- **Invariants:**
  - Keep `Tab.tabManager`, `Tab.historyManager`, `Tab.downloadManager`, and `Tab.openerTab` genuinely `weak` via the non-`@Model` `TabWeakRefs` box (`Tab.swift`), and clear them in `TabManager.shutdown()`.
  - **SwiftData `@Model` trap:** Never write `@Transient weak var` directly on a `@Model` class — SwiftData's `@Model` macro expansion silently strips `weak` from generated stored properties, reintroducing a `TabManager → ModelContext → Tab → TabManager` retain cycle! Always store weak refs inside a plain non-`@Model` reference box.
  - `WindowServicesHost.unregisterHandlers()` (`LinoRoot.swift`) must call `keyModifierListener.stop()`, `downloadManager.shutdown()`, and `tabManager.shutdown()`.
  - `LauncherViewModel.detachDependencies()` (`LauncherViewModel.swift`) must run from `LauncherView.onDisappear` and `URLBarInlineEditor.cleanupInlineLauncher()` so `@StateObject` launcher view models never retain `TabManager`, `HistoryManager`, or `DownloadManager` after disappearing.
  - `BrowserShellViewController.teardownOnWindowClose` (`BrowserShellViewController.swift`), `BrowserContentPaneViewController.teardownOnWindowClose`, and `BrowserPaneSlot.teardownOnWindowClose` must cancel timers/work items/Combine subscriptions, detach all warm background views (`pageHostView.detachAllWarmBackgroundViews()`), tear down `CornerSpandrelNSView` masks/shadow paths, remove window/drag observers, flush `layoutSubtreeIfNeeded()` after setting `rootView = AnyView(EmptyView())` so SwiftUI runs `.onDisappear` and `NSPageView.dismantleNSViewController` synchronously on closed windows, and clear `closingWindow.contentViewController = nil` inside `autoreleasepool` on the next runloop turn after `NSWindow.willCloseNotification` (only when `!closingWindow.isVisible`).
  - **Trap:** Never assign `@Published orderedContainers = []` inside `TabManager.shutdown()` while a closing window's `NSPageView` is still tearing down — doing so raises `NSPageController setSelectedIndex: index out of range`.
- **Guardrail test:** `BrowserPageHostViewTests.closingWindowReleasesTabManagerAndBreaksTabRetainCycle()`.

### 2. Network-activity immunity must be time-bounded and background scheduling must demote to `.suspend`

- **Failure mode:** Keeping `inactiveSchedulingPolicy = .throttle` indefinitely + 15–30 min `hasActiveRealtimeConnections` / `hasNetworkRequestsInProgress` immunity lets idle presence sockets (Gemini, Flow, Slack, Discord, Notion, X, ChatGPT) and HTTP long-pollers (Discourse/`linux.do` MessageBus, Gmail) burn 10–15% background CPU and hold 1–1.6 GB processes un-frozen and un-evictable for 15–30 min — even during `.warning`/`.critical` OS memory pressure on 8 GB Macs with multi-pane SplitView.
- **Invariants:**
  - Demote detached idle background tabs (including same-origin sibling tabs) from `.throttle` → `.suspend` via `TabManager.demoteIdleBackgroundScheduling` (`>= 90 s` idle normally, `>= 30 s` under pressure, `>= 15 s` under critical), restoring `.throttle` immediately on `setHidden(false)` / `resumePageIfNeeded()` (`BrowserPage.swift`, `TabManager.swift`). Popup openers with `isBackgroundSuspensionDisabled == true` stay `.none`.
  - Keep `TabManager.isProtectedByActiveNetwork(_:idle:includeRealtime:underPressure:)` capped at **5 min** (normal) / **10 min** (pinned) routinely, and under `.warning`/`.critical` pressure tighten it to **60 s / 120 s** for non-destructive Deep Freeze and **2 min / 5 min** for eviction (`TabManager.swift`). Users wanting permanent keep-alive use `alwaysActiveDomains`.
  - Keep the `document.hidden && lastActive` `visibilitychange` WeakRef reap in `LinoBrowserScripts.swift` so GC'd `WebSocket`/`EventSource` instances that never fired `close` cannot pin `hasActiveRealtimeConnections = true`.
  - Calibrate 8 GB `.balanced` memory policy (`backgroundSoftBudgetBytes = 900 MiB`, `backgroundHardCeilingBytes = 1400 MiB`, `runawayTabFootprintBytes = 600 MiB`, `softBudgetMinIdleSeconds = 3 min`, `pinnedFreezeIdleSeconds = 8 min`, `swapCriticalCeilingBytes = 4000 MiB`) so 2–3 visible SplitView panes fit in physical RAM without 4.8 GB swap thrashing; escalate `SystemMemorySnapshot.pressureState` to `.critical` on severe swap + tight RAM; do not early-return from `.warning` after 1 runaway tab when `totalBackgroundBytes > budget`; reclaim heavy (`>= 250 MiB` on 8 GB) idle tabs past the 4-tab lightweight floor under `.critical` pressure; clear `TabSwitcherSnapshotCache` + idle `MediaController.videoFrameStore` frames and run `URLCache.shared.removeAllCachedResponses()` off `@MainActor` in `purgeInMemoryCaches`.
  - Restore `inactiveSchedulingPolicy = .throttle` on background popup tabs (`tab.isPopupTab`) after **5 min** idle (`TabManager.runPeriodicCleanup`) so `window.open` pages do not stay permanently at `.none`.
  - Defer hot-swap `applyUpdatedConfiguration` and `.userscriptsDidChange` mutations on deep-frozen tabs until `resumePageIfNeeded()` (`BrowserPage.swift`), clear `pendingInteractionState` on `BrowserPage.reload()` before ready, and never wake frozen tabs inside `FloatingTabSwitcher.preloadSnapshots`.
- **Guardrail tests:** `idleBackgroundSchedulingDemotesToSuspendAndRestoresOnVisible()`, `warningMemoryPressureReclaimsMultipleHeavyTabsPastRunawayToMeet8GBBudget()`, `reloadBeforeReadyClearsPendingInteractionStateAndEnqueuesReload()`.

### 3. Ora-style warm-tab stack, single-transition cold attach & time-budgeted scroll guard

- **Failure mode:** Calling `removeFromSuperview()` / `addSubview(newContentView)` on every tab switch triggers `WKWebView.viewDidMoveToWindow()` → synchronous `waitForDidUpdateActivityState` main-thread stalls (~280–400 ms under rapid switching) and forces SPAs to collapse inner scroll containers, requiring `__linoScrollGuard` to walk up to 6,000 DOM nodes reading layout-forcing `.scrollTop`/`.scrollLeft`.
- **Invariants:**
  - Keep a bounded MRU warm ring (`BrowserPageHostView.maxWarmAttachedViews = 4` on ≤8 GB RAM, `6` on ≥16 GB, set in `BrowserPaneSlot.swift`) of recently used hidden tabs attached (`isHidden = true`, `receivesPointerEvents = false` on `LinoWKWebView` following `the-ora/browser` `BrowserWebView`) so switching across 5–7 active working tabs performs 0 `removeFromSuperview()`/`addSubview()` transitions and preserves inner SPA scroll containers natively.
  - Detach warm-hidden views via `BrowserPage.detachFromHostIfWarm()` before `.suspend` demotion (`demoteBackgroundSchedulingIfEligible`), Deep Freeze (`freezePageIfEligible`), and OS memory pressure (`TabManager.purgeInMemoryCaches` for all non-visible live tabs), and always detach via `BrowserPageHostView.detach(contentView:)` inside `BrowserPage.teardown()` (never bare `webView.removeFromSuperview()`) so closed warm tabs never remain retained in `warmMRUViews`; call `pageHostView.detachAllWarmBackgroundViews()` in `BrowserPaneSlot.teardownOnWindowClose()`.
  - On cold attaches, set `newContentView.isHidden = false` **before** `addSubview(newContentView)` in `BrowserPageHostView.host(contentView:)`, and transfer first responder directly from `previousContentView` to `newContentView` **before** hiding `previousContentView` (skipping eager `previousTab.browserPage?.setHidden(true)` in `TabManager.activateTab` while hosted in `BrowserPageHostView`) to avoid an intermediate nil-responder IME deactivate stall (`BrowserPageView.swift`, `TabManager.swift`).
  - Keep `__linoScrollGuard.collectScrolledContainers()` capped at `MAX_NODES = 6000` and `MAX_SCAN_MS = 6`, skipping empty/leaf tags and re-checking previously captured containers in O(k) first (`LinoBrowserScripts.swift`).
- **Guardrail tests:** `warmTabStackKeepsRecentViewsAttachedWithoutReparentingAndIsolatesPointerEvents()`, `paneCardKeepsMasksToBoundsDisabledOverWebViewWithNonInteractiveCornerSpandrels()`, `hostSetsVisibleBeforeAddSubviewSoViewDidMoveToWindowSeesSingleVisibleState()`, `scrollGuardAndNetworkActivityScriptsIncludeTimeBudgetAndHiddenWeakRefReap()`, `scrollGuardRestoresCollapsedInnerAndShadowContainersAcrossTabDetachAndClearsOnPushState()`.

### 4. AdBlock 24h auto-updates must preserve merged single-DFA rule lists & sweep stale/orphan binaries

- **Failure mode:** `AdBlockFilterUpdater.performUpdate` clears `maskHashes`; previously `AdBlockEngine.updateFilters` cleared `cachedRuleLists` before compiling and rebuilt stale historical `maskHashes` keys with non-deterministic JSON key order, causing concurrent tab loads to race with duplicate main-thread `WKContentRuleListStore.compileContentRuleList` stalls and mapping both unused and duplicate DFAs into RAM, while `pruneStaleRuleLists` retained unused per-bucket lists alongside combined masks and never removed orphaned `ContentRuleListXXXXXX` `mkstemp` files left by interrupted compiles (~320 MB disk bloat).
- **Invariants:**
  - Resolve `updateFilters` targets from `SettingsStore.shared.configuredSpacePrivacySettings()` (`AdBlockEngine.activeMasks(from:fallbackMetadata:)`), serialize optimized Safari rules with `.sortedKeys` in `AdBlockFilterUpdater.optimizeSafariRulesJSON` so hashes stay deterministic, keep existing `cachedRuleLists` / `cachedRuleListsByMask` readable while recompiling, atomically swap the cache once compiled, and then prune stale lists (`AdBlockEngine.swift`, `AdBlockFilterUpdater.swift`).
  - Call `pruneStaleRuleLists` from `prewarm(for:)` as well as `prewarm(masks:)` / `updateFilters`, retain per-bucket lists only for buckets not covered by any compiled mask in `metadata.maskHashes`, and sweep aged (>10 min) 6-char `ContentRuleListXXXXXX` WebKit temp files off-main-thread (`AdBlockEngine.cleanupOrphanedContentRuleListTempFiles`).
  - Only prewarm masks configured by the user's current Spaces (`SettingsStore.configuredSpacePrivacySettings()` → `AdBlockEngine.prewarm(for:)`) and gate `AdBlockScriptletRuntime` / `WebExtension` FilterEngine prewarming strictly on `advancedBlocking == true` so unused historical DFAs and disabled advanced engines do not consume RAM/mmap on 8 GB Macs.
- **Guardrail tests:** `AdBlockEngineTests.testPruneStaleRuleListsRemovesRedundantPerBucketListsAndOrphanTempFiles()`, `AdBlockEngineTests.testPrewarmSkipsAdvancedFilterEngineWhenAdvancedBlockingDisabled()`, `AdBlockEngineTests.testOptimizeSafariRulesJSONIsDeterministicAndActiveMasksSkipsStaleMetadata()`.

### 5. Bounded SQLite (`History`, `ACHANGE`, `Download`), `WKWebsiteDataStore`, `FaviconService`, and `savedInteractionState`

- **Failure modes:**
  - `HistoryManager.maintenanceTask` previously ran once 10 s after launch and never again across multi-day uptime; once a Space exceeded 5,000 history rows, every keystroke matching `< 50` rows in RAM triggered a full-table `localizedStandardContains` SQLite scan on the serial `HistoryStoreActor`.
  - `DownloadManager` flushed the shared main `ModelContext` every 2 s during active downloads and only deleted the latest 50 rows on clear.
  - Deleted persistent Spaces left `BrowserEngineProfile` pinned in `profileCache` and leaked `WKWebsiteDataStore` UUID directories on disk.
  - `FaviconService.cache.setObject` omitted `cost:` (disabling the 32 MB `totalCostLimit`), `Caches/Favicons/` had no file cap, and failed >24 h stale refreshes retried 2× `stat()` + full HTML fetches on every SPA route tick.
  - `Tab.savedInteractionState` blobs (up to 2 MB each) only aged out on `.critical` OS memory pressure.
- **Invariants:**
  - `HistoryManager` runs a **recurring 24 h** background maintenance loop pruning >180-day `History` rows and >24 h `DefaultHistoryTransaction` (`ACHANGE`/`ATRANSACTION`) rows; `HistoryStoreActor.recentCacheByContainer` is LRU-capped at 4 Spaces; SQLite fallback search only fires when `trimmedText.count >= 3 && candidates.count < min(limit, 8)` (`HistoryManager.swift`).
  - `DownloadManager` keeps progress updates in memory until terminal state, clears across the entire `Download` table, and prunes overflow non-active rows beyond 500 on startup (`DownloadManager.swift`).
  - Deleting a Space calls `PrivacyService.purgeDeletedSpaceWebsiteData(for:)` (`BrowserEngine.releaseProfile` + `WKWebsiteDataStore.remove(forIdentifier:)`); `BrowserEngine.timeZoneProcessPools` is LRU-capped at 6 (`BrowserEngine.swift`, `PrivacyService.swift`, `TabManager.swift`).
  - `FaviconService` passes pixel byte `cost:` to `NSCache`, caps `savedFaviconModifiedAt` at 1024 entries everywhere, prunes `Caches/Favicons/` off-main-thread when `> 1500` files (down to 1200), and enforces a 30 min cooldown (`staleRefreshRetryAfter`) after failed stale refreshes (`FaviconService.swift`, `Tab.swift`).
  - `TabManager.pruneStaleInteractionStates` runs during periodic cleanup (6 h max age, 32 MB aggregate cap; tightened to 2 h / 8 MB under `.critical` pressure).
  - **Test hygiene trap:** Unit tests creating `BrowserEngineProfile(identifier: UUID(), isPrivate: false)` create persistent UUID folders in `~/Library/WebKit/com.linobrowser.app/WebsiteDataStore/`. Prefer `isPrivate: true` in tests or clean up with `WKWebsiteDataStore.remove(forIdentifier:)`.
- **Guardrail tests:** `periodicInteractionStatePruningAgesOldAndCapsAggregateBytes()`, `releaseProfileEvictsPersistentSpaceProfileFromCache()`, `downloadManagerClearCompletedDeletesAllDatabaseRowsBeyondRecent50()`.

### 6. WebExtensions, StyleGuard, Userscripts, Proxy, SplitView, Media, Autofill & Agent hot-path hygiene

- **WebExtensions per-subresource IPC hygiene (`WebExtensionStore.swift`, `WebExtensionManager.swift`):** Only attach `WKWebExtensionController` to page `WKWebView`s when the Space has an enabled extension with page-interacting capabilities (`content_scripts`, `background`, `host_permissions`, `commands`, `declarative_net_request`, `tabs`/`webRequest`/`scripting`/etc.). Standalone popup-only extensions skip per-tab `WKWebExtensionController` attachment (eliminating `NetworkProcessProxy::resourceLoadDidCompleteWithError` → `WebExtensionController` main-thread IPC storms on every subresource load) while still initializing lazily via `controller(for:)` on toolbar popup/options open. Cache live tabs in `LinoExtensionWindow.tabs(for:)` to avoid per-subresource array allocations. Test: `WebExtensionsTests.popupOnlyExtensionSkipsPageWebViewControllerAttachment()`.
- **Time-budgeted & lazy `__linoStyleGuard` (`LinoBrowserScripts.swift`):** Cache `domLargeEnough` (`>= 2,500` nodes) once true for 5 s, install `head.appendChild`/`insertBefore`/`append` hooks **lazily** (`installInsertHooksIfNeeded`) only after the first component `<style>` is parked, bound `MAX_PARKED = 12`, `MAX_CSS_LEN = 16384`, `MAX_RULES = 40`, enforce `MAX_CHECK_MS = 8`, short-circuit top-level `#id`/`.class` selectors via `getElementById`/`getElementsByClassName` before `document.querySelector`, and memoize rejected `<style>` elements in a `WeakSet`.
- **On-demand `_WKResourceLoadDelegate` (`AnimatedSVGImageGuard.swift`, `BrowserPage.swift`):** Keep `_setResourceLoadDelegate:` detached (`nil`) on plain websites to eliminate per-subresource `NetworkProcess → UIProcess` IPC (+51% app-process CPU on subresource-heavy loads), attaching it only for hosts that previously served `image/svg+xml` (persisted in `UserDefaults` for non-private hosts, FIFO cap 32, so Discourse hosts attach at `didCommit` across launches) or whose one-shot `didFinish` `pageProbeScript` detects Discourse / `.svg` / avatar `<img>` candidates (up to `256` imgs / `120` URLs with `HEAD` non-SVG fast-reject). Use zero-allocation UTF-8 byte scanning in `isHeavyAnimatedSVG(_:)` and defer `flushStaticSVGReplacementsNow()` via `performWhenNotScrolling`. Tests: `resourceLoadDelegateStaysDetachedOnPlainPagesAndPrivacyAvoidsSyncWindowFrameIPC()`, `animatedSVGImageGuardByteScannerAndProbeHandleLargeDiscoursePages()`.
- **Native `LinoWKWebView` Finder file-drop & hidden idle `FileDropOverlayView` (`BrowserPage.swift`, `BrowserShellViewController.swift`):** Register unioned file drag types and handle `draggingEntered`/`draggingUpdated`/`prepareForDragOperation` directly on `LinoWKWebView` while keeping `fileDropOverlayView.isHidden = true` when idle so no permanent transparent `CALayer` sits above `WKWebView` during scrolling.
- **Source-built vendored open-source scripts (`Package.resolved`, `scripts/update-*.sh`, `scripts/patches/*.patch`):** Keep `AdguardTeam/SafariConverterLib` (`4.3.4`), `@adguard/scriptlets` (`3.0.2`), `@adguard/extended-css` (`2.3.0`, built from TypeScript source with zero Swift minified-var string patching), `duckduckgo/duckduckgo-autofill` (`19.4.0`, built from source with zero Swift runtime string patching and `getComputedStyle` skipped on `pointerdown`), and `duckduckgo/content-scope-scripts` (`26.3.0`).
- **Zero sync `GetWindowFrame` IPC, bounded offscreen canvas GPU pool & compacted Space environment script (`BrowserPrivacyService.swift`, `ddg-content-scope-fingerprint.js`, `BrowserEnvironmentScriptBuilder.swift`):** Use `window.innerWidth`/`innerHeight` (never `outerWidth`/`outerHeight`) in `Screen.prototype` getters; cap `ddg-content-scope-fingerprint.js`'s `fingerprinting-canvas` offscreen clone cache at 4 FIFO entries + `262,144 px` area ceiling and zero `offScreenCanvas.width = 0; height = 0` on `clearCache`, `visibilitychange` (`document.hidden`), and `pagehide` so long-lived canvas-heavy apps never pin `WebKit.GPU` surfaces; compact `BrowserEnvironmentScriptBuilder` once per cached Space profile (`compactJavaScriptSource`) while zeroing all temporary canvas clones on every path and caching `fontFamily` sanitization in a bounded 64-entry `Map`.
- **Shadow-matched unclipped card corners (`BrowserPaneSlot.swift`):** Keep `cardClipView.layer.masksToBounds = false` over `WKWebView` with 4 tiny `CornerSpandrelNSView`s mirroring the 3-layer stack (`effectView` → `overlayView` tint → `shadowLayer` matching `CardShadowNSView`), clearing `shadowPath`/`maskLayer.path` on `radius == 0` (fullscreen) and detaching `layer.mask` on `teardownOnWindowClose()`.
- **Compact `HistoryMatch` URLs (`HistoryManager.swift`):** Store `faviconURLString` / `faviconLocalFilePath` as `String`/`String?` on `HistoryMatch` and compute `faviconURL`/`faviconLocalFile` lazily on displayed Launcher items, cutting cached `_SwiftURL`/`URLParseInfo` heap objects by ~65%.
- `UserscriptXHRService` must **always** invoke its `WKScriptMessageHandlerWithReply` completion (including on `abort`/`cancelAll`) and reuse its bounded `URLSession` pool (`UserscriptXHRService.swift`). Test: `userscriptXHRAbortAlwaysInvokesReplyHandler()`.
- `UserscriptStore.persistStorage` coalesces disk writes off `@MainActor` (synchronously flushing on `NSApplication.willTerminateNotification`, draining `storageWriteQueue` before flush/`deleteScript`/`purgeSpace`) and scopes `storageRevision` per `(spaceID, scriptID)` (`UserscriptStore.swift`, `UserscriptRuntimeBuilder.swift`).
- `SingBoxManager` must never busy-sleep (`usleep`) on the main thread in `stopInstance` (escalating to `SIGKILL` after the 250 ms off-main-thread `SIGTERM` wait so orphan `sing-box` processes never linger), must ignore transient virtual/peer-to-peer interfaces (`awdl*`, `llw*`, `anpi*`, `ap*`, `bridge*`) in `NWPathMonitor`, and must refresh cached proxy inputs when `runningPortIfMatching` matches by config fingerprint (`SingBoxManager.swift`).
- `SplitViewStore.groupsBySpace` stays non-`@Published` so 60–120 Hz divider drags emit 0 SwiftUI broadcasts (structural subscribers observe `$revision`). Test: `splitViewLiveDragEmitsZeroObjectWillChangeBroadcasts()`.
- `AnimatedSVGImageGuard` caps `inspectedSVGURLsForCurrentNav` (512) and `__linoStaticSvgMap` (256), and uses idle-scheduled (`requestIdleCallback` / 80-node) chunked observer flushing.
- `DuckDuckGoAutofillScriptBuilder` loader caches rejected non-login inputs in a `WeakSet` across `pointerdown`/`focusin`/`input`.
- `BrowserPrivacyService` (`ddg-content-scope-fingerprint.js` 4-canvas FIFO + `document.hidden`/`pagehide` clear) & `BrowserEnvironmentScriptBuilder` zero temporary canvas clone dimensions (`width = 0; height = 0`) after `toDataURL`/`toBlob`/`OffscreenCanvas.convertToBlob` to release `WebKit.GPU` surfaces immediately.
- `MediaController` throttles CORS/DRM `WKWebView.takeSnapshot` PiP fallback to `>= 2.0 s` intervals, cleans up timestamps in `stopVideoCapture`, and releases idle PiP frame bitmaps in `clearIdleVideoFrames()` under memory pressure.
- `BrowserPaneSlot` unmounts `AgentCursorOverlay` (`AnyView(EmptyView())`) when hidden; `AgentSessionStore` reads `tabManager.containersForRead` instead of calling synchronous `fetchContainers()` per RPC.

---

## Pre-Merge Verification Checklist

Run these before landing any change touching WebKit, tabs, spaces, persistence, AdBlock, userscripts, proxy, or main shell:

```bash
xcodebuild build-for-testing -project Lino.xcodeproj -scheme lino -destination 'platform=macOS' -skipPackagePluginValidation -quiet

for s in BrowserPageHostViewTests LinoTests AdBlockEngineTests NavigationRecoveryTests UserscriptEngineTests ProxyEnhancementsTests SplitViewStoreTests ExternalNavigationAndDefaultBrowserTests AgentInterfaceTests LocalizationTests LauncherAutocompleteTests LauncherBookmarksAndPinyinTests; do
  xcodebuild test-without-building -project Lino.xcodeproj -scheme lino -destination 'platform=macOS' -only-testing:linoTests/$s -quiet
done
```

> [!NOTE]
> `mainWindowEnablesMouseMovedWithoutRootHostingWrapperAndRoutesClicks` and `measureLiveScrollSmoothnessAndCompositingBaseline` send synthetic AppKit mouse events and require the test host app to be foreground-active (not occluded/display-asleep).

---

## Low-Level macOS Live Profiling Runbook (SIP-Off / Release Build)

Always profile an **ad-hoc signed Release build** (Debug SwiftUI/Swift is 3–10× slower and masks real WebKit/IPC ratios).

### 1. Check on-disk endurance health (multi-day bloat check)
```bash
# SQLite table & persistent history counts
sqlite3 -readonly "$HOME/Library/Application Support/Lino/LinoData.sqlite" \
  "SELECT 'History', count(*) FROM ZHISTORY UNION ALL SELECT 'ACHANGE', count(*) FROM ACHANGE UNION ALL SELECT 'Download', count(*) FROM ZDOWNLOAD UNION ALL SELECT 'Tab', count(*) FROM ZTAB;"

# WebKit persistent stores & compiled rule lists
ls -1 "$HOME/Library/WebKit/com.linobrowser.app/WebsiteDataStore" | wc -l
ls -lh "$HOME/Library/WebKit/com.linobrowser.app/ContentRuleLists"
```
Red flags: `ACHANGE > 5,000` (24 h purge stopped), `ContentRuleLists` containing multiple active per-bucket lists alongside missing combined masks (24 h update regressed to multi-DFA), or `WebsiteDataStore` count growing after deleting Spaces.

### 2. Profile live browsing stutters (real input, not `window.scrollBy`)
- Drive real continuous trackpad scroll events (`CGEvent(scrollWheelEvent2Source: ...)` with `.pixel` units and scroll/momentum phases) so `LinoWKWebView.scrollWheel`, `ScrollingThread`, and `WebKit.GPU` all execute.
- Concurrently capture 4 s stack samples at 1 ms resolution:
  ```bash
  /usr/bin/sample <LinoPID> 4 1 -file lino.sample.txt &
  /usr/bin/sample <WebContentPID> 4 1 -file webcontent.sample.txt &
  /usr/bin/sample <WebKitGPUPID> 4 1 -file gpu.sample.txt &
  wait
  ```
- What to inspect in `sample` output:
  - **Lino main thread:** `waitForDidUpdateActivityState` (tab-switch IPC stall), `AG::Graph` (SwiftUI invalidation storms), `sqlite3_step` / `NSManagedObjectContext` (main-thread DB writes), `usleep` (proxy teardown on main thread).
  - **WebContent main thread:** `DFABytecodeInterpreter::interpret` (bloated or multi-DFA content rules), `SelectorChecker` / `Style::TreeResolver` (cosmetic CSS or `<style>` churn), `MutationObserver::notifyMutationObservers` (unthrottled observers).
  - **WebKit.GPU:** `CGPathApplyStrokedDashedPath` (un-guarded animated SVG), `AppleH264SW` (software video decode).

### 3. Detect memory leaks & multi-window decay
- **Critical trap:** `/usr/bin/leaks <LinoPID>` only reports *unreachable* cycles. A leaked `TabManager` whose `cleanupTimer` is scheduled on `RunLoop.main` is **reachable from the runloop root**, so `leaks` reports `0 leaks`!
- Always pair `leaks` with **`footprint`** and **`/usr/bin/heap`** live instance counts across 3–5 `Cmd+N` → `Cmd+Shift+W` window open/close cycles and across a >3.5 min idle window with 8+ real tabs:
  ```bash
  footprint --sort dirty <LinoPID> $(pgrep -f com.apple.WebKit)
  /usr/bin/heap <LinoPID> | grep -E "   (BrowserShellViewController|WindowServicesHost|TabManager|DownloadManager|HistoryManager|LauncherViewModel|BrowserContentPaneViewController)  "
  sysctl vm.swapusage
  ```
  After closing extra windows back to 1 window, all 7 window-scoped classes must drop strictly back to count `1` (not `N`).

### 4. Capture unified macOS WebKit & hang logs
```bash
/usr/bin/log show --last 5m --style compact \
  --predicate '(process == "Lino" OR subsystem CONTAINS "linobrowser" OR subsystem == "com.apple.WebKit" OR subsystem == "com.apple.hangtracer") AND (messageType >= 16 OR eventMessage CONTAINS[c] "activityStateDidChange" OR eventMessage CONTAINS[c] "ProcessSuspension" OR eventMessage CONTAINS[c] "hang")'
```
Red flags: >2 `activityStateDidChange` calls per tab switch, repeated `Foreground ↔ Suspended` thrashing on a single `WebContent` PID, or `HangTracer` events.

---

## Verified Live Release Baselines (Apple M1, 8 GB RAM, macOS 27.2.1, Dec 2026)

Measured on ad-hoc signed Release `Lino.app` across 8 real websites driven with continuous `CGEvent` trackpad scroll gestures, 24 rapid tab switches, 3 window open/close cycles, 210 s idle endurance, and Speedometer 3.1:

| Metric | Before | After | Delta |
| --- | ---: | ---: | ---: |
| Summary Footprint — T0 fresh launch (Lino) | 94 MB | 73 MB | **-22%** |
| Summary Footprint — T1 (8 real heavy tabs) | 1,556 MB | 1,017 MB | **-35% (-539 MB)** |
| Summary Footprint — T4 (after 210 s idle) | 1,211 MB | 624 MB | **-48% (-587 MB)** |
| `Lino` live window-scoped classes across 5 `Cmd+N`→`Cmd+Shift+W` cycles | leaked per window | `1 → 2 → 1` (all 7 classes, 0 leaks) | **0 retained windows** |
| `Lino` `phys_footprint` across 5 `Cmd+N`→`Cmd+Shift+W` cycles | grew per window | 70 MB → 78 MB (peak 80 MB) | **flat across 5 cycles** |
| `Lino` malloced heap after 3 window cycles (heavy session) | 82.3 MB | 69.2 MB | **-16%** |
| Unified logs (`activityStateDidChange` / `Suspended` thrash) | 979 / 109 | 747 / 3 | **-24% / -97%** |
| Tab switch max latency (24 switches, 8 heavy tabs) | 350.6 ms | 284.2 ms | **-19%** |
| `github.com/trending` scroll (`drop33` / `max`) | 5 / 121 ms | 0 / 27 ms | **0 drops / -78%** |
| `en.wikipedia.org/wiki/WebKit` scroll (`drop33` / `max`) | 4 / 3,582 ms | 0 / 33 ms | **0 drops** |
| `developer.mozilla.org` scroll (`jank20` / `max`) | 17 / 195 ms | 9 / 38 ms | **-47% / -80%** |
| `www.apple.com` scroll (`jank20` / `p95`) | 40 / 24 ms | 13 / 20 ms | **-68% jank** |
| `www.bilibili.com` scroll (`drop50` / `p95` / `max`) | 14 / 66 ms / 437 ms | 9 / 34 ms / 327 ms | **-48% p95** |
| Speedometer 3.1 (same 8 GB M1 session) | 27.9 | 31.7 | **+13.6%** |
