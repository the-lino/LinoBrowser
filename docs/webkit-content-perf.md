# WebKit content performance & click path

Load this when changing: `WKWebView` / `BrowserPage` / `BrowserEngine`, `LinoBrowserScripts`, AdBlock injection or content rules, autofill loaders, environment/fingerprint scripts, multi-tab memory/history persistence, mouse/gesture handling, or anything measured by Speedometer / everyday page feel.

## Product constraints

- **Content tax only.** Fix page lag and click bugs in the **content process / injection / WebKit prefs** path. Do not “fix” Speedometer or page softness by changing visible chrome (corner caps, masks overlays, LinkPreview layout, SwiftUI card chrome, sidebar cosmetics).
- **Speedometer floor.** Lino’s validated floor is about **35** on Speedometer 3.1 (same machine/build class as Dec 2026 runs). Chrome on the same machine was ~37 — that is a different engine, not Lino’s target to “beat.” A drop toward ~25 means a content-tax regression landed; find and revert it before adding more.
- **Click path stays native.** Keep WebKit's default AppKit gesture stack intact (like Safari / DuckDuckGo macOS); do not disable `UseAppKitGestures` or WK gesture recognizers, as bypassing AppKit click/drag arbitration causes light trackpad taps to turn into text selections.

## Invariants (keep these working)

### 1. Keep WebKit's native AppKit gesture stack intact

**Why:** Forcing `UseAppKitGestures = false` or disabling `WKPress` / `WKMouseTracking` bypasses macOS trackpad tap-to-click / micro-jitter arbitration and causes light trackpad taps on text links to trigger text selection instead of `click`.

### 2. Never unlock PreferPageRenderingUpdatesNear60FPS

**Why:** WebKit defaults this **on** so rAF / page updates stay near 60 Hz for compatibility and power. Forcing it **off** on ProMotion tanks Speedometer-style main-thread workloads (Async suites especially). Do not override `PreferPageRenderingUpdatesNear60FPSEnabled` via private `WKPreferences` APIs.

### 3. Navigation must not wait on AdBlock

**Why:** Gating `decisionHandler` on advanced-script cache miss stalls main-frame navigations and causes mid-run `removeAllUserScripts` churn.

**Code:** `BrowserPage` `decidePolicyFor navigationAction` — update rule lists / apply cached scripts, kick async resolve on miss, **always** call `decisionHandler` from the policy switch without waiting.

### 4. AdBlock injection stays lean

**Why:** Every `forMainFrameOnly: false` + `document_start` script runs in **each Speedometer iframe**. Extra CSS or listeners show up as Sync + Async regressions across suites.

Keep:

