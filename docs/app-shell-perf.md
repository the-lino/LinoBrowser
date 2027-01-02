# App-Shell, SwiftUI & Main-Process Performance

Load this when changing: `LinoApp` / `LinoRoot`, `BrowserShellViewController` / `BrowserContentPaneViewController`, `SidebarView` / `URLBar` / `TabItem`, `TabManager` / `Tab`, `HistoryManager`, `LauncherSuggestionRanker` / `SearchEngineService`, `LocalizationManager` / `Theme` / `Color+Hex` / `Utils` / `AppSupportMigrator`, or favicon decoding.

For WebKit / content-process / AdBlock / autofill / isolation invariants, see [webkit-content-perf.md](webkit-content-perf.md). For multi-day leak & endurance guardrails, see [long-session-endurance-and-profiling.md](long-session-endurance-and-profiling.md).

## Invariants

### 1. Zero-Allocation UI Primitives (`L10n`, `Theme`, `Color(hex:)`, `isValidURL`, `AppSupportMigrator`)

- **`L10n` memory cache** (`LocalizationManager.swift`): keep the fast-path `defaultLocaleCache[key]` and `explicitLocaleCache[localeID][key]` buckets; invalidate on language/locale change. Never call `LocalizationManager.shared` while holding `L10n.cacheLock`.
- **Precomputed `Theme.light` / `Theme.dark`** (`Theme.swift`): stored `let` palette constants built once per appearance — never computed `Color(hex:)` getters.
- **Zero-alloc `Color(hex:)` & `isValidURL`** (`Color+Hex.swift`, `Utils.swift`): byte-level UTF-8 parsing only (no `NSScanner` / `NSRegularExpression` in hot paths).
- **Process-cached `AppSupportMigrator.migrateIfNeeded()`** and **shared indexed `SearchEngineService`** (`byName`/`byAlias` maps, static `googleSuggestions`).

### 2. Window-First Launch & Shift-Left Prewarming

- **Present initial window first** (`LinoApp.swift`): call `presentInitialWindowIfNeeded()` before favicon cache prewarm, `AgentBridgeServer.shared.startIfEnabled()`, and async `TrackerRadarEngine`/`AdBlockEngine` prewarm.
- **Background history & pinyin prewarm** (`HistoryManager.swift`, `BrowserShellViewController.swift`, `TabManager.swift`): prewarm the active Space's history + Han pinyin keys off `@MainActor` 0.6 s after window attach and on Space switches so the first `Cmd+T`/`Cmd+L` keystroke never blocks on SQLite.

### 3. Never Rebuild `NSHostingView.rootView` on Window Attach or Radius Updates

- Propagate window changes via `WindowHostBox` / `WindowEnvironmentBridge` and corner-radius updates via shared `cornerRadiusBox` in place (`LinoRoot.swift`, `BrowserContentPaneViewController.swift`). Guard `syncChromeLayoutAndCorners()` against unchanged layout tuples.
- Keep `sizingOptions = []` on all AppKit-framed `NSHostingView`/`NSHostingController`s (`urlBarHostingView`, `transientOverlayHostingView`, `agentCursorHostingView`, `sidebarHostingController`, `windowOverlayHostingView`, `toastOverlayHostingView`, `floatingSidebarHostingView`, `homeHostingView`) so SPA title/URL updates never trigger window-wide constraint recalculation during scrolling.
- Keep `PassThroughHostingView` region refresh dirty-flagged (skip while hidden; use `NSStringFromClass` instead of `String(describing:)` in `hitTest`).
- Keep `floatingSidebarHostingView` lazily created and hidden between hover-peeks while collapsed; tear it down when the permanent sidebar expands.

### 4. Isolate High-Churn SwiftUI Publishers

