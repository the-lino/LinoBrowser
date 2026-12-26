import ContentBlockerConverter
import FilterEngine
import Foundation
import WebKit

final class AdBlockScriptletRuntime {
    static let shared = AdBlockScriptletRuntime()

    private struct CoreLibsPayload: Decodable {
        struct Entry: Decodable {
            let names: [String]
            let scriptlet: String
        }

        let version: String
        let scriptlets: [Entry]
    }

    private let lock = NSLock()
    private var scriptletsByName: [String: String]?
    private var scriptletsVersion: String = "2.3.1"
    private var cachedExtendedCSSSource: String?
    private static let simpleUpwardRegex = try! NSRegularExpression(pattern: #":upward\(([1-9]\d*)\)\s*$"#)

    /// Preloads bundled scriptlet definitions and patched extended-CSS runtime off the main thread.
    func prewarm() {
        _ = ensureScriptletsLoaded()
        _ = extendedCSSSource()
    }

    private func ensureScriptletsLoaded() -> (version: String, map: [String: String]) {
        lock.lock()
        if let scriptletsByName {
            let version = scriptletsVersion
            lock.unlock()
            return (version, scriptletsByName)
        }
        lock.unlock()

        var loadedMap: [String: String] = [:]
        var loadedVersion = "2.3.1"

        if let gzData = AdBlockStorage.loadBundledAdBlockResource(named: "scriptlets.corelibs", extension: "json.gz"),
           let jsonData = AdBlockStorage.gunzip(gzData),
           let payload = try? JSONDecoder().decode(CoreLibsPayload.self, from: jsonData)
        {
            loadedVersion = payload.version
            for entry in payload.scriptlets {
                let patchedScriptlet = Self.applyScriptletPerformancePatches(to: entry.scriptlet)
                for name in entry.names {
                    loadedMap[name] = patchedScriptlet
                }
            }
        }

        lock.lock()
        scriptletsByName = loadedMap
        scriptletsVersion = loadedVersion
        lock.unlock()
        return (loadedVersion, loadedMap)
    }

    private func extendedCSSSource() -> String? {
        lock.lock()
        if let cachedExtendedCSSSource {
            lock.unlock()
            return cachedExtendedCSSSource
        }
        lock.unlock()

        guard let data = AdBlockStorage.loadBundledAdBlockResource(named: "extended-css.min", extension: "js"),
              let rawSource = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        let source = Self.applyExtendedCSSPerformancePatches(to: rawSource)

        lock.lock()
        cachedExtendedCSSSource = source
        lock.unlock()
        return source
    }

    /// Throttles high-frequency AdGuard scriptlet MutationObservers across all complex sites
    /// (e.g. Reddit `remove-class`/`hide-in-shadow-dom` at 20ms, YouTube/Zhihu `trusted-click-element`):
    /// raises the 20ms DOM observer throttle to 600ms, skips callbacks during active scroll/wheel,
    /// and hoists `toRegExp` compilation out of `trusted-replace-outbound-text`'s per-call hot path.
    static func applyScriptletPerformancePatches(to rawScriptlet: String) -> String {
        var patched = rawScriptlet
        patched = patched.replacingOccurrences(
            of: #"((function(){disconnect(),t(),connect()}),20)"#,
            with: #"((function(){var _s=window.__linoAbScrollUntil||0;if(_s&&performance.now()<_s)return;disconnect(),t(),connect()}),600)"#
        )
        patched = patched.replacingOccurrences(
            of: #"var bridgeObserver=new MutationObserver((function(mutations){triggerMainObserver(),"#,
            with: #"var bridgeObserver=new MutationObserver((function(mutations){var _s=window.__linoAbScrollUntil||0;if(_s&&performance.now()<_s)return;triggerMainObserver(),"#
        )
        // Gate and coalesce the 3 node-text/element MutationObserver scriptlets (`remove-node-text`,
        // `trusted-create-element`, `trusted-replace-node-text`) inside the existing comma-separated `var`
        // declaration (no nested `var` keyword), and honor permanent disconnects / upstream's 10s timeout.
        patched = patched.replacingOccurrences(
            of: #"o=new MutationObserver((function(n,o){o.disconnect(),e(n,o),o.observe(document.documentElement,t)}));o.observe(document.documentElement,t),"number"==typeof n&&setTimeout((function(){return o.disconnect()}),n)"#,
            with: #"_linoNT=null,_linoNRecs=[],_linoNDead=!1,_linoNStop=function(){_linoNDead=!0;if(_linoNT!==null){clearTimeout(_linoNT);_linoNT=null;}_linoNRecs.length=0;o.disconnect();},o=new MutationObserver((function(n,obs){if(_linoNDead)return;if(n&&n.length&&_linoNRecs.length<128){for(var _i=0;_i<n.length&&_linoNRecs.length<128;_i++)_linoNRecs.push(n[_i]);}if(_linoNT!==null)return;var _run=function(){_linoNT=null;if(_linoNDead){_linoNRecs.length=0;return;}var _s2=window.__linoAbScrollUntil||0,_n2=performance.now();if(_s2&&_n2<_s2){_linoNT=window.setTimeout(_run,Math.max(200,Math.ceil(_s2-_n2)+80));return;}var _batch=_linoNRecs.splice(0,_linoNRecs.length);if(!_batch.length)return;obs.disconnect();try{e(_batch,{disconnect:_linoNStop,observe:obs.observe.bind(obs),takeRecords:obs.takeRecords.bind(obs)});}finally{if(!_linoNDead)obs.observe(document.documentElement,t);}};var _s=window.__linoAbScrollUntil||0,_now=performance.now(),_delay=(_s&&_now<_s)?Math.max(250,Math.ceil(_s-_now)+80):250;_linoNT=window.setTimeout(_run,_delay)}));o.observe(document.documentElement,t),"number"==typeof n&&setTimeout(_linoNStop,n)"#
        )
        // Hoist RegExp compilation out of trusted-replace-outbound-text's per-decode apply trap.
        patched = patched.replacingOccurrences(
            of: #"logDecodedContent=!!decodeMethod&&!!logContent,isMatchingSuspended=!1,"#,
            with: #"logDecodedContent=!!decodeMethod&&!!logContent,_linoCompiledRe=textToReplace?toRegExp(textToReplace):null,isMatchingSuspended=!1,"#
        )
        patched = patched.replacingOccurrences(
            of: #"var patternRegexp=toRegExp(textToReplace),modifiedContent=textToReplace||logDecodedContent?decodeAndReplaceContent(result,patternRegexp,replacement,decodeMethod,logContent):result;"#,
            with: #"if(!result.length){isMatchingSuspended=!1;return result}var patternRegexp=_linoCompiledRe||toRegExp(textToReplace),modifiedContent=textToReplace||logDecodedContent?decodeAndReplaceContent(result,patternRegexp,replacement,decodeMethod,logContent):result;"#
        )
        return patched
    }

    private static let blockedScriptletHotTargets: [String] = [
        "WeakMap.prototype",
        "Map.prototype",
        "Set.prototype",
        "Object.prototype",
        "Array.prototype",
        "Element.prototype.replaceChildren",
        "Node.prototype.appendChild",
        "Node.prototype.insertBefore"
    ]

    /// Defense-in-depth runtime filter mirroring `AdBlockFilterUpdater.isPathologicalAdvancedRule`.
    static func isPathologicalScriptletCall(name: String, args: [String]) -> Bool {
        if name == "prevent-requestAnimationFrame" {
            return true
        }
        if let firstArg = args.first {
            for target in blockedScriptletHotTargets where firstArg.contains(target) {
                return true
            }
        }
        return false
    }

    /// Reduces main-thread overhead of `extended-css.min.js` on complex React/SPA timelines (e.g. X, Reddit, YouTube, Bilibili, Weibo):
    /// 1. **Critical:** reuse a single `EventTracker` across MutationObserver callbacks (listener leak).
    /// 2. Raises scan throttle, defers scans while scrolling/wheeling, and applies adaptive execution-time backoff on large DOMs.
    /// 3. Dedupes `affectedElements.rules` pushes, prunes disconnected nodes in O(1) via `Set`, and disables per-node style MutationObservers (`jr`).
    /// 4. Stops observing `id`/`class` attribute mutations; trims high-frequency EventTracker listeners.
    static func applyExtendedCSSPerformancePatches(to rawSource: String) -> String {
        var patched = rawSource
        // Upstream leak: every mutation does `const r=new Mr; ... e.eventTracker=r` and never stops the previous
        // tracker. Reuse one instance and disconnect the MutationObserver once a scan is scheduled so
        // continuous infinite-scroll DOM churn stops firing MutationObserver until the scan finishes.
        patched = patched.replacingOccurrences(
            of: #"const r=new Mr;r.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||(e.eventTracker=r,e.scheduler.run())"#,
            with: #"if(!e.eventTracker)e.eventTracker=new Mr;e.eventTracker.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||(Dr(e),e.scheduler.run())"#
        )
        patched = patched.replacingOccurrences(
            of: #"e(Ir,"THROTTLE_DELAY_MS",150);"#,
            with: #"e(Ir,"THROTTLE_DELAY_MS",1200);"#
        )
        // Defer full-DOM rescans while scrolling or hidden (resuming via one-shot visibilitychange so
        // domMutationObserver disconnected by Dr(e) always re-attaches when a background tab becomes visible),
        // yield to idle time, and apply adaptive backoff when a scan exceeds 12ms.
        patched = patched.replacingOccurrences(
            of: #"executeCallback(){this.lastRunTime=performance.now(),Ar(this.timerId)&&(clearTimeout(this.timerId),delete this.timerId),this.callback()}"#,
            with: #"executeCallback(){var _self=this,_deferHidden=function(){Ar(_self.timerId)&&(clearTimeout(_self.timerId),delete _self.timerId);if(!_self._linoVisHooked){_self._linoVisHooked=!0;var _onVis=function(){if(!document.hidden){document.removeEventListener("visibilitychange",_onVis);_self._linoVisHooked=!1;_self.executeCallback()}};document.addEventListener("visibilitychange",_onVis)}};if(document.hidden){_deferHidden();return}var _now=performance.now(),_s=window.__linoAbScrollUntil||0,_cool=_self._linoNextAt||0,_wait=Math.max(_s,_cool);if(_wait&&_now<_wait){_self.timerId=window.setTimeout(_self.executeCallback,Math.max(120,_wait-_now));return}_self.lastRunTime=_now,Ar(_self.timerId)&&(clearTimeout(_self.timerId),delete _self.timerId);var _run=function(){if(document.hidden){_deferHidden();return}var _t0=performance.now();_self.callback();var _dt=performance.now()-_t0;if(_dt>12){_self._linoNextAt=performance.now()+Math.min(30000,Math.round(_dt*120))}};if(typeof window.requestIdleCallback==="function"){window.requestIdleCallback(function(_d){var _n2=performance.now(),_s2=window.__linoAbScrollUntil||0;if((_s2&&_n2<_s2)||(_d&&!_d.didTimeout&&_d.timeRemaining()<8)){_self.timerId=window.setTimeout(_self.executeCallback,Math.max(250,_s2-_n2));return}_run()},{timeout:6000})}else{_run()}}"#
        )
        // Replace O(N*M) `affectedElements.find(...)` with an O(1) WeakMap index and avoid `push.apply` stack overflow on huge matches.
        patched = patched.replacingOccurrences(
            of: #"if(n.forEach((r=>{let s=(o=e.affectedElements,n=r,o.find((e=>e.node===n)));var o,n;if(s)s.rules.push(t),_r(e,s);else{const o=r.style.cssText;s={node:r,rules:[t],originalStyle:o,protectionObserver:null},_r(e,s),e.affectedElements.push(s)}})),r&&s){"#,
            with: #"const _am=e._linoAffectedMap||(e._linoAffectedMap=new WeakMap);if(n.forEach((r=>{let s=_am.get(r);if(s){if(-1===s.rules.indexOf(t))s.rules.push(t);_r(e,s);}else{const o=r.style.cssText;s={node:r,rules:[t],originalStyle:o,protectionObserver:null},_am.set(r,s),_r(e,s),e.affectedElements.push(s)}})),r&&s){"#
        )
        patched = patched.replacingOccurrences(
            of: #"Array.prototype.push.apply(t,s),"#,
            with: #"for(let _pi=0;_pi<s.length;_pi+=1)t.push(s[_pi]);"#
        )
        // Replace O(N^2) `t.includes(s.node)` with O(1) Set lookup, prune detached nodes, and keep `_linoAffectedMap` in sync on revert.
        patched = patched.replacingOccurrences(
            of: #"let r=e.affectedElements.length;for(;r;){const s=e.affectedElements[r-1];if(!s)break;t.includes(s.node)?"#,
            with: #"const _ts=new Set(t);const _am2=e._linoAffectedMap;let r=e.affectedElements.length;for(;r;){const s=e.affectedElements[r-1];if(!s)break;if(!s.node||!s.node.isConnected){if(_am2&&s.node)_am2.delete(s.node);e.affectedElements.splice(r-1,1);r-=1;continue}_ts.has(s.node)?"#
        )
        patched = patched.replacingOccurrences(
            of: #":(Gr(s),e.affectedElements.splice(r-1,1))"#,
            with: #":(Gr(s),_am2&&s.node&&_am2.delete(s.node),e.affectedElements.splice(r-1,1))"#
        )
        // Per-hidden-node style MutationObservers are extremely expensive on ad-heavy feeds.
        patched = patched.replacingOccurrences(
            of: #"s.protectionObserver||(s.protectionObserver=jr(s.node,s.rules))"#,
            with: #"s.protectionObserver||(s.protectionObserver=null)"#
        )
        // Reuse a single domMutationObserver instance across scan cycles instead of allocating a new MutationObserver each time.
        patched = patched.replacingOccurrences(
            of: #"e.domMutationObserver=new vt.MutationObserver((t=>{"#,
            with: #"e.domMutationObserver||(e.domMutationObserver=new vt.MutationObserver((t=>{"#
        )
        patched = patched.replacingOccurrences(
            of: #"),e.domMutationObserver.observe(document,{childList:!0,subtree:!0,attributes:!0,attributeFilter:["id","class"]})"#,
            with: #")),e.domMutationObserver.observe(document,{childList:!0,subtree:!0})"#
        )
        patched = patched.replacingOccurrences(
            of: #"Cr=["keydown","keypress","keyup","auxclick","click","contextmenu","dblclick","mousedown","mouseenter","mouseleave","mousemove","mouseover","mouseout","mouseup","pointerlockchange","pointerlockerror","select","wheel"]"#,
            with: #"Cr=["click","keydown"]"#
        )
        patched = patched.replacingOccurrences(
            of: #"this.trackedEvents.forEach((e=>{document.documentElement.addEventListener(e,this.trackEvent,!0)}))"#,
            with: #"this.trackedEvents.forEach((e=>{document.documentElement.addEventListener(e,this.trackEvent,{capture:!0,passive:!0})}))"#
        )
        patched = patched.replacingOccurrences(
            of: #"this.trackedEvents.forEach((e=>{document.documentElement.removeEventListener(e,this.trackEvent,!0)}))"#,
            with: #"this.trackedEvents.forEach((e=>{document.documentElement.removeEventListener(e,this.trackEvent,{capture:!0})}))"#
        )
        return patched
    }

    /// Rewrites simple trailing `:upward(N)` selectors into native `:has()` so WebKit can hide ads
    /// without loading the ExtendedCss JS runtime (notably YouTube's single `:upward(2)` rule).
    static func rewriteSimpleUpwardSelector(_ selector: String) -> String? {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsRange = NSRange(trimmed.startIndex ..< trimmed.endIndex, in: trimmed)
        guard let match = simpleUpwardRegex.firstMatch(in: trimmed, options: [], range: nsRange),
              let upwardRange = Range(match.range, in: trimmed)
        else {
            return nil
        }
        let nString = trimmed[upwardRange]
            .dropFirst(":upward(".count)
            .prefix(while: { $0.isNumber })
        guard let n = Int(nString), (1...3).contains(n) else { return nil }
        let head = String(trimmed[..<upwardRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return nil }
        // Require a trailing `Parent > Subject` so the DOM parent chain is explicit.
        guard let gt = head.range(of: ">", options: .backwards) else { return nil }
        let subject = head[gt.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let left = head[..<gt.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty, !subject.contains(" "), !left.isEmpty else { return nil }
        let compounds = left.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        // Need the host (Nth ancestor) plus (N-1) intermediate compounds before `> subject`.
        guard compounds.count >= n else { return nil }
        let hostIndex = compounds.count - n
        let prefix = compounds[..<hostIndex].joined(separator: " ")
        let host = compounds[hostIndex]
        var chain = Array(compounds[(hostIndex + 1)...])
        chain.append(subject)
        let hasInner = chain.joined(separator: " > ")
        if prefix.isEmpty {
            return "\(host):has(> \(hasInner))"
        }
        return "\(prefix) \(host):has(> \(hasInner))"
    }

    /// Returns `true` when an extended-CSS entry only uses standard CSS (such as native `:has()` / `:not()` / `:is()`
    /// supported natively by WebKit) and does not require the JavaScript `ExtendedCss` runtime.
    static func isNativeCompatibleCSS(_ rule: String) -> Bool {
        let lower = rule.lowercased()
        let nonStandardTokens = [
            ":contains(",
            ":-abp-",
            ":has-text(",
            ":upward(",
            ":matches-css",
            ":matches-attr",
            ":matches-property",
            ":matches-path",
            ":xpath(",
            ":nth-ancestor(",
            ":remove(",
            "remove:",
            "[-ext-",
            ":if(",
            ":if-not(",
            ":watch-attr"
        ]
        return !nonStandardTokens.contains(where: { lower.contains($0) })
    }

    /// Rewrites pure visual `#$?# <selector> { remove: true; }` rules into native CSS hiding rules
    /// so pages with no `:contains` / `:matches-css` rules skip loading `extended-css.min.js` completely.
    static func promoteSimpleRemoveRule(_ rule: String) -> String? {
        guard let openBrace = rule.firstIndex(of: "{"),
              let closeBrace = rule.lastIndex(of: "}"),
              openBrace < closeBrace
        else {
            return nil
        }
        let body = rule[rule.index(after: openBrace)..<closeBrace]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        guard body == "remove:true" || body == "remove:true;" else {
            return nil
        }
        let selector = rule[..<openBrace].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty, isNativeCompatibleCSS(selector) else {
            return nil
        }
        let nonVisualTags = ["style", "script", "link", "meta", "title", "base"]
        for rawPart in selector.split(separator: ",") {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if nonVisualTags.contains(where: { tag in
                part == tag || part.hasPrefix("\(tag)[") || part.hasPrefix("\(tag)#") || part.hasPrefix("\(tag).")
            }) {
                return nil
            }
        }
        return "\(selector) { display: none !important; }"
    }

    func lookupScriptlet(named name: String) -> String? {
        ensureScriptletsLoaded().map[name]
    }

    func buildUserScript(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> WKUserScript? {
        let source = buildScriptSource(for: configuration, pageURL: pageURL)
        guard let source, !source.isEmpty else { return nil }
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
    }

    private func partitionExtendedCSS(_ extendedCss: [String]) -> (nativeCSS: [String], jsOnlyExtended: [String]) {
        guard !extendedCss.isEmpty else { return ([], []) }
        var nativeCSS: [String] = []
        var jsOnly: [String] = []
        for rule in extendedCss {
            let candidate = Self.rewriteSimpleUpwardSelector(rule) ?? rule
            // Keep remove:{true} rules on the main-frame extended-css path. Promoting them into
            // every-iframe document_start CSS was a Speedometer regression (more StyleResolver work).
            if Self.isNativeCompatibleCSS(candidate) {
                nativeCSS.append(candidate)
            } else {
                jsOnly.append(candidate)
            }
        }
        return (nativeCSS, jsOnly)
    }

    /// Splits early scriptlets/CSS (`atDocumentStart`) from heavy extended-CSS (`atDocumentEnd`,
    /// main-frame-only) so iframes never parse `extended-css.min.js` and FCP is never blocked.
    func buildUserScripts(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> (scripts: [WKUserScript], fingerprint: String)? {
        let partitioned = partitionExtendedCSS(configuration.extendedCss)
        let earlySource = buildEarlyScriptSource(
            for: configuration,
            promotedNativeCSS: partitioned.nativeCSS,
            pageURL: pageURL
        )
        let extendedCSSScriptSource = buildExtendedCSSScriptSource(jsOnlyExtended: partitioned.jsOnlyExtended)

        var scripts: [WKUserScript] = []
        var fingerprintParts: [String] = []

        if let earlySource, !earlySource.isEmpty {
            scripts.append(
                WKUserScript(
                    source: earlySource,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false,
                    in: .page
                )
            )
            fingerprintParts.append(AdBlockStorage.shortHash(of: earlySource))
        }

        if let extendedCSSScriptSource, !extendedCSSScriptSource.isEmpty {
            scripts.append(
                WKUserScript(
                    source: extendedCSSScriptSource,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true,
                    in: .page
                )
            )
            fingerprintParts.append(AdBlockStorage.shortHash(of: extendedCSSScriptSource))
        }

        guard !scripts.isEmpty else { return nil }
        return (scripts, fingerprintParts.joined(separator: ":"))
    }

    func buildScriptSource(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> String? {
        let partitioned = partitionExtendedCSS(configuration.extendedCss)
        var blocks: [String] = []
        if let early = buildEarlyScriptSource(
            for: configuration,
            promotedNativeCSS: partitioned.nativeCSS,
            pageURL: pageURL
        ) {
            blocks.append(early)
        }
        if let ext = buildExtendedCSSScriptSource(jsOnlyExtended: partitioned.jsOnlyExtended) {
            blocks.append(ext)
        }
        guard !blocks.isEmpty else { return nil }
        return blocks.joined(separator: "\n")
    }

    private func buildEarlyScriptSource(
        for configuration: WebExtension.Configuration,
        promotedNativeCSS: [String],
        pageURL: URL
    ) -> String? {
        let combinedCSS = configuration.css + promotedNativeCSS
        let hasCSS = !combinedCSS.isEmpty
        let hasScriptlets = !configuration.scriptlets.isEmpty
        guard hasCSS || hasScriptlets else { return nil }

        var blocks: [String] = []
        let domainName = pageURL.host ?? ""

        // 1. Scriptlets (run synchronously at document_start, only matched functions included and deduplicated)
        if hasScriptlets {
            let (version, map) = ensureScriptletsLoaded()
            var fnDecls: [String] = []
            var fnVarByBody: [String: String] = [:]
            var scriptletCalls: [String] = []
            for item in configuration.scriptlets {
                if Self.isPathologicalScriptletCall(name: item.name, args: item.args) {
                    continue
                }
                guard let fnBody = map[item.name] else { continue }
                let sourceObj: [String: Any] = [
                    "name": item.name,
                    "args": item.args,
                    "verbose": false,
                    "engine": "lino",
                    "version": version,
                    "domainName": domainName,
                    "uniqueId": "lino-\(item.name)"
                ]
                guard let sourceJSON = Self.jsonString(sourceObj),
                      let argsJSON = Self.jsonString(item.args)
                else { continue }

                let fnVar: String
                if let existing = fnVarByBody[fnBody] {
                    fnVar = existing
                } else {
                    fnVar = "__linoS\(fnDecls.count)"
                    fnVarByBody[fnBody] = fnVar
                    fnDecls.append("var \(fnVar)=(\(fnBody));")
                }

                scriptletCalls.append(
                    "try { \(fnVar)(\(sourceJSON), \(argsJSON)); } catch (_) {}"
                )
            }
            if !scriptletCalls.isEmpty {
                // Only attach a capture-phase `scroll` listener when at least one matched scriptlet uses
                // `__linoAbScrollUntil`; ~85% of scriptlets (one-shot property/constant patches) have no observer.
                let needsScrollHook = fnDecls.contains(where: { $0.contains("__linoAbScrollUntil") })
                if needsScrollHook {
                    blocks.append("""
                    if (!window.__linoAbScrollHooked) {
                        window.__linoAbScrollHooked = true;
                        window.__linoAbScrollUntil = 0;
                        var __linoMarkScroll = function () { var _n = performance.now(); if (_n + 1000 > window.__linoAbScrollUntil) window.__linoAbScrollUntil = _n + 1400; };
                        window.addEventListener('scroll', __linoMarkScroll, { capture: true, passive: true });
                    }
                    """)
                }
                blocks.append(fnDecls.joined(separator: "\n"))
                blocks.append(scriptletCalls.joined(separator: "\n"))
            }
        }

        // 2. Standard CSS hiding, native `:has()`, & cssInject rules
        if hasCSS {
            let cssRules = Self.normalizeCSSRules(combinedCSS)
            if !cssRules.isEmpty, let cssText = Self.jsonStringLiteral(cssRules.joined(separator: "\n")) {
                blocks.append("""
                (function () {
                    var cssText = \(cssText);
                    function injectStyle() {
                        var root = document.head || document.documentElement;
                        if (!root) return false;
                        if (document.getElementById('__lino-ab-css')) return true;
                        var style = document.createElement('style');
                        style.id = '__lino-ab-css';
                        style.textContent = cssText;
                        root.appendChild(style);
                        return true;
                    }
                    if (!injectStyle()) {
                        var obs = new MutationObserver(function () {
                            if (injectStyle()) obs.disconnect();
                        });
                        obs.observe(document, { childList: true });
                    }
                })();
                """)
            }
        }

        guard !blocks.isEmpty else { return nil }
        return """
        (function () {
            var protocol = location.protocol;
            if (protocol !== 'http:' && protocol !== 'https:') return;
        \(blocks.joined(separator: "\n"))
        })();
        """
    }

    private func buildExtendedCSSScriptSource(
        jsOnlyExtended: [String]
    ) -> String? {
        guard !jsOnlyExtended.isEmpty,
              let extLib = extendedCSSSource()
        else {
            return nil
        }

        let extRules = Self.normalizeCSSRules(jsOnlyExtended)
        guard !extRules.isEmpty, let extRulesJSON = Self.jsonString(extRules) else {
            return nil
        }

        return """
        (function () {
            if (window !== window.top) return;
            var protocol = location.protocol;
            if (protocol !== 'http:' && protocol !== 'https:') return;
            if (!window.__linoAbScrollHooked) {
                window.__linoAbScrollHooked = true;
                window.__linoAbScrollUntil = 0;
                var markScroll = function () { var _n = performance.now(); if (_n + 1000 > window.__linoAbScrollUntil) window.__linoAbScrollUntil = _n + 1400; };
                window.addEventListener('scroll', markScroll, { capture: true, passive: true });
            }
            var rules = \(extRulesJSON);
            function applyExt() {
                try {
                    \(extLib)
                    if (typeof ExtendedCss !== 'undefined') {
                        var ext = new ExtendedCss({ cssRules: rules });
                        ext.apply();
                    }
                } catch (_) {}
            }
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', applyExt, { once: true });
            } else {
                applyExt();
            }
        })();
        """
    }

    private static func normalizeCSSRules(_ entries: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(entries.count)
        for entry in entries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Drop unbucketable attribute-substring selectors that force WebKit StyleResolver to scan
            // every matching tag on each style recalc (catastrophic on React/jQuery Speedometer suites).
            if isPathologicalCSSSelectorRule(trimmed) {
                continue
            }
            if trimmed.contains("{") {
                result.append(trimmed)
            } else {
                result.append("\(trimmed) { display: none !important; }")
            }
        }
        return result
    }

    /// True for rules whose selectors cannot be hashed into `#id`/`.class` buckets or trigger expensive
    /// WebKit `StyleResolver` / `:has()` invalidations on growing SPAs.
    static func isPathologicalCSSSelectorRule(_ rule: String) -> Bool {
        let selectorPart: Substring
        if let brace = rule.firstIndex(of: "{") {
            selectorPart = rule[..<brace]
        } else {
            selectorPart = Substring(rule)
        }
        for rawSelector in selectorPart.split(separator: ",") {
            let selector = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selector.isEmpty else { continue }
            if selector.contains("*=") || selector.contains("^=") || selector.contains("$=") {
                return true
            }
        }
        return false
    }

    private static func jsonStringLiteral(_ string: String) -> String? {
        guard let data = try? JSONEncoder().encode(string) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func jsonString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let str = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return str
    }
}