- Extended-css **EventTracker reuse**, **WeakMap `_linoAffectedMap` O(1) lookup (kept synced on revert)**, **`domMutationObserver` reuse**, and **hidden-tab skip (with one-shot `visibilitychange` resume) / 30 s adaptive backoff** patches (stops "gets worse the longer you browse").
- Throttle / scroll-defer patches; scroll/wheel quiet window only — **no** pointerdown/mousemove/keydown “interact” markers that defer scans on every click.
- `sanitizeAdvancedRules` stripping unscoped `#?#` / `#$?#` / `#%#` / `#$`.
- `isPathologicalCSSSelectorRule` dropping `*=` / `^=` / `$=` selectors from injected CSS.
- Domain-scoped `css-display-none` rules converted to per-domain URL-trie prefixes (`^[^:]+://+([^:/]+\.)?<domain>[/:]`, `resource-type: ["document"]`), unscoped global `css-display-none` dropped, and pathological DFA `url-filter` rules (non-exact mid-`.*`, `.+`, or `>= 6` repeated `[...]` char classes after lossless trailing `.*`/`.*$` stripping) pruned in `optimizeSafariRulesJSON`. Keeping `url-filter: "^https?://"` on 5k CSS rules or ~4.5k mid-`.*`/char-class rules forces WebKit's `DFABytecodeInterpreter` through 200+ linear `DFACheckpoint` fallback sub-DFAs per subresource load (~120 ms warm / ~1s cold swap stalls on scroll). Also never rewrite `^[^:]+://+` prefixes to `^https?://` — that nearly doubles compiled DFA size (~45 MB → ~79 MB).
- Early AdBlock scripts skipping non-`http(s)` frames.
- `isPathologicalAdvancedRule` / `isPathologicalScriptletCall` stripping hot-prototype Proxy hooks (`WeakMap.prototype`, `Map.prototype`, `Set.prototype`, `Object.prototype`, `Array.prototype`, `Element.prototype.replaceChildren`, `Node.prototype.appendChild`, `Node.prototype.insertBefore`, `prevent-requestAnimationFrame`), hoisted regex compilation / deduplicated bodies in `trusted-replace-outbound-text`, scroll-gating + 250 ms batch coalescing of the 3 node-text/element `MutationObserver` scriptlets (`remove-node-text`, `trusted-create-element`, `trusted-replace-node-text`), and **conditional `__linoAbScrollHooked` attachment** (only emitting a capture-phase `scroll` listener when at least one matched scriptlet body references `__linoAbScrollUntil`, skipping ~85% of one-shot scriptlet frames/iframes).
- Autofill **loader** eager-boot only on `input[type=password]` (guarded by O(1) `getElementsByTagName('input').length > 0`), skipping `e.composedPath()` when `e.target.shadowRoot` is absent, early-returning on non-`INPUT` and `search`/`searchbox`/`[role="search"]` targets, skipping `getComputedStyle` on non-text inputs, skipping dedicated challenge hosts (`challenges.cloudflare.com`, `hcaptcha.com`, etc.), hoisting `mutObs` removed-node form checks out of the per-`MutationRecord` loop, raising `bufferSize` to 250 + scroll-deferring `processChangedElements`, disconnecting `OverlayController._mutObs` (with O(1) `!input.isConnected`) and `HTMLTooltip._sizePerfObs` cleanly, capping `getParentForm` traversal against huge page containers (`childElementCount > 40`), short-circuiting global `pointerdown` and `PerformanceObserver` when no tracked form has values, and gating both document `mutObs` and `form.mutObs` on `__linoAfScrollUntil` during active scroll (while preserving the 10 s post-submit window).
- **Passkey shim** (`PasskeyScriptBuilder`, `LinoPasskeyAuthenticator`) gates on `window.isSecureContext`, uses cached process-wide `WKUserScript` singletons, prewarms/caches Touch ID availability off-main-thread (`cachedPlatformAuthenticatorAvailable`, 60 s TTL — avoiding ~10–67 ms synchronous `coreauthd` XPC and passkey metadata disk reads on every new tab), and wraps WebAuthn methods via `Proxy` instead of monkey-patching `Function.prototype.toString` globally on every frame/iframe.

**Do not** promote `#$?# … { remove: true }` into every-iframe native early CSS (`partitionExtendedCSS` keeps remove rules on the main-frame extended-css path). `promoteSimpleRemoveRule` may exist for tests/helpers; do not wire it back into the all-frame early path.

Bump `AdBlockMetadata.currentCompilerVersion` when content-rule JSON shape changes so on-disk lists recompile.

### 5. Environment / fingerprint scripts

**Why:** Wrapping `CSSStyleDeclaration.prototype.setProperty` destroys JSC inline caches and blew TodoMVC-jQuery (~1.75×). Keep **fontFamily setter only**; never re-wrap `setProperty`.

Isolation / Intl / Date proxies only run when the Space enables isolation — treat new per-iframe `document_start` work as a Speedometer tax and measure before landing.

Keep:

- **Challenge-frame + nested `about:blank` / `srcdoc` exemption** in `BrowserEnvironmentScriptBuilder` (walking same-origin `parent` plus `document.referrer` / `location.ancestorOrigins` when `location.hostname` is empty). Missing nested `about:blank` frames inside `challenges.cloudflare.com` injects Proxy/Worker/WebGL spoofing into Turnstile sandboxes and causes 2s+ main-thread freezes (`WebGL.readPixels` sync IPC + DFG JIT retry storms).
- **Script-MIME-only, byte-capped `blobByURL`** (8 MB / 32 entries) so image/media Blobs are never pinned in memory.

### 6. Scroll, animation & rendering path

**Why:** Scroll jank on complex infinite-scroll SPAs (Discourse/`linux.do`, ChatGPT) comes from main-thread WebCore region/SVG/layout churn and mid-scroll IPC/SwiftData writes, not just JS scripts.

Keep:

