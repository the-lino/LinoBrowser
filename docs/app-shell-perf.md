# App-shell, SwiftUI & main-process performance

Load this when changing: `LinoApp` / `LinoRoot`, `BrowserShellViewController` / `BrowserContentPaneViewController`, `SidebarView` / `URLBar` / `TabItem`, `TabManager` / `Tab`, `HistoryManager`, `LauncherSuggestionRanker` / `SearchEngineService`, `LocalizationManager` / `Theme` / `Color+Hex` / `Utils` / `AppSupportMigrator`, or favicon decoding.

For `WKWebView` / content-process / AdBlock / autofill / multi-tab memory invariants, see [webkit-content-perf.md](webkit-content-perf.md).

## Invariants (keep these working)

### 1. Zero-allocation UI primitives (`L10n`, `Theme`, `Color(hex:)`, `isValidURL`, `AppSupportMigrator`)

**Why:** SwiftUI re-evaluates views frequently; per-call `String(localized:)` catalog lookups (`~0.83 ms` each), `Scanner` hex parsing, `NSRegularExpression`, or `FileManager.fileExists` syscalls in render helpers turn routine clicks/scrolling into multi-millisecond main-thread stalls.

Keep:

- **`L10n` memory cache** (`LocalizationManager.swift`): keep the fast-path `defaultLocaleCache[key]` (no `Locale.identifier` bridging or composite string allocation on the active locale) and `explicitLocaleCache[localeID][key]` bucket; invalidate on `LocalizationManager.language` change and `NSLocale.currentLocaleDidChangeNotification`. Never call `LocalizationManager.shared` while holding `L10n.cacheLock` (avoids static-init re-entrant deadlock).
- **Precomputed `Theme.light` / `Theme.dark`** (`Theme.swift`): all palette colors are stored `let` properties built once per appearance; never turn them back into computed `Color(hex:)` getters.
- **Zero-alloc `Color(hex:)` & `isValidURL`** (`Color+Hex.swift`, `Utils.swift`): keep byte-level UTF-8 parsing (no `NSScanner` / `NSRegularExpression` in hot paths) and rounded `toHex` channel conversion.
- **Process-cached `AppSupportMigrator.migrateIfNeeded()`** (`AppSupportMigrator.swift`): cache the default `FileManager.default` directory result once per process instead of repeating `stat`/`createDirectory`.
- **Shared indexed `SearchEngineService`** (`SearchEngineService.swift`): reuse `SearchEngineService.shared` (or its static `sharedEngineCache` with O(1) `byName` / `byAlias` maps) and keep `googleSuggestions` static so cached `SearchEngine` entries never retain a service instance.

### 2. Window-first launch & shift-left prewarming

**Why:** Blocking `applicationDidFinishLaunching` on disk/rule-list prewarms delays first-window paint, and lazy-loading SQLite history on the first Launcher keystroke causes a ~140 ms stall.

Keep:

- **Present initial window first** (`LinoApp.swift`): call `presentInitialWindowIfNeeded()` before `FaviconService.shared.prewarmDiskFilenameCache()`, `AgentBridgeServer.shared.startIfEnabled()`, and `DispatchQueue.main.async { AdBlockEngine.shared.prewarm() }`.
- **Background history & pinyin prewarm** (`HistoryManager.swift`, `BrowserShellViewController.swift`, `TabManager.swift`): call `historyManager.prewarmCache(for: spaceID)` shortly after window attachment (0.6s) and on Space switches (`activateContainer`), so `HistoryStoreActor` loads the recent cache and warms Han pinyin keys off the main actor before the first `Cmd+T`/`Cmd+L` keystroke.

### 3. Never rebuild `NSHostingView.rootView` on window attach or corner-radius changes

**Why:** Reassigning `rootView` on `sidebarHostingController`, `windowOverlayHostingView`, `toastOverlayHostingView`, `homeHostingView`, or `urlBarHostingView` tears down and recreates entire SwiftUI view trees and `@State` during window startup and fullscreen transitions.

Keep:

- **`WindowHostBox` in `WindowServicesHost`** (`LinoRoot.swift`): propagate `window` changes via `WindowEnvironmentBridge` in place; `BrowserShellViewController.handleWindowChange` and `BrowserContentPaneViewController.updateHostWindow` must not reassign hosted `rootView`s.
- **Shared `cornerRadiusBox`** (`BrowserContentPaneViewController.swift`, `HomeView.swift`): update `cornerRadiusBox.radius` in place and guard `syncChromeLayoutAndCorners()` against unchanged `(isFullscreen, isSidebarHidden, sidebarPosition, isToolbarHidden)` tuples so `showFullURL` or unrelated ticks never relayout the pane.
- **`PassThroughHostingView` dirty-flagged region refresh** (`BrowserContentPaneViewController.swift`): skip `refreshOverlayRegions()` DFS walks while `isHidden == true` or when `needsOverlayRegionsRefresh == false` (marking dirty only on subview add/remove, window move, or hidden refresh), and use `NSStringFromClass(type(of: view))` instead of `String(describing:)` in `hitTest`.
- **Disable SwiftUI `sizingOptions` on AppKit-framed hosting views** (`BrowserPaneSlot.swift`, `BrowserShellViewController.swift`, `BrowserContentPaneViewController.swift`): set `sizingOptions = []` on `urlBarHostingView`, `transientOverlayHostingView`, `agentCursorHostingView`, `sidebarHostingController`, `windowOverlayHostingView`, `toastOverlayHostingView`, `floatingSidebarHostingView`, and `homeHostingView` so SPA title/URL updates (e.g. Discourse unread counters or `history.replaceState`) never trigger window-wide `_willUpdateConstraintsForSubtree` / `NSHostingView.minSize()` layout passes during scrolling.
- **Dedicated persistent-while-collapsed `floatingSidebarHostingView`** (`BrowserShellViewController.swift`, `FloatingSidebarOverlay.swift`): host `FloatingSidebarOverlay` in its own lazily created `PassThroughHostingView` (separate from `windowOverlayHostingView`) kept `isHidden = true` between peeks so repeat hover-peeks reuse the mounted `SidebarView`/`NSPageView` with zero rebuild, tearing it down only when the permanent sidebar expands. Pass `overlayState.overlaySize` from `layoutSubviews()` instead of wrapping overlays in `GeometryReader`, and keep `GlobalMouseTrackingArea.updateNSView` guarded against redundant tracking-area updates.

### 4. Isolate high-churn SwiftUI publishers from container views

**Why:** Subscribing a top-level view like `SidebarView` or `WindowOverlaysSwiftUIView` to broad `@EnvironmentObject`s (`AppState`, `TabManager`, `MediaController`, `DownloadManager`) invalidates the whole sidebar / `NSPageView` on every Launcher toggle, URL-bar edit, 1 Hz media tick, or tab switch.

Keep:

- **Scoped sidebar & URL-bar subscriptions** (`SidebarView.swift`, `SidebarHeader.swift`, `ContainerSwitcher.swift`, `NewContainerButton.swift`, `URLBar.swift`, `BrowserPaneSlot.swift`, `LinoCommands.swift`): production windows use `IsolatedSidebarContentView`, `IsolatedContainerSwitcherWrapper`, and `IsolatedURLBarView`, subscribing only to narrow publishers (`tabManager.$activeContainer`, `tabManager.$orderedContainers`, `downloadManager.$isShowingDownloadsHistory`, and `BrowserPaneSlotState`) instead of broad `AppState`/`TabManager` `@EnvironmentObject`s or SwiftData `@Query(sort: \TabContainer.createdAt)` (which invalidates on every `Tab` mutation/save). Keep `SidebarTopChromeSlot`, `SidebarHiddenToolbarNavButtons`, `NewContainerButton`, `SidebarDockedMediaContainer`, `PinnedSectionHeaderView`, `SplitTabCapsuleItem` (`.equatable()` with value-type tab snapshots), and `LinoSidebarCommands` (isolating `@AppStorage` sidebar/appearance menus from `LinoCommands`) isolated from unrelated churn.
- **Avoid `@FocusState` on AppKit-backed fields and gate per-row `.onDrop`** (`LauncherTextField.swift`, `LauncherView.swift`, `URLBar.swift`, `FindView.swift`, `FloatingTabSwitcher.swift`, `NormalTabsList.swift`, `PinnedTabsList.swift`, `FavTabsList.swift`): drive focus via AppKit `NSWindow.makeFirstResponder` (`LauncherTextField` with `onCancel` and text-checking disabled on the field editor `NSTextView`) rather than SwiftUI `@FocusState` (`FocusBridge.moveFocus` main-thread stalls); gate sidebar `.onDrop` modifiers behind `draggedItem != nil` so zero `DraggingDestinationView` `NSView`s exist while idle; keep `TabSwitcherSnapshotCache` (`NSCache`, 10 s fresh TTL) seeding frame-1 previews before deferred `WKWebView.takeSnapshot` refresh; skip `ScrollView`/`LazyVStack` in `LauncherSuggestionsView` when content fits without scrolling, and use `Text(verbatim: L10n.string(...))` in Settings/buttons to avoid repeated `Bundle.localizedString` + SwiftUI Markdown parsing.
- **Unmount hidden overlay hosts & skip hidden resizes** (`BrowserContentPaneViewController.swift`, `BrowserShellViewController.swift`, `BrowserPaneSlot.swift`): gate `HomeView` (`HomeOverlayVisibilityState`), `WebTransientOverlayView` (`TransientOverlayVisibilityState`), `WindowOverlaysSwiftUIView` (`overlayState.isOverlayMounted`), and `AgentCursorOverlay` (`agentCursorHostingView.rootView = AnyView(EmptyView())` when hidden) so hidden overlays unsubscribe from all `@EnvironmentObject`s while `isHidden == true`, skip mutating `.frame` on hidden overlay/hosting views during live window resizes (syncing their frame right before unhiding), and cap `shieldInjectedTabIDs`.
- **Zero-broadcast split-divider live drag & CORS PiP snapshot throttling** (`SplitViewStore.swift`, `MediaController.swift`): keep `SplitViewStore.groupsBySpace` non-`@Published` (structural listeners observe `$revision`, bumped only inside `commit(...)`) so 60–120 Hz divider drags emit **0** SwiftUI broadcasts; throttle fallback `WKWebView.takeSnapshot` video PiP captures for CORS/DRM video to `>= 2.0s` intervals and clear timestamps on `stopVideoCapture`.
- **Isolated `TabPasswordOverlayState` & lazy event monitors** (`Tab.swift`, `ContainerSwitcher.swift`, `KeyModifierListener.swift`): keep `passwordOverlayState` / `passwordTriggerOverlayState` on `TabPasswordOverlayState` so focusing webpage inputs fires 0 `Tab.objectWillChange` broadcasts (`URLBar` stays untouched); attach `ContainerSwitcher`'s `.scrollWheel` local event monitor only while `isSwitcherHovered == true`, and attach `KeyModifierListener`'s `.flagsChanged` local event monitor lazily via `beginMonitoringModifiers()` / `endMonitoringModifiers()` (`FloatingTabSwitcher`) so routine scrolling and typing run with zero unnecessary local event monitors.
- **No unused `@EnvironmentObject`s** on overlay/shell containers (e.g. `WindowOverlaysSwiftUIView` omits `DownloadManager`, `BrowserShellViewController` filters `toolbarManager` changes to `isToolbarHidden`).
- **Cached tab luminance** (`Tab.swift`, `URLBar.swift`): compute `Tab.isDarkBackgroundColor` when `backgroundColor` changes instead of converting `NSColor.usingColorSpace(.sRGB)` inside `URLBar.body`.

### 5. Non-blocking `TabManager` mutations & O(N) tab selection

**Why:** Calling synchronous `modelContext.save()` on every `Cmd+W` / pin / fav / reorder stalls the main thread on SQLite fsyncs; assigning `self.activeTab = activeTab` on background tab close broadcasts a spurious `TabManager.objectWillChange` to every observer.

Keep:

- **Coalesced SwiftData saves** (`TabManager.swift`, `LinoRoot.swift`, `LinoApp.swift`): routine tab mutations (`activateTab`, `closeTab`, `togglePinTab`, `toggleFavTab`, `moveTabToContainer`, `reorderTabs`, `switchSections`, `restoreLastTab`) use `scheduleDeferredSave()` (4 s debounce past interactive bursts); `applicationWillResignActive` calls `WindowServicesHost.flushAllPendingSaves()` and `teardownAllLiveWebViews()` flushes synchronously on app termination.
- **Immediate in-memory relationship sync on `closeTab`**: remove the closed normal tab from `tab.container.tabs` right before `modelContext.delete(tab)` so immediate reads (`container.tabs.count`) stay consistent without waiting for deferred save or calling `processPendingChanges()`.
- **No spurious `@Published` self-assignment**: never assign `self.activeTab = activeTab` when closing a non-active tab.
- **Avoid full sorts and redundant fetches**: keep `recentTabs` as O(N·K) partial top-K selection, use single-pass `max(by:)` for most-recent tab lookup, and read `cachedContainers ?? fetchContainers()` (`containersForRead`) on hot paths (`restoreLastTab`, `activateTab(id:)`, `refreshAllPrivacySettings`, `fetchContainer(id:)`, `AgentSessionStore`).
- **Window-close retain-cycle hygiene** (`Tab.swift`, `TabManager.swift`, `DownloadManager.swift`, `LinoRoot.swift`): keep `Tab.tabManager`, `Tab.historyManager`, and `Tab.downloadManager` `weak`, and call `tabManager.shutdown()`, `downloadManager.shutdown()`, and `keyModifierListener.stop()` in `WindowServicesHost.unregisterHandlers()` so closed windows release their `TabManager`, 60 s `cleanupTimer`, `DispatchSourceMemoryPressure`, `HistoryStoreActor` caches, and `ModelContext` immediately. Never publish `orderedContainers = []` inside `TabManager.shutdown()` while `NSPageView` is still tearing down (triggers `NSPageController setSelectedIndex: index out of range`).
- **Non-blocking download progress & bounded `Download` table** (`DownloadManager.swift`): keep `updateDownloadProgress` in memory until terminal state (no 2 s sync SQLite WAL flushes on the shared main `ModelContext`), delete across the entire `Download` table in `clearCompletedDownloads()`/`clearNonActiveDownloads()`, and prune old non-active `Download` rows beyond 500 on startup.

### 6. Off-main-thread `ImageIO` favicon thumbnails

**Why:** Decoding full-resolution (up to 512×512) site icons via `NSImage(contentsOfFile:)` defers decompression to CoreAnimation on the main thread during sidebar/launcher scroll and wastes ~1 MB of decoded bitmap RAM per icon.

Keep:

- **`LocalFavIconCache.decodeThumbnail(at:maxPixelSize: 40)`** (`TabItem.swift`): decode off the main thread with `kCGImageSourceShouldCacheImmediately: true` (direct decode when source is already `<= 40px`, `CGImageSourceCreateThumbnailAtIndex` downscale otherwise) and store exact `bytesPerRow * height` cost in `LocalFavIconCache.shared`.
- **Bounded `FaviconService` memory, disk & stale-refresh cooldown** (`FaviconService.swift`, `Tab.swift`): pass decoded pixel byte `cost:` to `FaviconService.cache.setObject(...)` so `totalCostLimit` (32 MB) is enforced, cap `savedFaviconModifiedAt` at 1024 entries in both `isSavedFaviconStale` and `markSavedFaviconOnDisk`, prune `Caches/Favicons/` off-main-thread when `> 1500` files (down to 1200 oldest-first), check staleness once per `Tab.setFavicon`, and apply a 30 min failure cooldown (`staleRefreshRetryAfter`) so dead/404 >24h favicons never repeat `stat()` + full-HTML fetches on every SPA route tick.

### 7. Zero-copy Launcher history & Han pinyin search

**Why:** Copying a 16k-entry Swift dictionary (COW) or invoking Unicode grapheme `String.contains` / `URLComponents` across 5,000 history rows on every keystroke adds tens of milliseconds of latency.

Keep:

- **Precomputed `HistoryMatch` flags & lazy favicon URLs** (`HistoryManager.swift`): compute `hasQuery`, `hasHanTitle`, `isRedirectOrJunk`, and `isSearchResultsPage` once on `HistoryMatch` init, not inside search/scoring loops, and store `faviconURLString`/`faviconLocalFilePath` as raw strings (materializing `URL` lazily on displayed items) to cut cached `_SwiftURL`/`URLParseInfo` heap objects by ~65%.
- **Single-lock `PinyinSearchIndex.withCacheRead` + `prewarmBatch`** (`LauncherSuggestionRanker.swift`): read the cache dictionary under one lock acquisition without copying it; warm cold Han titles in batches outside the lock.
- **UTF-8 ASCII fast paths** (`LauncherSuggestionRanker.swift`): use `utf8BytesContains` / `utf8BytesHasPrefix` for ASCII tokens and skip `URLComponents` in `canonicalURLKey` / deduplication when `url.query` is empty.
- **Bounded `HistoryStoreActor` RAM, recurring 24h maintenance & gated DB fallback** (`HistoryManager.swift`): cap `recentCacheByContainer` at 4 LRU Spaces, run `purgePersistentHistory` (`ACHANGE`/`ATRANSACTION`) and 180-day `pruneOldHistory` on a **recurring 24h loop** (not one-shot at launch), and only fall back from the 5,000-row RAM cache to full-table `localizedStandardContains` SQLite scans when `trimmedText.count >= 3 && candidates.count < min(limit, 8)`.

## Known traps

- **`SettingsStore.shared` off-main-actor writes during tests:** `SettingsStore` is observed by SwiftUI views (`OnboardingViewModel`, settings panes); writing to it from non-`@MainActor` background tests after an onboarding view has mounted can trigger SwiftUI background-publish assertions. Keep `SettingsStore` mutations on `@MainActor` in UI/test code.
- **Memory-policy boundary:** Do not alter `TabMemoryPolicy`, 3-state freezing (`PageFreezeState`), `SystemMemorySnapshot`, `TabMemoryMode`, or `alwaysActiveDomains` while optimizing app-shell code — those invariants live in [webkit-content-perf.md](webkit-content-perf.md).

## Verification before landing

1. Run `BrowserPageHostViewTests` (includes both `measureGlobalBrowserSmoothnessBaseline()` and `measureGlobalAppSmoothnessBenchmarks()`):
   - `bg_tab_close_broadcasts == 0`
   - `favicon_50_decoded_kb < 1024`
   - `l10n_warm_5000_ms` stays single-digit ms (regression toward `> 100 ms` means `L10n` cache broke)
   - `prewarmed_first_history_search_ms` stays `< 20 ms` (regression toward `> 100 ms` means prewarm/UTF-8 path broke)
   - `close_40_disk_tabs_ms` stays `< 15 ms` (regression toward `> 30 ms` means sync `modelContext.save()` crept back)
2. Run `LinoTests`, `LocalizationTests`, `LauncherAutocompleteTests`, and `LauncherBookmarksAndPinyinTests`.

## Baseline metrics (Debug, Dec 2026)

| Benchmark (`measureGlobalAppSmoothnessBenchmarks`) | Before | After |
| --- | ---: | ---: |
| `l10n_5000_ms` / `l10n_warm_5000_ms` | 4125.9 ms | 12.2 ms / 5.0 ms |
| `prewarmed_first_history_search_ms` (1,500 SQLite rows) | 140.2 ms | 7.9 ms |
| `history_search_5000_ms` (5 queries × 5,000 rows) | 136.4 ms | 77.3 ms |
| `close_40_disk_tabs_ms` | 37.6 ms | 5.6 ms |
| `bg_tab_close_broadcasts` | 1 | 0 |
| `theme_10000_ms` | 35.1 ms | 4.7 ms |
| `migrator_1000_ms` | 10.4 ms | 0.3 ms |
| `search_engine_500_ms` | 10.4 ms | 2.1 ms |
| `is_valid_url_5000_ms` | 9.8 ms | 4.7 ms |
| `color_hex_5000_ms` | 3.7 ms | 2.0 ms |
| `favicon_50_decoded_kb` (50 × 512px PNGs) | 51,200 KB | 312 KB |
