# WebKit Content Performance & Click Path

Load this when changing: `BrowserEngine`, `BrowserPage*`, `LinoBrowserScripts`, `TrackerRadarEngine`, `AdBlock*`, autofill loaders, `BrowserEnvironmentScriptBuilder` / `ddg-content-scope-fingerprint.js`, multi-tab memory, or mouse/scroll handling.

For module layout & vendored OSS build matrix, see [architecture.md](architecture.md). For multi-day leak prevention & live profiling runbook, see [long-session-endurance-and-profiling.md](long-session-endurance-and-profiling.md).

## Product Constraints

- **Content tax only.** Fix page lag and click bugs in the content-process / injection / WebKit prefs path. Never degrade visible chrome to chase scores.
- **Speedometer floor.** Target parity with stock Apple Safari on the same WebKit kernel (~35–36 on Apple M1 8 GB Release, within ~1–2% of stock Safari for both normal and isolated Spaces). Any across-the-board Sync/Async drop signals a content-tax regression — bisect and fix before merging.
- **Click path stays native.** Keep WebKit's default AppKit gesture stack intact (never disable `UseAppKitGestures` or `WKPress`/`WKMouseTracking`), or light trackpad taps turn into text selections.

## Invariants

### 1. Never unlock `PreferPageRenderingUpdatesNear60FPS`

WebKit defaults this **on** to pace rAF/updates near 60 Hz. Turning it off degrades Speedometer Async workloads on ProMotion displays.

### 2. Navigation never blocks on AdBlock or TrackerRadar

`BrowserPage` `decidePolicyFor navigationAction` applies cached rule lists / scripts synchronously, kicks async resolution on cache miss, and **always** invokes `decisionHandler` without waiting.

### 3. Lean TrackerRadarKit + Network-First AdBlock + Zero-IPC Allowlist

- **TrackerRadarKit (`TrackerRadarEngine.swift`)** compiles bundled `macos-tds.json.gz` into one `~8.2 MB` entity-aware WebKit DFA (`com.linobrowser.tracker-radar.v1.*`).
- **Lean AdBlock (`AdBlockBucket.swift`, `AdBlockFilterUpdater.swift`)** compiles network-first v15 combined masks (`[.ads, .regional]` default = `~15.1 MB`, `0` global `css-display-none` rules, CNAME bloat pruned across all buckets). Never rewrite `^[^:]+://+` prefixes to `^https?://` (nearly doubles DFA size) and keep pathological mid-`.*`/char-class pruning in `optimizeSafariRulesJSON`.
- **Zero-IPC per-site allowlisting (`BrowserPage+WebKitPolicies.swift`)** uses native `WKWebpagePreferences._setContentRuleListsEnabled:exceptions:` (preserving auxiliary cookie/lite rule lists) instead of calling `removeAllContentRuleLists()` over XPC on host switches.
- **Optional advanced blocking (`advancedBlocking == true` only)**:
  - Keep `extended-css.min.js` built from source (`@adguard/extended-css@2.3.0`) with EventTracker reuse, `WeakMap` `_linoAffectedMap`, `domMutationObserver` reuse, hidden-tab skip + `visibilitychange` resume, and scroll-quiet-window throttling only (no click/pointerdown defer markers).
  - Keep `#$?# … { remove: true }` on the main-frame extended-css path (never promote into every-iframe early CSS).
  - Keep `isPathologicalAdvancedRule` / `isPathologicalScriptletCall` stripping hot-prototype Proxy hooks and conditional `__linoAbScrollHooked` attachment.
- Bump `AdBlockMetadata.currentCompilerVersion` whenever compiled Safari JSON shape changes.

### 4. Autofill & Passkey Loaders Stay Lightweight

- **Autofill (`duckduckgo-autofill@19.4.0`)**: eager-boot only on `input[type=password]` (guarded by O(1) `getElementsByTagName('input').length > 0`), skip `composedPath()` without `shadowRoot`, skip non-`INPUT`/`search` targets and `getComputedStyle` on `pointerdown`, memoize rejected non-login inputs in a `WeakSet`, skip challenge hosts (`challenges.cloudflare.com`, `hcaptcha.com`, etc.), scroll-gate `MutationObserver` callbacks, and cap `getParentForm` traversal. Switching `passwordManagerProvider` to `.externalExtension` skips injecting the autofill sentinel altogether.
- **Passkey (`PasskeyScriptBuilder`, `LinoPasskeyAuthenticator`)**: gate on `window.isSecureContext`, reuse process-wide `WKUserScript` singletons, cache Touch ID availability off-main-thread (60 s TTL), and never patch `Function.prototype.toString` on non-isolated Spaces. Switching to `.externalExtension` yields Passkey interception by default (`effectivePasskeyInterceptionEnabled`) unless the user explicitly enables the built-in passkey override.
- **External extensions (`WebExtensionManager`)**: keep `WKWebExtensionController` detached on Spaces with zero enabled page-interacting extensions (zero Speedometer impact), and offer one-click open-tab rebuild (`reattachWebExtensions`) preserving `interactionState` when a Space enables its first extension.