- **No global `wheel`, `mouseover`, `mouseout`, or `scroll` listeners in `LinoBrowserScripts`.** Never add `window.addEventListener('wheel', ...)` or `window.addEventListener('scroll', ...)` (even `{ passive: true }`) in `LinoBrowserScripts`; global wheel listeners force `Document::updateEventRegions()` rounded-rect math every frame, and Discourse/`linux.do` calls `history.replaceState` on every post while scrolling (which previously attached a capture-phase JS `scroll` listener firing every frame). Link hover is handled **natively in WebKit C++** via `WKUIDelegatePrivate` `_webView:mouseDidMoveOverElement:withFlags:userInfo:` plus `LinoWKWebView.mouseExited` / navigation / scroll-start clears, and mid-scroll SPA `replaceState` deferral is handled natively by `BrowserPage` via `LinoWKWebView.isActivelyScrolling` + a 350 ms JS trailing debounce, so normal SPAs scroll 100% on WebKit's compositor `ScrollingThread` with **zero** Lino JS scroll callbacks per frame.
- **Lazy media capture & bounded retention (no mid-scroll forced layout or detached `<video>` leaks).** `LinoBrowserScripts` media discovery hooks `play` + `volumechange` (never `loadedmetadata` on paused/muted autoplay `<video>` previews without `controls`), prunes disconnected elements on `visibilitychange` / `pagehide`, and only posts `{ type: 'removed' }` when no tracked media remains.
- **Safari-parity & WebKit rendering prefs** in `BrowserPage.applyPerformancePreferences(to:)` / `init` / `applyNativePrivacyPolicies`: `_setHiddenPageDOMTimerThrottlingAutoIncreases: true`, `_setPageVisibilityBasedProcessSuppressionEnabled: true`, `_setInvisibleMediaAutoplayNotPermitted: true`, `_setAccessibilityIsolatedTreeEnabled: true`, `_setIncrementalRenderingSuppressionTimeout: 1.0`, `AcceleratedCompositingForFixedPositionEnabled`, `ThreadedTimeBasedAnimationsEnabled`, `RequestIdleCallbackEnabled`, `EventHandlerDrivenSmoothKeyboardScrollingEnabled`, `AsynchronousSpellCheckingEnabled`, `MultiProcessBackForwardCacheEnabled`, and (when DNS prefetch is allowed on non-isolated Spaces) `LinkPrefetchEnabled` + `SpeculationRulesPrefetchEnabled`. Leave `ScrollAnimatorEnabled` at WebKit's native macOS `WKWebView` default (do not override) and keep experimental `LayerBasedSVGEngineEnabled` **off** (Safari default).
- **Hardware-accurate scroll tracking, stuck-state watchdog & mid-scroll KVO/IPC coalescing.** `LinoWKWebView.scrollWheel(with:)` tracks `isActivelyScrolling` from AppKit's `phase` / `momentumPhase` (and discrete wheel ticks with rolling settle deadlines — zero `DispatchWorkItem` reallocation per notch) with zero allocations on `.changed` frames, queries `NSEvent.isSwipeTrackingFromScrollEventsEnabled` only on `.began` (once per gesture instead of 120 Hz), uses a rolling 1.25 s safety watchdog + `viewDidMoveToWindow()` detach flush so `isActivelyScrolling` can never stay stuck `true` when AppKit drops `.ended`/`.cancelled`, early-returns on momentum frames (`event.phase.isEmpty`) before swipe-gesture checks, and settles ~50 ms after momentum ends (~220 ms after finger lift / wheel tick). While `isActivelyScrolling` is true on non-loading pages, `BrowserPage` coalesces same-host SPA `url` / `title` KVO updates and JS `'listener'` messages until scroll settles (flushing immediately on real navigation or host change) and suppresses native hover updates; `decidePolicyFor navigationAction` restricts per-tab AdBlock/userscript updates to `navigationAction.targetFrame?.isMainFrame == true` so `target="_blank"` clicks never corrupt the opener tab's scripts; `TabBrowserPageDelegate.takeSnapshotAfterLoad` evaluates `LinoBrowserScripts.themeColorFallbackScript` lazily on demand via `page.performWhenNotScrolling` only when `page.nativeThemeColor == nil` (keeping ~3 KB off every always-injected page load); `Tab.updateURL` and `Tab.updateBackgroundColor` equality-guard before mutating SwiftData / `@Published` properties. Together with `LinoBrowserScripts`'s `replaceState` deferral, single-pass icon observer + 300 ms debounced / 3 s `data:`-throttled favicon refresh, 250 ms steady-state title debounce, and `TabBrowserPageDelegate`'s `2.0s` same-host history debounce, mid-scroll SPA storms produce **0** UI-thread SwiftData/URLBar redraws.
- **Zero-layout native theme color & zero-I/O navigation hot paths.** `TabBrowserPageDelegate.takeSnapshotAfterLoad` reads `WKWebView.themeColor` natively before falling back to JS; `LinoBrowserScripts` tracks `faviconDirty` via `<head>` observers instead of re-running `querySelectorAll` on SPA title/route ticks; `BrowserPage.applyUserScripts` checks in-memory `UserscriptRuntimeBuilder.matchedFingerprint` before reading/building userscripts (with cached source, `@require`, compiled `WKUserScript`, and cached `UserscriptURLMatcher` globs/regexes); `FaviconService` caches disk favicon mtimes so `Tab.setFavicon` avoids repeated main-thread `stat()` syscalls.
- **Compositor layer hygiene (zero visible chrome changes).** Keep `LinkPreviewPillNSView` `isHidden = true` when idle (unhiding only while a link URL is shown and re-hiding after fade-out completes) so no transparent `CALayer` overlaps `WKWebView` during scrolling; keep `layerContentsRedrawPolicy = .never` on all pure-layer container views (`FileDropOverlayView`, `CardShadowNSView`, `BrowserPageHostView`, `BackgroundMediaHostView`, `cardClipView`, `webViewportView`, `backgroundTintView`, `EdgeHoverTriggerNSView`, `LinkPreviewPillNSView`) so AppKit never allocates empty Retina `IOSurface` backing bitmaps over/under `WKWebView`; keep `webViewportView` and `BrowserPageHostView` `layer.isOpaque = true` with appearance-synced solid backgrounds; avoid unconditional `layoutSubviews()` in `syncActivePage()` and `needsDisplay = true` on already-composited `WKWebView` tab switches.

