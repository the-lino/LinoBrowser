# WebKit content performance & click path

Load this when changing: `WKWebView` / `BrowserPage`, AdBlock injection or content rules, autofill loaders, environment/fingerprint scripts, mouse/gesture handling, or anything measured by Speedometer / everyday page feel.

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
- Global `css-display-none` scoped to `top-frame` + `document` + `^https?://` in `optimizeSafariRulesJSON` (do **not** coalesce many global selectors into multi-KB strings — that regressed NewsSite).
- Early AdBlock scripts skipping non-`http(s)` frames.
- Autofill **loader** eager-boot only on `input[type=password]` (not newsletter email fields).

**Do not** promote `#$?# … { remove: true }` into every-iframe native early CSS (`partitionExtendedCSS` keeps remove rules on the main-frame extended-css path). `promoteSimpleRemoveRule` may exist for tests/helpers; do not wire it back into the all-frame early path.

Bump `AdBlockMetadata.currentCompilerVersion` when content-rule JSON shape changes so on-disk lists recompile.

### 5. Environment / fingerprint scripts

**Why:** Wrapping `CSSStyleDeclaration.prototype.setProperty` destroys JSC inline caches and blew TodoMVC-jQuery (~1.75×). Keep **fontFamily setter only**; never re-wrap `setProperty`.

Isolation / Intl / Date proxies only run when the Space enables isolation — treat new per-iframe `document_start` work as a Speedometer tax and measure before landing.

## Known trap (document; do not “fix” via chrome)

`masksToBounds = true` on an **ancestor** of `WKWebView` (e.g. `cardClipView`) blocks WindowServer overlay promotion and makes scrolling/interaction feel soft; it also correlates with large Speedometer drops. If this comes up again, fix it only with an **explicit product request** for chrome changes — not as a silent perf side quest. Prefer measuring whether a content-tax change is the real regression first.

## Verification before landing

Run what you touched; for click or content-tax changes run all that apply:

1. `linoTests/BrowserPageHostViewTests` (click routing + feature flags + navigation script checks).
2. Relevant `linoTests/AdBlockEngineTests` (EventTracker patch, sanitize, optimizeSafariRulesJSON, no `__linoAbInteractUntil` in extended-css wrapper).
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