### 5. Native WebKit Isolation & Stealth DDG Fingerprint Bundle

Space isolation relies on **native macOS WebKit C++ APIs** first (`WKWebsiteDataStore(forIdentifier:)`, `proxyConfigurations`, `_WKProcessPoolConfiguration.setTimeZoneOverride:`, `_setShouldAllowUserInstalledFonts:`, `_setICECandidateFilteringEnabled:`, `_setEnumeratingAllNetworkInterfacesEnabled:`, `WebRTCSocketsProxyingEnabled`, `WebRTCRelayBypassDisabled`, Link Tracking Protection, GPC) plus ONE unified `~34 KB` `ddg-content-scope-fingerprint.js` bundle parameterized by `BrowserEnvironmentScriptBuilder.swift` (~96 LOC).

Keep these critical performance & stealth invariants in `scripts/patches/ddg-content-scope-scripts-26.3.0.patch` and `scripts/privacy/*`:
- **Never eagerly read `globalThis.customElements`** at `document_start`: instantiating WebKit's C++ `CustomElementRegistry` on every document/iframe slows DOM creation by +60–94% on Speedometer (`TodoMVC-jQuery` / `Webpack-Complex-DOM`). Keep `customElementsGet`/`customElementsDefine` as lazy wrappers (tree-shaken out).
- **Readout-only Canvas protection (zero per-draw-call `CanvasRenderingContext2D` proxies)**: wrapping `fillRect`/`arc`/`lineTo`/`bezierCurveTo` regresses `Charts-chartjs` by +37%. Only wrap `getContext` (to skip WebGL canvases), `getImageData`, `toDataURL`, and `toBlob`:
  - Skip tiny/probe reads (`sw * sh < 16`, e.g. CreepJS `1×1` `getPixelMods`), tiny canvases (`w < 16 || h < 16`, e.g. PixelScan `70×5` `canvasNoiseOn2d`), huge app canvases (`w * h > 262144`), and flat/probe palettes (`< 16` distinct visible colors).
  - Immediately zero temporary `offScreenCanvas.width = 0; height = 0` after readout (with 4-entry FIFO + `visibilitychange`/`pagehide` cleanup for async `toBlob`).
- **Idempotent `OfflineAudioContext`-only perturbation**: perturb rendered `AudioBuffer` once via `WeakSet` on `startRendering`/`oncomplete` (skipping `0`/non-finite lead-in samples). Leave `AudioBuffer.prototype.getChannelData`, `copyFromChannel`, and `AnalyserNode.prototype.*` 100% native so synthetic `AudioBuffer` traps and `-Infinity` silence checks stay green.
- **Zero WebKit `ProxyObject` leaks**: `Function.prototype.toString.call(new Proxy(fn, ...))` returns `"function ProxyObject() { [native code] }"` in JSC. Wrap all methods/getters with ES6 method shorthand `wrapNative` (`lino-content-feature.js`) + same-origin parent `toString` delegation, and run in same-origin `about:blank` iframes (skipping only `file:` subframes and challenge frames like `challenges.cloudflare.com`).
- **Full `Intl.*` + `Date.toString` locale sync**: align all 8 standard `Intl` constructors + `Date.prototype.toString`/`toTimeString` timezone labels with `navigator.language` (zero hot `new Date()` / `Date.now()` overhead).
- **Zero `window.outerWidth`/`outerHeight` reads** (use `innerWidth`/`innerHeight` to avoid synchronous `GetWindowFrame` UIProcess IPC).
- **Never re-introduce** Blob-Worker rewriting, `CSSStyleDeclaration.prototype.setProperty` hooks, or JS `fontFamily`/`Date` offset monkey-patching.

### 6. Scroll, Animation & Compositing Path