### 7. Multi-tab memory & database hygiene

**Why:** On 8 GB Macs, unconstrained background `WebContent` processes and unbounded SwiftData history logs push the system into multi-GB swap, turning routine JSC GC and Ember/React updates into multi-second stalls.

Keep:

- **Process-pool isolation, prewarming & BFCache reclamation:** `setProcessSwapsOnNavigation: true` (Safari PSON — cross-site navigations leave bloated `WebContent` processes behind), `setUsesWebProcessCache: false` (exits evicted/swapped processes immediately instead of lingering 30 min cached), `setPrewarmsProcessesAutomatically: true` (Safari default — eliminates cold process-launch latency on new tabs/cross-site navigations), `setSuspendsWebProcessesAggressivelyOnMemoryPressure: true` on all `WKProcessPool`s (`BrowserEngine`), `SVGFaviconRasterizer` sharing the private process pool and closing its idle `WKWebView` explicitly via `_close`, `_clearWebProcessCache` and warm-tab `_clearBackForwardCache` on memory pressure (without waking deep-frozen tabs), and periodic `trimMemoryIfHeavy(isActive:)` trimming (`BrowserPage`) for long-lived SPAs and heavy warm background tabs.
- **Three-state tab lifecycle (Active → Deep Frozen → Pressure/Ceiling Discard), real macOS VM headroom & keep-alive controls** in `BrowserPage`, `TabManager`, and `SettingsStore`:
  - Idle detached background tabs (excluding any tab sharing `webContentProcessID` with `activeTab`) graduate to **Deep Freeze** (`WKWebView._suspendPage:` + `setAllMediaPlaybackSuspended(true)` + `_clearBackForwardCache` after 3 min normal / 15 min pinned&fav in `.balanced`), holding DOM/scroll/form state at 0% CPU and zero wakeups while macOS VM compresses them silently. Every `WebPageProxy` entry point on `BrowserPage` guards against `CRASH_IF_SUSPENDED` via `PageFreezeState` + `resumePageIfNeeded` (with 8 s transition watchdogs, generation-guarded late-suspend recovery, display invalidation on visible resume, and unresponsive-process reload recovery), and `teardown()` closes frozen views directly without calling `stopLoading()`.
  - Real macOS VM availability (`host_statistics64` free+inactive+purgeable + `vm.swapusage` + `kern.memorystatus_vm_pressure_level`) gates soft-budget eviction so frozen tabs are kept live when OS memory is abundant and only discarded when VM headroom tightens, OS pressure fires, a single runaway leak crosses threshold, or the hard safety ceiling / `tabAliveTimeout` is reached.
  - User-selectable `TabMemoryMode` (`.balanced` / `.maxTabs` / `.lowMemory`), per-domain `alwaysActiveDomains` whitelist, PID-deduplicated active-PID-safe composite victim scoring, deferred post-switch maintenance in `activateTab`, bounded `Tab.savedInteractionState` <= 2 MB for normal tabs only, and rapid OOM crash-reload loop protection in `TabBrowserPageDelegate`.
