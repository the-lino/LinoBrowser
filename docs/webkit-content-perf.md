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

- Extended-css **EventTracker reuse** patch (stops “gets worse the longer you browse”).
- Throttle / scroll-defer patches; scroll/wheel quiet window only — **no** pointerdown/mousemove/keydown “interact” markers that defer scans on every click.
- `sanitizeAdvancedRules` stripping unscoped `#?#` / `#$?#` / `#%#` / `#$`.
- `isPathologicalCSSSelectorRule` dropping `*=` / `^=` / `$=` selectors from injected CSS.
- Domain-scoped `css-display-none` rules converted to per-domain URL-trie prefixes (`^[^:]+://+([^:/]+\.)?<domain>[/:]`, `resource-type: ["document"]`), unscoped global `css-display-none` dropped, and non-exact mid-`.*` triggers pruned (after lossless trailing `.*`/`.*$` stripping) in `optimizeSafariRulesJSON`. Keeping `url-filter: "^https?://"` on 5k CSS rules or ~4.5k mid-`.*` rules forces WebKit's `DFABytecodeInterpreter` through 200+ linear `DFACheckpoint` fallback sub-DFAs per subresource load (~120 ms warm / ~1s cold swap stalls on scroll). Also never rewrite `^[^:]+://+` prefixes to `^https?://` — that nearly doubles compiled DFA size (~45 MB → ~79 MB).
- Early AdBlock scripts skipping non-`http(s)` frames.
- `isPathologicalAdvancedRule` / `isPathologicalScriptletCall` stripping hot-prototype Proxy hooks (`WeakMap.prototype`, `Map.prototype`, `Set.prototype`, `Object.prototype`, `Array.prototype`, `Element.prototype.replaceChildren`, `Node.prototype.appendChild`, `Node.prototype.insertBefore`, `prevent-requestAnimationFrame`) and hoisted regex compilation / deduplicated bodies in `trusted-replace-outbound-text`.
- Autofill **loader** eager-boot only on `input[type=password]` (not newsletter email fields) and skipping dedicated challenge hosts (`challenges.cloudflare.com`, `hcaptcha.com`, etc.).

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

- **No global `wheel` listeners.** Never add `window.addEventListener('wheel', ...)` (even `{ passive: true }`) in `LinoBrowserScripts`, autofill, or AdBlock scripts; global wheel listeners force `Document::updateEventRegions()` rounded-rect math every frame (~40% CPU on mutating pages). Use capture-phase `scroll` instead.
- **Safari-parity & WebKit rendering prefs** in `BrowserPage.applyPerformancePreferences(to:)`: `_setHiddenPageDOMTimerThrottlingAutoIncreases: true`, `AcceleratedCompositingForFixedPositionEnabled`, and `ThreadedTimeBasedAnimationsEnabled`. Keep experimental `LayerBasedSVGEngineEnabled` **off** (Safari default) — enabling it triggers deep `RenderLayer::paintForegroundChildrenForSVG` / `paintSVGEventRegion` / `FEGaussianBlurSoftwareApplier` storms on animated SVG avatars (~17–42% idle CPU and ~2× scroll CPU).
- **Scroll-deferred `history.replaceState` sync.** `LinoBrowserScripts` defers `replaceState`-only `'listener'` IPC until `scrollingUntil` expires and skips `extractFaviconHref()` DOM queries on `replaceState`; `TabBrowserPageDelegate` debounces same-host SPA URL updates (`2.0s`) so post-number / chat scroll ticks never churn SwiftData/SQLite mid-scroll.

### 7. Multi-tab memory & database hygiene

**Why:** On 8 GB Macs, unconstrained background `WebContent` processes and unbounded SwiftData history logs push the system into multi-GB swap, turning routine JSC GC and Ember/React updates into multi-second stalls.

Keep:

- **Process-pool isolation & BFCache reclamation:** `setProcessSwapsOnNavigation: true` (Safari PSON — cross-site navigations leave bloated `WebContent` processes behind), `setUsesWebProcessCache: false` (exits evicted/swapped processes immediately instead of lingering 30 min cached), `setSuspendsWebProcessesAggressivelyOnMemoryPressure: true` on all `WKProcessPool`s (`BrowserEngine`), `_clearWebProcessCache` and all-live-tab `_clearBackForwardCache` on memory pressure, and periodic `trimMemoryIfHeavy(isActive:)` trimming (`BrowserPage`) for long-lived SPAs and heavy background tabs.
- **RAM-scaled background tab caps, kernel pressure & PID-deduplicated memory budget** in `TabManager` (`defaultMaxLiveWebViews`, `backgroundMemoryBudgetBytes`, `kern.memorystatus_vm_pressure_level` sustained-pressure polling modeled on Firefox `AvailableMemoryWatcherMac`, PID-deduplicated active-PID-safe budgeting with tiered fallback to aged pinned/fav tabs modeled on Firefox `TabUnloader`, bounded `Tab.savedInteractionState` <= 2 MB for normal tabs only, and rapid OOM crash-reload loop protection in `TabBrowserPageDelegate`).
- **Indexed, coalesced history & periodic pruning:** composite `#Index` on `History`, coalesced `HistoryManager` saves, periodic `DefaultHistoryTransaction` (`ACHANGE`) pruning, and orphaned `UserDefaults` Space key pruning.

## Known traps & engine boundaries

- **Chrome `masksToBounds` (do not "fix" via chrome):** `masksToBounds = true` on an **ancestor** of `WKWebView` (e.g. `cardClipView`) blocks WindowServer overlay promotion and makes scrolling/interaction feel soft; it also correlates with large Speedometer drops. If this comes up again, fix it only with an **explicit product request** for chrome changes — not as a silent perf side quest. Prefer measuring whether a content-tax change is the real regression first.
- **Cold-swap `WKContentRuleList` DFA trap:** A bloated or `DFACheckpoint`-heavy rule list can feel smooth right after compiling while hot in RAM page cache, then stall for ~1s per scroll batch the next day on an 8 GB Mac once scattered sub-DFA pages are swapped out. Always benchmark rule-list changes across diverse URLs (`DFABytecodeInterpreter::interpret`) rather than one repeated host, and never re-enable experimental `LayerBasedSVGEngineEnabled` (off in Safari).
- **Site-side hydration & WebKit heap ceiling:** Non-virtualized infinite-scroll feeds (e.g. Discourse/`linux.do` at ~400 rows / 20k DOM) still exhibit periodic 0.6–3s site-JS spikes inside Ember/Glimmer `renderRoots` during batch appends and reach ~1.3–1.6 GB WebKit footprint (matching stock Safari). When profiling, separate steady-state scroll frames (`p50` ~17–33 ms) and `DFABytecodeInterpreter`/`EventRegion`/Turnstile stacks from site-side XHR/Ember hydration spikes.

## Verification before landing

Run what you touched; for click or content-tax changes run all that apply:

1. `linoTests/BrowserPageHostViewTests` (click routing + feature flags incl. `LayerBasedSVGEngineEnabled == false` + navigation script checks).
2. Relevant `linoTests/AdBlockEngineTests` (EventTracker patch, sanitize, `optimizeSafariRulesJSON` CSS URL-trie / mid-`.*` pruning, no `__linoAbInteractUntil` in extended-css wrapper).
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