- **No global `wheel`, `mouseover`, `mouseout`, or `scroll` listeners in `LinoBrowserScripts`.** Link hover uses native `WKUIDelegatePrivate` `_webView:mouseDidMoveOverElement:withFlags:userInfo:`; mid-scroll SPA `replaceState` deferral uses `LinoWKWebView.isActivelyScrolling` + 350 ms JS trailing debounce.
- **Safari-parity WebKit prefs (`BrowserPage+WebKitPolicies.swift`)**: `_setHiddenPageDOMTimerThrottlingAutoIncreases`, `_setPageVisibilityBasedProcessSuppressionEnabled`, `_setInvisibleMediaAutoplayNotPermitted`, `_setAccessibilityIsolatedTreeEnabled`, `_setIncrementalRenderingSuppressionTimeout: 1.0`, `AcceleratedCompositingForFixedPositionEnabled`, `ThreadedTimeBasedAnimationsEnabled`, `RequestIdleCallbackEnabled`, `EventHandlerDrivenSmoothKeyboardScrollingEnabled`, `AsynchronousSpellCheckingEnabled`, `MultiProcessBackForwardCacheEnabled`, and (non-isolated) `LinkPrefetchEnabled` + `SpeculationRulesPrefetchEnabled`. Keep `LayerBasedSVGEngineEnabled` **off** (Safari default).
- **Hardware scroll tracking & mid-scroll coalescing**: `LinoWKWebView.scrollWheel(with:)` tracks AppKit scroll/momentum phases with a 1.25 s stuck-state watchdog and zero per-frame allocations; while scrolling, `BrowserPage` coalesces same-host `url`/`title` KVO updates and JS `'listener'` messages until scroll settles, and `TabManager` defers periodic cleanup and `.warning` memory pressure callbacks.
- **On-demand `AnimatedSVGImageGuard` (`BrowserPage+AnimatedSVG.swift`)**: keep `_setResourceLoadDelegate:` detached (`nil`) on plain hosts; attach only for persisted/detected animated-SVG hosts and memoize clean hosts in a bounded per-session negative cache (`checkedCleanHosts`, cap 256, loopback excluded) so plain domains pay at most 1 `didFinish` JS probe per session.
- **Lazy dynamic `<style>` churn guard (`LinoBrowserScripts`)**: patch `remove`/`removeChild` initially and install `<head>` insertion hooks lazily only after parking a scoped component `<style>` on a large DOM (`>= 2,500` nodes, bounded `<= 12` parked, `MAX_CHECK_MS = 8`).
- **Compositor layer hygiene**: keep `cardClipView.layer.masksToBounds = false` over `WKWebView` with 3-layer shadow-matched `CornerSpandrelNSView` overlays (`effectView` → `overlayView` → `shadowLayer`); keep idle `LinkPreviewPillNSView` & `FileDropOverlayView` `isHidden = true` with native `LinoWKWebView` Finder file-drop; keep `layerContentsRedrawPolicy = .never` on container views and `layer.isOpaque = true` on `webViewportView`/`BrowserPageHostView`.
- **Warm-tab stack & 3-state tab memory**: see [long-session-endurance-and-profiling.md](long-session-endurance-and-profiling.md) for full lifecycle, freeze, VM-headroom, and endurance invariants.

## Verification Before Landing

1. Run relevant unit suites: `BrowserPageHostViewTests`, `AdBlockEngineTests`, `SpaceEnvironmentAndProxyTests`, `WebKitNativeCapabilitiesTests`, `PasswordAutofillTests`.
2. For any change touching scripts, WebKit prefs, AdBlock, autofill, or isolation:
   - Verify Speedometer 3.1 on an ad-hoc Release build (both normal and isolated Spaces stay within ~1–2% of stock Safari).
   - Verify anti-fingerprinting sites (**CreepJS** WebGL/Canvas 2d/Audio/Timezone/Intl green, **PixelScan** Browser/Location/Fingerprint/Bot green, **BrowserScan** 100%) **and** real Cloudflare Turnstile pass-through.
   - For overlay/hit-test changes, verify short trackpad link clicks and Finder-to-page file drag-and-drop (including after fullscreen toggle).

## Verified Release Baselines (Apple M1 8 GB, macOS 27.3.1, WebKit 22626.1.17.11.7, Jan 2027)

| Metric | Stock Apple Safari 27.3.1 | Lino Pre-Refactor | Lino Current |
| --- | --- | --- | --- |
| Speedometer 3.1 (Normal Space, cool M1) | `36.2 ± 3.3` | — | **`35.6 ± 3.4`** (`98.3%` of Safari) |
| Speedometer 3.1 (Isolated vs Normal, same thermal state) | — | `-0.4` to `-0.8` | **Parity** (`xinha 32.8` vs `normal 32.4` under post-build thermal load; `0%` isolation tax on all 4 previously regressed suites) |
| Compiled WebKit DFA disk total | — | `110 MB` (`v14.mask-15` 56 MB + `mask-7` 40 MB) | **`45.8 MB`** (`TrackerRadar` 8.2 MB + `v15.mask-5` 15.1 MB + `v15.mask-13` 17.8 MB; **-58%**) |
| Active `WebContent` footprint | `282 MB` | `390 MB` (`388 MB` dirty) | **`318 MB`** (`298 MB` dirty; **-72 MB**) |
| 2-Space proxy `sing-box` processes / RSS | — | `2` procs / `32.0 MB` | **`1` shared daemon / `20.0 MB`** |
| Isolated script bundle size | — | `50.1 KB` custom + `32.1 KB` DDG | **`34 KB`** unified stealth DDG bundle |