- **Indexed, coalesced history & periodic pruning:** composite `#Index` on `History`, coalesced `HistoryManager` saves, periodic `DefaultHistoryTransaction` (`ACHANGE`) pruning, and orphaned `UserDefaults` Space key pruning.

## Known traps & engine boundaries

- **Chrome `masksToBounds` (do not "fix" via chrome):** `masksToBounds = true` on an **ancestor** of `WKWebView` (e.g. `cardClipView`) blocks WindowServer overlay promotion and makes scrolling/interaction feel soft; it also correlates with large Speedometer drops. If this comes up again, fix it only with an **explicit product request** for chrome changes — not as a silent perf side quest. Prefer measuring whether a content-tax change is the real regression first.
- **Cold-swap `WKContentRuleList` DFA trap:** A bloated or `DFACheckpoint`-heavy rule list can feel smooth right after compiling while hot in RAM page cache, then stall for ~1s per scroll batch the next day on an 8 GB Mac once scattered sub-DFA pages are swapped out. Always benchmark rule-list changes across diverse URLs (`DFABytecodeInterpreter::interpret`) rather than one repeated host, and never re-enable experimental `LayerBasedSVGEngineEnabled` (off in Safari).
- **Site-side hydration & WebKit heap ceiling:** Non-virtualized infinite-scroll feeds (e.g. Discourse/`linux.do` at ~400 rows / 20k DOM) still exhibit periodic 0.6–3s site-JS spikes inside Ember/Glimmer `renderRoots` during batch appends and reach ~1.3–1.6 GB WebKit footprint (matching stock Safari). When profiling, separate steady-state scroll frames (`p50` ~17–33 ms) and `DFABytecodeInterpreter`/`EventRegion`/Turnstile stacks from site-side XHR/Ember hydration spikes.

## Verification before landing

Run what you touched; for click or content-tax changes run all that apply:

1. `linoTests/BrowserPageHostViewTests` (click routing, feature flags incl. `LayerBasedSVGEngineEnabled == false`, navigation script zero-`mouseover`/lazy-`scroll` checks, `LinkPreviewPillNSView` idle hidden check, and `measureLiveScrollSmoothnessAndCompositingBaseline` verifying `scrolling_tree_has_main_thread_reason == false`, `mid_scroll_url_updates == 0`, post-scroll URL settle, and native `_webView:mouseDidMoveOverElement:` hover on/off).
2. Relevant `linoTests/AdBlockEngineTests` (EventTracker patch, sanitize, `optimizeSafariRulesJSON` CSS URL-trie / mid-`.*` pruning, no `__linoAbInteractUntil` in extended-css wrapper, and `testScriptletScrollHookOnlyAttachedWhenObserverPresentAndNodeTextPatched`).
3. Manual: short click links/buttons — immediate response, not long-press.
4. If the change injects scripts, touches WebKit prefs, AdBlock, autofill, or environment isolation: run Speedometer 3.1 once and compare to the **~35** floor (export JSON). Across-the-board Sync/Async inflation ⇒ content tax; revert before merging.

## Baseline artifacts

Historical Speedometer JSON under `~/Downloads/speedometer-3-*.json` (Dec 2026):

| File (UTC) | Role | Score ≈ |
|---|---|---|
| `…T13_02_29…` | Chrome reference | 37 |
| `…T13_54_48…` | Lino after content-tax fixes | 35 |
| `…T14_38_24…` | Lino after a bad CSS-coalesce attempt | 34 |
| `…T08_36_38…` (Dec 13) | Regressed build (~25) | 25 |

Use suite-level Sync vs Async deltas to classify regressions (content tax vs frame scheduling).