- Production windows use `IsolatedSidebarContentView`, `IsolatedContainerSwitcherWrapper`, and `IsolatedURLBarView`, subscribing only to narrow publishers (`tabManager.$activeContainer`, `tabManager.$orderedContainers` deduplicated by container IDs, `downloadManager.$isShowingDownloadsHistory`, `BrowserPaneSlotState`) instead of broad `@EnvironmentObject`s or SwiftData `@Query`.
- Drive AppKit text-field focus via `NSWindow.makeFirstResponder` (`LauncherTextField`) rather than SwiftUI `@FocusState`; gate per-row sidebar `.onDrop` modifiers behind `draggedItem != nil`; use `Text(verbatim: L10n.string(...))` to skip Markdown parsing in chrome labels.
- Unmount hidden overlay hosts (`HomeView`, `WebTransientOverlayView`, `WindowOverlaysSwiftUIView`, `AgentCursorOverlay`) while `isHidden == true` and skip frame mutations on hidden views during live window resize.
- Keep `SplitViewStore.groupsBySpace` non-`@Published` (structural subscribers observe `$revision`) so divider drags emit 0 SwiftUI broadcasts; keep `TabPasswordOverlayState` isolated from `Tab.objectWillChange`.
- Attach `ContainerSwitcher`'s `.scrollWheel` and `KeyModifierListener`'s `.flagsChanged` local event monitors lazily only while hovered / switcher active.
- Cache `Tab.isDarkBackgroundColor` when `backgroundColor` changes rather than converting color spaces in `URLBar.body`.

### 5. Non-Blocking `TabManager` Mutations & O(N) Selection

- Routine tab mutations use `scheduleDeferredSave()` (4 s debounce); `applicationWillResignActive` and `teardownAllLiveWebViews()` flush synchronously.
- Remove closed normal tabs from `tab.container.tabs` right before `modelContext.delete(tab)` for immediate read consistency without `processPendingChanges()`.
- Never self-assign `self.activeTab = activeTab` when closing a background tab (0 spurious broadcasts).
- Defer `runPeriodicCleanup()` (up to 2× 1.5 s) and `.warning` memory pressure callbacks while any visible tab is actively scrolling (`.critical` remains immediate).
- Keep `recentTabs` O(N·K) partial top-K, read `containersForRead` (`cachedContainers ?? fetchContainers()`) on hot paths, and keep `DownloadManager` progress updates in memory until terminal state.

### 6. Off-Main-Thread `ImageIO` Favicon Thumbnails

- Decode sidebar/launcher favicons off-main-thread via `LocalFavIconCache.decodeThumbnail(at:maxPixelSize: 40)` with `kCGImageSourceShouldCacheImmediately: true` and exact byte `costBytes` (< 32 KB per 40 px icon vs ~1 MB for unscaled 512 px bitmaps).
- Enforce `FaviconService` byte cost limits, cap `savedFaviconModifiedAt` (1024), prune `Caches/Favicons/` (> 1500 → 1200), and enforce a 30 min cooldown after failed stale refreshes.

### 7. Zero-Copy Launcher History & Han Pinyin Search

- Precompute `HistoryMatch` flags once on init and store `faviconURLString`/`faviconLocalFilePath` as raw strings (materializing `URL` lazily on displayed items).
- Read `PinyinSearchIndex` under one lock (`withCacheRead`) without copying the dictionary; warm cold Han titles off-lock via `prewarmBatch`.
- Keep ASCII UTF-8 fast paths in `LauncherSuggestionRanker` and skip `URLComponents` when `url.query` is empty.

## Known Traps

- **`SettingsStore.shared` off-main-actor writes during tests:** keep `SettingsStore` mutations on `@MainActor` in UI/test code to avoid SwiftUI background-publish assertions.

## Verification Before Landing

Run:
- `BrowserPageHostViewTests` (`webKitDefaultsAndStaticScriptsKeepZeroSPAScanTax`, `appShellPrimitivesAndTabCloseMaintainZeroBroadcastsAndBoundedFavicons`, `scrollCoalescesSPAUpdatesKeepsCompositorOffMainThreadAndIsolatesOverlays`, `orderedContainersPublisherIgnoresTabMutationsAndSaves`, `splitTabCapsuleItemEquatableIgnoresUnrelatedActiveTabChanges`, `splitViewLiveDragEmitsZeroObjectWillChangeBroadcasts`)
- `LinoTests`, `LocalizationTests`, `LauncherAutocompleteTests`, `LauncherBookmarksAndPinyinTests`
