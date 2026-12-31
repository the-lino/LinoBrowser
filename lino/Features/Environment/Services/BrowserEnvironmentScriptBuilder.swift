import Foundation

enum BrowserEnvironmentScriptBuilder {
    private static let cacheLock = NSLock()
    private static var scriptSourceCache: [String: String] = [:]

    static func userScripts(
        for settings: SpaceEnvironmentSettings,
        fingerprintSeed: UInt32? = nil,
        nativeTimeZoneApplied: Bool = false
    ) -> [BrowserUserScript] {
        guard settings.isIsolationEnabled else { return [] }
        let source = buildScriptSource(
            for: settings,
            fingerprintSeed: fingerprintSeed,
            nativeTimeZoneApplied: nativeTimeZoneApplied
        )
        guard !source.isEmpty else { return [] }
        return [
            BrowserUserScript(
                name: "lino-space-environment",
                source: source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        ]
    }

    static func buildScriptSource(
        for settings: SpaceEnvironmentSettings,
        fingerprintSeed: UInt32? = nil,
        nativeTimeZoneApplied: Bool = false
    ) -> String {
        guard settings.isIsolationEnabled else { return "" }

        let preset = settings.effectivePreset
        let timezone = settings.effectiveTimezone
        let languages = settings.effectiveLanguages
        let activeSeed: UInt32? = (fingerprintSeed ?? 0) != 0 ? fingerprintSeed : nil
        let primaryLanguage = languages?.first?.lowercased() ?? ""
        let filterChineseFonts = settings.fontIsolationEnabled && !primaryLanguage.hasPrefix("zh")
        let needsWebGLPatch = preset.map {
            $0.webglVendor != "Apple Inc." || $0.webglRenderer != "Apple GPU"
        } ?? false

        var compactPayload: [String: Any] = [
            "preventWebRTCLeak": settings.preventWebRTCLeak
        ]
        if let preset {
            compactPayload["hardwareConcurrency"] = preset.hardwareConcurrency
            if needsWebGLPatch {
                compactPayload["webglVendor"] = preset.webglVendor
                compactPayload["webglRenderer"] = preset.webglRenderer
            }
        }
        // Skip JS Date/Intl timezone monkey-patching when the host zone matches OR WKProcessPool natively overrode it.
        let timezoneNeedsPatch = !nativeTimeZoneApplied
            && (timezone.map { $0 != TimeZone.current.identifier } ?? false)
        if let timezone, timezoneNeedsPatch {
            compactPayload["timezone"] = timezone
        }
        if let languages {
            compactPayload["languages"] = languages
        }
        if let acceptLanguage = settings.acceptLanguageHeader {
            compactPayload["acceptLanguage"] = acceptLanguage
        }
        if let activeSeed {
            compactPayload["fpSeed"] = activeSeed
        }
        guard let jsonData = try? JSONSerialization.data(
            withJSONObject: compactPayload,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return ""
        }

        let cacheKey = (nativeTimeZoneApplied ? "ntz1:" : "ntz0:")
            + (filterChineseFonts ? "fc1:" : "fc0:")
            + jsonString
        cacheLock.lock()
        if let cached = scriptSourceCache[cacheKey] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let built = buildScriptTemplate(
            jsonString: jsonString,
            hasPreset: preset != nil,
            needsWebGLPatch: needsWebGLPatch,
            hasLanguages: (languages?.isEmpty == false),
            hasTimezone: timezoneNeedsPatch,
            hasFpSeed: activeSeed != nil,
            filterChineseFonts: filterChineseFonts,
            preventWebRTCLeak: settings.preventWebRTCLeak
        )
        cacheLock.lock()
        if scriptSourceCache.count > 64 {
            scriptSourceCache.removeAll()
        }
        scriptSourceCache[cacheKey] = built
        cacheLock.unlock()
        return built
    }

    /// Everything lives in `install(win, realURL, force)` so the same code can be replayed into
    /// same-origin about:blank iframes (from the parent) and into dedicated Workers (via a blob bootstrap).
    /// Its only free variables are `cfg`, `rawFnToString`, `nativeSources` and `install`.
    private static func buildScriptTemplate(
        jsonString: String,
        hasPreset: Bool,
        needsWebGLPatch: Bool,
        hasLanguages: Bool,
        hasTimezone: Bool,
        hasFpSeed: Bool,
        filterChineseFonts: Bool,
        preventWebRTCLeak: Bool
    ) -> String {
        var sections: [String] = []
        let hasWorkerObservableChanges = hasPreset || hasLanguages || hasTimezone || hasFpSeed || filterChineseFonts

        sections.append("""
        (function() {
            'use strict';
            if (window !== window.top && location.protocol === 'file:') return;
            // Exempt dedicated human-verification challenge frames (and nested about:blank / srcdoc
            // sandbox frames they spawn, e.g. Cloudflare Turnstile workers) from JS monkey-patching
            // (native WebKit proxy, storage isolation, process-pool timezone, UA, ICE filtering, and
            // font isolation still apply).
            try {
                const __isChl = (h, p) => /(?:^|\\.)(?:challenges\\.cloudflare\\.com|hcaptcha\\.com|recaptcha\\.net|arkoselabs\\.com|funcaptcha\\.com|geetest\\.com|captcha-delivery\\.com|awswaf\\.com)$/.test(h)
                    || (h === 'www.google.com' && p.indexOf('/recaptcha/') === 0);
                let __h = (location.hostname || '').toLowerCase();
                let __p = (location.pathname || '').toLowerCase();
                if (__isChl(__h, __p)) {
                    return;
                }
                if (!__h && window !== window.top) {
                    let __cur = window;
                    try {
                        while (!__h && __cur.parent && __cur.parent !== __cur) {
                            __cur = __cur.parent;
                            __h = (__cur.location.hostname || '').toLowerCase();
                            __p = (__cur.location.pathname || '').toLowerCase();
                        }
                    } catch (_) {}
                    if (__h && __isChl(__h, __p)) return;
                    if (!__h && document.referrer) {
                        try {
                            const __u = new URL(document.referrer);
                            if (__isChl(__u.hostname.toLowerCase(), __u.pathname.toLowerCase())) return;
                        } catch (_) {}
                    }
                    const __ao = location.ancestorOrigins;
                    if (__ao && __ao.length) {
                        for (let i = 0; i < __ao.length; i++) {
                            try {
                                const __u = new URL(__ao[i]);
                                if (__isChl(__u.hostname.toLowerCase(), '')) return;
                            } catch (_) {}
                        }
                    }
                }
            } catch (_) {}
            const cfg = \(jsonString);
            const rawFnToString = Function.prototype.toString;
            // Shared across same-origin iframes adopted from this parent so cross-realm toString checks and blob Workers stay consistent.
            const nativeSources = new WeakMap();
            const blobByURL = new Map();
            let blobTotalBytes = 0;
            const install = (win, realURL, force) => {
                let FnProto;
                try {
                    FnProto = win.Function.prototype;
                    // A realm whose toString is already non-native was patched by its own copy of this script.
                    if (!force && !/\\[native code\\]\\s*\\}\\s*$/.test(rawFnToString.call(FnProto.toString))) return;
                } catch (_) { return; }

                const slice = (a) => Array.prototype.slice.call(a);
                const sourceOf = (orig) => {
                    const known = nativeSources.get(orig);
                    return known !== undefined ? known : rawFnToString.call(orig);
                };
                const realmToString = FnProto.toString;
                // Find the highest same-origin ancestor once so nested about:blank iframes inside cross-origin
                // iframes (e.g. Turnstile) delegate to their own same-origin parent without cross-origin SecurityErrors.
                let sameOriginRoot = win;
                try {
                    while (sameOriginRoot.parent && sameOriginRoot.parent !== sameOriginRoot) {
                        if (sameOriginRoot.parent.Function) sameOriginRoot = sameOriginRoot.parent;
                        else break;
                    }
                } catch (_) {}
                const delegateRoot = sameOriginRoot !== win ? sameOriginRoot : null;
                let inRootFallback = false;
                const patchedToString = ({ toString() {
                    const src = nativeSources.get(this);
                    if (src !== undefined) return src;
                    if (!inRootFallback && delegateRoot) {
                        inRootFallback = true;
                        try {
                            return delegateRoot.Function.prototype.toString.call(this);
                        } catch (_) {} finally {
                            inRootFallback = false;
                        }
                    }
                    return realmToString.call(this);
                } }).toString;
                nativeSources.set(patchedToString, sourceOf(realmToString));
                try { Object.setPrototypeOf(patchedToString, FnProto); } catch (_) {}
                try {
                    Object.defineProperty(FnProto, 'toString', {
                        value: patchedToString, writable: true, enumerable: false, configurable: true
                    });
                } catch (_) {}

                // Wrappers are method-shorthand functions: no `prototype`, native name/length, native toString.
                const wrapNative = (orig, impl) => {
                    const name = orig.name;
                    const fn = ({ [name]() { return impl.apply(this, arguments); } })[name];
                    try { Object.defineProperty(fn, 'length', { value: orig.length, configurable: true }); } catch (_) {}
                    try { Object.setPrototypeOf(fn, FnProto); } catch (_) {}
                    try { nativeSources.set(fn, sourceOf(orig)); } catch (_) {}
                    return fn;
                };
                const findOwner = (obj, prop) => {
                    let o = obj;
                    while (o && !Object.prototype.hasOwnProperty.call(o, prop)) o = Object.getPrototypeOf(o);
                    return o;
                };
                const patchMethod = (obj, prop, makeImpl) => {
                    const owner = obj && findOwner(obj, prop);
                    if (!owner) return;
                    const d = Object.getOwnPropertyDescriptor(owner, prop);
                    if (!d || typeof d.value !== 'function') return;
                    try {
                        Object.defineProperty(owner, prop, {
                            value: wrapNative(d.value, makeImpl(d.value)),
                            writable: d.writable, enumerable: d.enumerable, configurable: true
                        });
                    } catch (_) {}
                };
                const patchAccessor = (obj, prop, makeGet, makeSet) => {
                    const owner = obj && findOwner(obj, prop);
                    if (!owner) return;
                    const d = Object.getOwnPropertyDescriptor(owner, prop);
                    if (!d || typeof d.get !== 'function') return;
                    try {
                        Object.defineProperty(owner, prop, {
                            get: makeGet ? wrapNative(d.get, makeGet(d.get)) : d.get,
                            set: (makeSet && d.set) ? wrapNative(d.set, makeSet(d.set)) : d.set,
                            enumerable: d.enumerable, configurable: true
                        });
                    } catch (_) {}
                };
                const wrapCtor = (owner, prop, makeHandler) => {
                    const Orig = owner && owner[prop];
                    if (typeof Orig !== 'function') return null;
                    let P = null;
                    P = new Proxy(Orig, makeHandler(Orig, (nt) => (nt === P ? Orig : nt)));
                    nativeSources.set(P, sourceOf(Orig));
                    try {
                        Object.defineProperty(Orig.prototype, 'constructor', {
                            value: P, writable: true, enumerable: false, configurable: true
                        });
                    } catch (_) {}
                    const d = Object.getOwnPropertyDescriptor(owner, prop);
                    try {
                        Object.defineProperty(owner, prop, {
                            value: P, writable: d ? d.writable : true,
                            enumerable: d ? d.enumerable : false, configurable: d ? d.configurable : true
                        });
                    } catch (_) {}
                    return P;
                };
                const NavProto = (win.Navigator || win.WorkerNavigator || {}).prototype;
                const isActiveChallengePage = () => {
                    try { return !!win._cf_chl_opt; } catch (_) { return false; }
                };
        """)

        // Worker-only: the blob bootstrap moves the base URL to blob:, so resolve against the real script URL.
        if hasWorkerObservableChanges {
            sections.append("""
                if (realURL) {
                    const real = new win.URL(realURL);
                    const isHttpBase = real.protocol === 'http:' || real.protocol === 'https:';
                    if (isHttpBase) {
                        const isAbs = /^[a-z][a-z0-9+.-]*:/i;
                        const resolve = (u) => {
                            try { return (typeof u === 'string' && !isAbs.test(u)) ? new win.URL(u, realURL).href : u; } catch (_) { return u; }
                        };
                        patchMethod(win, 'importScripts', (orig) => function() {
                            return orig.apply(this, Array.prototype.map.call(arguments, resolve));
                        });
                        patchMethod(win, 'fetch', (orig) => function() {
                            const args = slice(arguments);
                            if (args.length) args[0] = resolve(args[0]);
                            return orig.apply(this, args);
                        });
                        if (win.XMLHttpRequest) {
                            patchMethod(win.XMLHttpRequest.prototype, 'open', (orig) => function() {
                                const args = slice(arguments);
                                if (args.length > 1) args[1] = resolve(args[1]);
                                return orig.apply(this, args);
                            });
                        }
                        ['Request', 'EventSource', 'WebSocket'].forEach((n) => wrapCtor(win, n, (Orig, target) => ({
                            construct(t, a, nt) {
                                a = slice(a);
                                if (a.length) {
                                    const r = resolve(a[0]);
                                    a[0] = (n === 'WebSocket' && r !== a[0]) ? r.replace(/^http/, 'ws') : r;
                                }
                                return Reflect.construct(t, a, target(nt));
                            }
                        })));
                    }
                    if (win.WorkerLocation) {
                        ['href', 'origin', 'protocol', 'host', 'hostname', 'port', 'pathname', 'search', 'hash'].forEach((p) => {
                            patchAccessor(win.WorkerLocation.prototype, p, (get) => function() { get.call(this); return real[p]; });
                        });
                        patchMethod(win.WorkerLocation.prototype, 'toString', () => function() { return real.href; });
                    }
                }
            """)
        }

        if hasPreset {
            sections.append("""
                // 1. Hardware Concurrency (screen/DPR/matchMedia stay native so CSS @media device-width always agrees)
                if (typeof cfg.hardwareConcurrency === 'number') {
                    patchAccessor(NavProto, 'hardwareConcurrency', (get) => function() { get.call(this); return cfg.hardwareConcurrency; });
                }
            """)

            if needsWebGLPatch {
                sections.append("""
                // 2. WebGL Vendor & Renderer (only when overriding away from native Apple GPU)
                if (cfg.webglVendor || cfg.webglRenderer) {
                    [win.WebGLRenderingContext, win.WebGL2RenderingContext].forEach((C) => {
                        if (!C) return;
                        patchMethod(C.prototype, 'getParameter', (orig) => function(param) {
                            if (param === 37445 && cfg.webglVendor) return cfg.webglVendor;
                            if (param === 37446 && cfg.webglRenderer) return cfg.webglRenderer;
                            return orig.apply(this, arguments);
                        });
                    });
                }
                """)
            }
        }

        if hasLanguages || hasTimezone {
            sections.append("""
                const isDefaultLocale = (v) => v === undefined || (Array.isArray(v) && v.length === 0);
            """)
        }

        if hasLanguages {
            let dateTimeAndDateLocalePatch = hasTimezone ? "" : """
                        patchIntl('DateTimeFormat', false);
            """
            let dateToLocalePatch = hasTimezone ? "" : """
                    ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString'].forEach((m) => {
                        patchMethod(win.Date.prototype, m, withLocale());
                    });
                    if (win.Intl && win.Intl.DateTimeFormat && win.Date && win.Date.prototype) {
                        const OrigDTFLang = win.Intl.DateTimeFormat;
                        const DP = win.Date.prototype;
                        const nGetTime = DP.getTime;
                        let tzNameFmt = null;
                        let tzNameFmtInit = false;
                        const getLocalizedTzName = (t) => {
                            if (!tzNameFmtInit) {
                                tzNameFmtInit = true;
                                try {
                                    tzNameFmt = new OrigDTFLang(targetLocale, { timeZoneName: 'long' });
                                } catch (_) {}
                            }
                            if (!tzNameFmt) return null;
                            try {
                                const arr = tzNameFmt.formatToParts(t);
                                for (let i = 0; i < arr.length; i++) {
                                    if (arr[i].type === 'timeZoneName' && arr[i].value) return arr[i].value;
                                }
                            } catch (_) {}
                            return null;
                        };
                        const localizeTzParen = (orig) => function() {
                            const out = orig.call(this);
                            const t = nGetTime.call(this);
                            if (t !== t || typeof out !== 'string') return out;
                            const open = out.lastIndexOf('(');
                            if (open === -1 || out.charCodeAt(out.length - 1) !== 41) return out;
                            const label = getLocalizedTzName(t);
                            return label ? out.slice(0, open + 1) + label + ')' : out;
                        };
                        patchMethod(DP, 'toString', localizeTzParen);
                        patchMethod(DP, 'toTimeString', localizeTzParen);
                    }
            """
            sections.append("""
                // 3. Language & Locale (navigator, Intl defaults, toLocale*, fetch/XHR Accept-Language)
                if (Array.isArray(cfg.languages) && cfg.languages.length > 0) {
                    const langs = win.Object.freeze(win.Array.from(cfg.languages));
                    const targetLocale = langs[0];
                    patchAccessor(NavProto, 'language', (get) => function() { get.call(this); return targetLocale; });
                    patchAccessor(NavProto, 'languages', (get) => function() { get.call(this); return langs; });

                    const withLocale = () => (orig) => function(locales, options) {
                        if (isDefaultLocale(locales)) {
                            return arguments.length <= 1 ? orig.call(this, targetLocale) : orig.call(this, targetLocale, options);
                        }
                        return orig.apply(this, arguments);
                    };
                    const patchIntl = (name, requiresNew) => wrapCtor(win.Intl, name, (Orig, target) => ({
                        construct(t, args, nt) {
                            if (isDefaultLocale(args[0])) {
                                let next;
                                if (args.length <= 1) next = [targetLocale];
                                else if (args.length === 2) next = [targetLocale, args[1]];
                                else { next = slice(args); next[0] = targetLocale; }
                                return Reflect.construct(t, next, target(nt));
                            }
                            return Reflect.construct(t, args, target(nt));
                        },
                        apply(t, thisArg, args) {
                            if (!requiresNew && isDefaultLocale(args[0])) {
                                let next;
                                if (args.length <= 1) next = [targetLocale];
                                else if (args.length === 2) next = [targetLocale, args[1]];
                                else { next = slice(args); next[0] = targetLocale; }
                                return Reflect.apply(t, thisArg, next);
                            }
                            return Reflect.apply(t, thisArg, args);
                        }
                    }));
                    if (win.Intl) {
            \(dateTimeAndDateLocalePatch)
                        patchIntl('NumberFormat', false);
                        patchIntl('Collator', false);
                        patchIntl('PluralRules', true);
                        patchIntl('RelativeTimeFormat', true);
                        patchIntl('ListFormat', true);
                        patchIntl('DisplayNames', true);
                        patchIntl('Segmenter', true);
                        patchIntl('DurationFormat', true);
                    }
                    patchMethod(win.Number.prototype, 'toLocaleString', withLocale());
                    if (win.BigInt) patchMethod(win.BigInt.prototype, 'toLocaleString', withLocale());
            \(dateToLocalePatch)
                    patchMethod(win.String.prototype, 'localeCompare', (orig) => function(compareString, locales, options) {
                        if (isDefaultLocale(locales)) {
                            return arguments.length <= 2
                                ? orig.call(this, compareString, targetLocale)
                                : orig.call(this, compareString, targetLocale, options);
                        }
                        return orig.apply(this, arguments);
                    });
                    if (win.SpeechSynthesis && win.SpeechSynthesis.prototype) {
                        const primaryLang = targetLocale.toLowerCase();
                        const baseLang = primaryLang.split('-')[0];
                        patchMethod(win.SpeechSynthesis.prototype, 'getVoices', (orig) => function() {
                            const voices = orig.apply(this, arguments);
                            if (!Array.isArray(voices) || voices.length < 2) return voices;
                            const exact = [], base = [], rest = [];
                            for (let i = 0; i < voices.length; i++) {
                                const v = voices[i];
                                const vl = String((v && v.lang) || '').toLowerCase().replace('_', '-');
                                if (vl === primaryLang) exact.push(v);
                                else if (vl === baseLang || vl.indexOf(baseLang + '-') === 0) base.push(v);
                                else rest.push(v);
                            }
                            return exact.concat(base, rest);
                        });
                    }
                }

                // WebKit sends the macOS language on fetch/XHR; Accept-Language is CORS-safelisted so this adds no preflight.
                if (typeof cfg.acceptLanguage === 'string' && cfg.acceptLanguage) {
                    const acceptLang = cfg.acceptLanguage;
                    const defaultFetchInit = { headers: { 'Accept-Language': acceptLang } };
                    patchMethod(win, 'fetch', (orig) => function(input, init) {
                        if (isActiveChallengePage()) {
                            return orig.apply(this, arguments);
                        }
                        const isRequest = typeof win.Request === 'function' && input instanceof win.Request;
                        if (init === undefined && !isRequest) {
                            return orig.call(this, input, defaultFetchInit);
                        }
                        let nextInit = init;
                        let modified = false;
                        try {
                            if (isRequest && init === undefined) {
                                if (!input.headers.has('Accept-Language') && input.body == null) {
                                    const headers = new win.Headers(input.headers);
                                    headers.set('Accept-Language', acceptLang);
                                    nextInit = { headers: headers };
                                    modified = true;
                                }
                            } else if (!(isRequest && input.body != null && !(init && 'body' in init))) {
                                const source = (init && init.headers) || (isRequest ? input.headers : undefined);
                                const headers = new win.Headers(source);
                                if (!headers.has('Accept-Language')) {
                                    headers.set('Accept-Language', acceptLang);
                                    nextInit = Object.assign({}, init, { headers: headers });
                                    modified = true;
                                }
                            }
                        } catch (_) {}
                        if (!modified) return orig.apply(this, arguments);
                        return orig.call(this, input, nextInit);
                    });
                    if (win.XMLHttpRequest) {
                        const xhrProto = win.XMLHttpRequest.prototype;
                        const langSet = new WeakSet();
                        const origSetHeader = xhrProto.setRequestHeader;
                        patchMethod(xhrProto, 'open', (orig) => function() {
                            langSet.delete(this);
                            return orig.apply(this, arguments);
                        });
                        patchMethod(xhrProto, 'setRequestHeader', (orig) => function(name) {
                            if (typeof name === 'string' && name.toLowerCase() === 'accept-language') langSet.add(this);
                            return orig.apply(this, arguments);
                        });
                        patchMethod(xhrProto, 'send', (orig) => function() {
                            if (!langSet.has(this) && !isActiveChallengePage()) {
                                try { origSetHeader.call(this, 'Accept-Language', acceptLang); } catch (_) {}
                            }
                            return orig.apply(this, arguments);
                        });
                    }
                }
            """)
        }

        if hasTimezone {
            sections.append("""
                // 4. Timezone: single-wrap Intl.DateTimeFormat + Date.toLocale*, offset, getters/setters, parse, string forms
                if (cfg.timezone && win.Intl && win.Date) {
                    const targetTZ = cfg.timezone;
                    const targetLocale = (Array.isArray(cfg.languages) && cfg.languages[0]) || undefined;
                    const defaultDTFOpts = { timeZone: targetTZ };
                    const OrigDTF = win.Intl.DateTimeFormat;
                    const prepareDTFArgs = (args) => {
                        const loc = (targetLocale !== undefined && isDefaultLocale(args[0])) ? targetLocale : args[0];
                        const opts = args[1];
                        const effOpts = !opts ? defaultDTFOpts : (opts.timeZone ? opts : Object.assign({}, opts, defaultDTFOpts));
                        if (args.length <= 2) return [loc, effOpts];
                        const next = slice(args);
                        next[0] = loc;
                        next[1] = effOpts;
                        return next;
                    };
                    wrapCtor(win.Intl, 'DateTimeFormat', (Orig, target) => ({
                        construct(t, args, nt) { return Reflect.construct(t, prepareDTFArgs(args), target(nt)); },
                        apply(t, thisArg, args) { return Reflect.apply(t, thisArg, prepareDTFArgs(args)); }
                    }));
                    patchMethod(OrigDTF.prototype, 'resolvedOptions', (orig) => function() {
                        const res = orig.apply(this, arguments);
                        if (res && !res.timeZone) res.timeZone = targetTZ;
                        return res;
                    });

                    const D = win.Date;
                    const DP = D.prototype;
                    const nGetTime = DP.getTime;
                    const nSetTime = DP.setTime;
                    const nGetFullYear = DP.getFullYear;
                    const nGetMonth = DP.getMonth;
                    const nGetDate = DP.getDate;
                    const nGetHours = DP.getHours;
                    const nGetMinutes = DP.getMinutes;
                    const nGetSeconds = DP.getSeconds;
                    const nGetMilliseconds = DP.getMilliseconds;
                    const nParse = D.parse;
                    const nUTC = D.UTC;
                    const scratch = new D(0);

                    let offsetFmt = null;
                    let offsetFmtInit = false;
                    const getOffsetFmt = () => {
                        if (!offsetFmtInit) {
                            offsetFmtInit = true;
                            try {
                                offsetFmt = new OrigDTF('en-US', {
                                    timeZone: targetTZ,
                                    year: 'numeric', month: '2-digit', day: '2-digit',
                                    hour: '2-digit', minute: '2-digit', second: '2-digit',
                                    hour12: false
                                });
                            } catch (_) {}
                        }
                        return offsetFmt;
                    };
                    let stringFmt = null;
                    let stringFmtInit = false;
                    const getStringFmt = () => {
                        if (!stringFmtInit) {
                            stringFmtInit = true;
                            try {
                                stringFmt = new OrigDTF('en-US', {
                                    timeZone: targetTZ,
                                    weekday: 'short', month: 'short', day: '2-digit', year: 'numeric',
                                    hour: '2-digit', minute: '2-digit', second: '2-digit',
                                    hour12: false, timeZoneName: 'long'
                                });
                            } catch (_) {}
                        }
                        return stringFmt;
                    };
                    let tzNameFmt = null;
                    let tzNameFmtInit = false;
                    const getLocalizedTzName = (t, fallback) => {
                        if (!targetLocale || /^en(?:$|[-_])/i.test(targetLocale)) return fallback;
                        if (!tzNameFmtInit) {
                            tzNameFmtInit = true;
                            try {
                                tzNameFmt = new OrigDTF(targetLocale, { timeZone: targetTZ, timeZoneName: 'long' });
                            } catch (_) {}
                        }
                        if (!tzNameFmt) return fallback;
                        try {
                            const arr = tzNameFmt.formatToParts(t);
                            for (let i = 0; i < arr.length; i++) {
                                if (arr[i].type === 'timeZoneName' && arr[i].value) return arr[i].value;
                            }
                        } catch (_) {}
                        return fallback;
                    };

                    // Offset in milliseconds (positive west of UTC) to preserve historical LMT seconds (e.g. year 1113).
                    const offsetMsCache = new Map();
                    const offsetMsAt = (t) => {
                        if (t !== t) return NaN;
                        const bucket = Math.floor(t / 900000);
                        const cached = offsetMsCache.get(bucket);
                        if (cached !== undefined) return cached;
                        const fmt = getOffsetFmt();
                        if (!fmt) return 0;
                        try {
                            const parts = {};
                            const arr = fmt.formatToParts(t);
                            for (let i = 0; i < arr.length; i++) parts[arr[i].type] = arr[i].value;
                            const yr = Number(parts.year);
                            let wall = nUTC(
                                yr, Number(parts.month) - 1, Number(parts.day),
                                Number(parts.hour === '24' ? '0' : parts.hour), Number(parts.minute), Number(parts.second)
                            );
                            if (yr >= 0 && yr <= 99) {
                                nSetTime.call(scratch, wall);
                                DP.setUTCFullYear.call(scratch, yr);
                                wall = nGetTime.call(scratch);
                            }
                            const ms = Math.round((t - wall) / 1000) * 1000;
                            if (offsetMsCache.size > 256) offsetMsCache.clear();
                            offsetMsCache.set(bucket, ms);
                            return ms;
                        } catch (_) {
                            return 0;
                        }
                    };
                    const offsetAt = (t) => {
                        const ms = offsetMsAt(t);
                        return ms !== ms ? NaN : Math.trunc(ms / 60000);
                    };
                    // Wall-clock ms in the target zone (expressed as a UTC timestamp) -> real epoch ms.
                    const wallToEpoch = (w) => {
                        let t = w + offsetMsAt(w);
                        t = w + offsetMsAt(t);
                        return t;
                    };

                    patchMethod(DP, 'getTimezoneOffset', () => function() { return offsetAt(nGetTime.call(this)); });

                    [['getFullYear', 'getUTCFullYear'], ['getMonth', 'getUTCMonth'], ['getDate', 'getUTCDate'],
                     ['getDay', 'getUTCDay'], ['getHours', 'getUTCHours'], ['getMinutes', 'getUTCMinutes'],
                     ['getSeconds', 'getUTCSeconds']].forEach((pair) => {
                        const utcGet = DP[pair[1]];
                        patchMethod(DP, pair[0], () => function() {
                            const t = nGetTime.call(this);
                            if (t !== t) return NaN;
                            nSetTime.call(scratch, t - offsetMsAt(t));
                            return utcGet.call(scratch);
                        });
                    });
                    patchMethod(DP, 'getYear', () => function() { return win.Date.prototype.getFullYear.call(this) - 1900; });

                    [['setFullYear', 'setUTCFullYear', true], ['setMonth', 'setUTCMonth', false], ['setDate', 'setUTCDate', false],
                     ['setHours', 'setUTCHours', false], ['setMinutes', 'setUTCMinutes', false], ['setSeconds', 'setUTCSeconds', false]].forEach((spec) => {
                        const utcSet = DP[spec[1]];
                        const nanAsZero = spec[2];
                        patchMethod(DP, spec[0], () => function() {
                            const t = nGetTime.call(this);
                            let w;
                            if (t !== t) {
                                if (!nanAsZero) return nSetTime.call(this, NaN);
                                w = 0;
                            } else {
                                w = t - offsetMsAt(t);
                            }
                            nSetTime.call(scratch, w);
                            const w2 = utcSet.apply(scratch, arguments);
                            return nSetTime.call(this, w2 !== w2 ? NaN : wallToEpoch(w2));
                        });
                    });
                    patchMethod(DP, 'setYear', () => function(y) {
                        y = Number(y);
                        if (y !== y) return nSetTime.call(this, NaN);
                        const yi = Math.trunc(y);
                        return win.Date.prototype.setFullYear.call(this, (yi >= 0 && yi <= 99) ? 1900 + yi : y);
                    });

                    const dateText = (map) => map.weekday + ' ' + map.month + ' ' + map.day + ' ' + map.year;
                    const timeText = (t, map) => {
                        const offsetMin = offsetAt(t);
                        const sign = offsetMin <= 0 ? '+' : '-';
                        const absMin = Math.abs(offsetMin);
                        const hh = String(Math.floor(absMin / 60)).padStart(2, '0');
                        const mm = String(absMin % 60).padStart(2, '0');
                        const hr = map.hour === '24' ? '00' : map.hour;
                        const tzLabel = getLocalizedTzName(t, map.timeZoneName || targetTZ);
                        return hr + ':' + map.minute + ':' + map.second + ' GMT' + sign + hh + mm + ' (' + tzLabel + ')';
                    };
                    const partsOf = (t) => {
                        const map = {};
                        const arr = getStringFmt().formatToParts(t);
                        for (let i = 0; i < arr.length; i++) map[arr[i].type] = arr[i].value;
                        return map;
                    };
                    const stringPatch = (build) => (orig) => function() {
                        const t = nGetTime.call(this);
                        if (t !== t || !getStringFmt()) return orig.call(this);
                        try { return build(t, partsOf(t)); } catch (_) { return orig.call(this); }
                    };
                    patchMethod(DP, 'toString', stringPatch((t, map) => dateText(map) + ' ' + timeText(t, map)));
                    patchMethod(DP, 'toDateString', stringPatch((t, map) => dateText(map)));
                    patchMethod(DP, 'toTimeString', stringPatch((t, map) => timeText(t, map)));

                    ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString'].forEach((m) => {
                        patchMethod(DP, m, (orig) => function(locales, options) {
                            const effLocale = (targetLocale !== undefined && isDefaultLocale(locales)) ? targetLocale : locales;
                            const opts = (options && options.timeZone)
                                ? options
                                : (options ? Object.assign({}, options, defaultDTFOpts) : defaultDTFOpts);
                            return orig.call(this, effLocale, opts);
                        });
                    });

                    // Strings without an explicit zone are local time; ISO date-only forms are UTC per spec.
                    const explicitTZ = /Z\\s*$|GMT|UTC|\\d:\\d{2}(?::\\d{2}(?:\\.\\d+)?)?\\s*(?:[+-]\\d{2}:?\\d{2}|[ECMP][SD]T)\\b/i;
                    const isoDateOnly = /^\\s*[+-]?\\d{4,6}(?:-\\d{2}(?:-\\d{2})?)?\\s*$/;
                    const parseLocal = (s) => {
                        const n = nParse(s);
                        if (n !== n || explicitTZ.test(s) || isoDateOnly.test(s)) return n;
                        nSetTime.call(scratch, n);
                        const yr = nGetFullYear.call(scratch);
                        let w = nUTC(
                            yr, nGetMonth.call(scratch), nGetDate.call(scratch),
                            nGetHours.call(scratch), nGetMinutes.call(scratch), nGetSeconds.call(scratch),
                            nGetMilliseconds.call(scratch)
                        );
                        if (yr >= 0 && yr <= 99) {
                            nSetTime.call(scratch, w);
                            DP.setUTCFullYear.call(scratch, yr);
                            w = nGetTime.call(scratch);
                        }
                        return wallToEpoch(w);
                    };
                    patchMethod(D, 'parse', () => function(s) { return parseLocal(String(s)); });
                    wrapCtor(win, 'Date', (Orig, target) => ({
                        construct(t, args, nt) {
                            if (args.length === 1 && typeof args[0] === 'string') {
                                return Reflect.construct(t, [parseLocal(args[0])], target(nt));
                            }
                            if (args.length >= 2) {
                                const w = nUTC.apply(null, args);
                                return Reflect.construct(t, [w !== w ? NaN : wallToEpoch(w)], target(nt));
                            }
                            return Reflect.construct(t, args, target(nt));
                        },
                        apply(t) { return DP.toString.call(new t()); }
                    }));
                }
            """)
        }

        if hasFpSeed {
            sections.append("""
                // 5. Per-Space Deterministic Farbling (Opaque-Edge Canvas/OffscreenCanvas + Idempotent OfflineAudio)
                if (typeof cfg.fpSeed === 'number' && cfg.fpSeed !== 0) {
                    const fpSeed = cfg.fpSeed >>> 0;
                    const mix32 = (x) => {
                        x = Math.imul(x ^ (x >>> 16), 0x85ebca6b);
                        x = Math.imul(x ^ (x >>> 13), 0xc2b2ae35);
                        return (x ^ (x >>> 16)) >>> 0;
                    };
                    const farbleCanvasData = (data, w, h) => {
                        if (!data || w < 3 || h < 3 || w * h > 262144) return false;
                        // Require >= 4 distinct visible colors so blank, 1-color, and 2-color integrity probes stay untouched.
                        let c0 = -1, c1 = -1, c2 = -1, c3 = -1;
                        for (let i = 0; i < data.length; i += 4) {
                            const a = data[i + 3];
                            if (a === 0) continue;
                            const px = ((data[i] << 24) | (data[i + 1] << 16) | (data[i + 2] << 8) | a) >>> 0;
                            if (px === c0 || px === c1 || px === c2 || px === c3) continue;
                            if (c0 === -1) c0 = px;
                            else if (c1 === -1) c1 = px;
                            else if (c2 === -1) c2 = px;
                            else { c3 = px; break; }
                        }
                        if (c3 === -1) return false;

                        const dimHash = mix32(fpSeed ^ Math.imul(w, 0x9e3779b1) ^ Math.imul(h, 0x85ebca6b));
                        const edits = [];
                        let bestIdx = -1;
                        let bestHash = 0xffffffff;
                        const rowStride = w * 4;
                        for (let y = 1; y < h - 1; y++) {
                            let idx = (y * w + 1) * 4;
                            for (let x = 1; x < w - 1; x++, idx += 4) {
                                // Only perturb fully opaque pixels to remain invariant under WebKit premultiplied-alpha round-trips.
                                if (data[idx + 3] !== 255) continue;
                                const r = data[idx], g = data[idx + 1], b = data[idx + 2];
                                const isEdge =
                                    data[idx - 4] !== r || data[idx - 3] !== g || data[idx - 2] !== b || data[idx - 1] !== 255 ||
                                    data[idx + 4] !== r || data[idx + 5] !== g || data[idx + 6] !== b || data[idx + 7] !== 255 ||
                                    data[idx - rowStride] !== r || data[idx - rowStride + 1] !== g || data[idx - rowStride + 2] !== b || data[idx - rowStride + 3] !== 255 ||
                                    data[idx + rowStride] !== r || data[idx + rowStride + 1] !== g || data[idx + rowStride + 2] !== b || data[idx + rowStride + 3] !== 255;
                                if (!isEdge) continue;
                                const ph = mix32(dimHash ^ Math.imul(x, 0x27d4eb2d) ^ Math.imul(y, 0x165667b1));
                                if (ph < bestHash) {
                                    bestHash = ph;
                                    bestIdx = idx;
                                }
                                if ((ph & 7) !== 0) continue;
                                let ch = (ph >>> 4) % 3;
                                let v = data[idx + ch];
                                if (v === 0 || v === 255) {
                                    for (let k = 1; k < 3; k++) {
                                        const alt = (ch + k) % 3;
                                        if (data[idx + alt] > 0 && data[idx + alt] < 255) {
                                            ch = alt;
                                            v = data[idx + ch];
                                            break;
                                        }
                                    }
                                }
                                const delta = v === 0 ? 1 : (v === 255 ? -1 : (((ph >>> 6) & 1) ? 1 : -1));
                                edits.push(idx + ch, v + delta);
                            }
                        }
                        if (edits.length === 0 && bestIdx !== -1) {
                            let ch = (bestHash >>> 4) % 3;
                            let v = data[bestIdx + ch];
                            const delta = v === 0 ? 1 : (v === 255 ? -1 : (((bestHash >>> 6) & 1) ? 1 : -1));
                            edits.push(bestIdx + ch, v + delta);
                        }
                        for (let i = 0; i < edits.length; i += 2) {
                            data[edits[i]] = edits[i + 1];
                        }
                        return edits.length > 0;
                    };

                    const patchContextGetImageData = (CtxProto) => {
                        if (!CtxProto || typeof CtxProto.getImageData !== 'function') return null;
                        const origGetImageData = CtxProto.getImageData;
                        patchMethod(CtxProto, 'getImageData', () => function(sx, sy, sw, sh) {
                            const result = origGetImageData.apply(this, arguments);
                            const c = this && this.canvas;
                            if (!c || !result || !result.data) return result;
                            const cw = c.width || 0;
                            const ch = c.height || 0;
                            if (cw < 3 || ch < 3 || cw * ch > 262144) return result;
                            const rx = Math.trunc(sx) || 0;
                            const ry = Math.trunc(sy) || 0;
                            const rw = result.width || 0;
                            const rh = result.height || 0;
                            if (rx === 0 && ry === 0 && rw === cw && rh === ch) {
                                farbleCanvasData(result.data, cw, ch);
                            } else if (rw * rh >= 16) {
                                try {
                                    const full = origGetImageData.call(this, 0, 0, cw, ch);
                                    if (full && full.data && farbleCanvasData(full.data, cw, ch)) {
                                        const x0 = Math.max(0, rx);
                                        const y0 = Math.max(0, ry);
                                        const x1 = Math.min(cw, rx + rw);
                                        const y1 = Math.min(ch, ry + rh);
                                        for (let y = y0; y < y1; y++) {
                                            const srcOff = (y * cw + x0) * 4;
                                            const dstOff = ((y - ry) * rw + (x0 - rx)) * 4;
                                            result.data.set(full.data.subarray(srcOff, srcOff + (x1 - x0) * 4), dstOff);
                                        }
                                    }
                                } catch (_) {}
                            }
                            return result;
                        });
                        return origGetImageData;
                    };

                    const ctx2dProto = win.CanvasRenderingContext2D && win.CanvasRenderingContext2D.prototype;
                    const orig2dGetImageData = patchContextGetImageData(ctx2dProto);
                    const origCreateElement = win.Document && win.Document.prototype && win.Document.prototype.createElement;
                    if (win.document && win.HTMLCanvasElement && orig2dGetImageData && origCreateElement) {
                        const cloneAndFarbleCanvas = (canvas) => {
                            if (!canvas) return canvas;
                            const w = canvas.width || 0;
                            const h = canvas.height || 0;
                            if (w < 3 || h < 3 || w * h > 262144) return canvas;
                            let clone = null;
                            try {
                                clone = origCreateElement.call(win.document, 'canvas');
                                clone.width = w;
                                clone.height = h;
                                const ctx = clone.getContext('2d');
                                if (!ctx) { clone.width = 0; clone.height = 0; return canvas; }
                                ctx.drawImage(canvas, 0, 0);
                                const img = orig2dGetImageData.call(ctx, 0, 0, w, h);
                                if (farbleCanvasData(img.data, w, h)) {
                                    ctx.putImageData(img, 0, 0);
                                    return clone;
                                }
                                clone.width = 0;
                                clone.height = 0;
                            } catch (_) {
                                if (clone) { try { clone.width = 0; clone.height = 0; } catch (_) {} }
                            }
                            return canvas;
                        };
                        const canvasProto = win.HTMLCanvasElement.prototype;
                        patchMethod(canvasProto, 'toDataURL', (orig) => function() {
                            const target = cloneAndFarbleCanvas(this);
                            try { return orig.apply(target, arguments); }
                            finally { if (target && target !== this) { target.width = 0; target.height = 0; } }
                        });
                        patchMethod(canvasProto, 'toBlob', (orig) => function(cb) {
                            const target = cloneAndFarbleCanvas(this);
                            if (target && target !== this && typeof cb === 'function') {
                                const args = Array.prototype.slice.call(arguments);
                                args[0] = function() {
                                    try { target.width = 0; target.height = 0; } catch (_) {}
                                    return cb.apply(this, arguments);
                                };
                                return orig.apply(target, args);
                            }
                            return orig.apply(target, arguments);
                        });
                    }

                    const off2dProto = win.OffscreenCanvasRenderingContext2D && win.OffscreenCanvasRenderingContext2D.prototype;
                    const origOffGetImageData = patchContextGetImageData(off2dProto);
                    if (win.OffscreenCanvas && origOffGetImageData) {
                        const cloneAndFarbleOffscreen = (canvas) => {
                            if (!canvas) return canvas;
                            const w = canvas.width || 0;
                            const h = canvas.height || 0;
                            if (w < 3 || h < 3 || w * h > 262144) return canvas;
                            let clone = null;
                            try {
                                clone = new win.OffscreenCanvas(w, h);
                                clone.width = w;
                                clone.height = h;
                                const ctx = clone.getContext('2d');
                                if (!ctx) { clone.width = 0; clone.height = 0; return canvas; }
                                ctx.drawImage(canvas, 0, 0);
                                const img = origOffGetImageData.call(ctx, 0, 0, w, h);
                                if (farbleCanvasData(img.data, w, h)) {
                                    ctx.putImageData(img, 0, 0);
                                    return clone;
                                }
                                clone.width = 0;
                                clone.height = 0;
                            } catch (_) {
                                if (clone) { try { clone.width = 0; clone.height = 0; } catch (_) {} }
                            }
                            return canvas;
                        };
                        patchMethod(win.OffscreenCanvas.prototype, 'convertToBlob', (orig) => function() {
                            const target = cloneAndFarbleOffscreen(this);
                            const release = () => {
                                if (target && target !== this) {
                                    try { target.width = 0; target.height = 0; } catch (_) {}
                                }
                            };
                            try {
                                const res = orig.apply(target, arguments);
                                if (res && typeof res.then === 'function') {
                                    return res.then(
                                        (val) => { release(); return val; },
                                        (err) => { release(); throw err; }
                                    );
                                }
                                release();
                                return res;
                            } catch (err) {
                                release();
                                throw err;
                            }
                        });
                    }

                    if (win.OfflineAudioContext && win.OfflineAudioContext.prototype) {
                        const farbledAudio = new WeakSet();
                        const audioBase = mix32(fpSeed ^ 0x517cc1b7);
                        const farbleAudioBuffer = (buffer) => {
                            if (!buffer || typeof buffer.numberOfChannels !== 'number' || farbledAudio.has(buffer)) return buffer;
                            farbledAudio.add(buffer);
                            const channels = buffer.numberOfChannels;
                            const len = buffer.length || 0;
                            if (channels <= 0 || len <= 0) return buffer;
                            const stride = 64 + (audioBase % 31);
                            const offset = audioBase % stride;
                            for (let ch = 0; ch < channels; ch++) {
                                try {
                                    const samples = buffer.getChannelData(ch);
                                    for (let i = offset; i < samples.length; i += stride) {
                                        const s = samples[i];
                                        if (s === 0 || !Number.isFinite(s)) continue;
                                        const ph = mix32(audioBase ^ Math.imul(ch + 1, 0x9e3779b1) ^ Math.imul(i, 0x85ebca6b));
                                        const mag = 1e-6 * (1 + (ph & 7) * 0.125);
                                        const sign = (ph & 8) ? 1 : -1;
                                        samples[i] = Math.fround(s + sign * mag);
                                    }
                                } catch (_) {}
                            }
                            return buffer;
                        };
                        const oacProto = win.OfflineAudioContext.prototype;
                        patchMethod(oacProto, 'startRendering', (orig) => function() {
                            const res = orig.apply(this, arguments);
                            return (res && typeof res.then === 'function') ? res.then(farbleAudioBuffer) : res;
                        });
                        const wrappedComplete = new WeakMap();
                        const origComplete = new WeakMap();
                        patchAccessor(oacProto, 'oncomplete',
                            (get) => function() { const w = get.call(this); return origComplete.get(w) || w; },
                            (set) => function(fn) {
                                if (typeof fn !== 'function') return set.call(this, fn);
                                let w = wrappedComplete.get(fn);
                                if (!w) {
                                    w = function(ev) {
                                        if (ev && ev.renderedBuffer) farbleAudioBuffer(ev.renderedBuffer);
                                        return fn.apply(this, arguments);
                                    };
                                    wrappedComplete.set(fn, w);
                                    origComplete.set(w, fn);
                                }
                                return set.call(this, w);
                            });
                    }
                }
            """)
        }

        if filterChineseFonts {
            sections.append("""
                // 5b. Chinese Font Probe Filtering (measureText temporary swap keeps ctx.font readback native; fontFamily setter only)
                {
                    const cnFontRe = /(?:^|['"\\s,])(?:pingfang\\s*(?:sc|tc|hk)|hiragino\\s+sans\\s+gb|st(?:song|heiti|kaiti|fangsong|caiyun|hupo|liti|xingkai|xinwei|zhongsong)|(?:songti|heiti|kaiti|yuanti|lantinghei|baoli|hannotate|hanzipen|libian|wawati|weibei|xingkai|yuppy)\\s*(?:sc|tc)|n?simsun|simhei|microsoft\\s+(?:yahei|jhenghei)|kaiti|fangsong|li(?:hei|song)\\s+pro|biaukai|apple\\s+li(?:gothic|sung)|gb18030\\s+bitmap|noto\\s+(?:sans|serif)\\s+(?:cjk\\s+)?(?:sc|tc|hk)|source\\s+han\\s+(?:sans|serif)|wenquanyi|ar\\s+pl|dengxian|youyuan|fz(?:shuti|yaoti)|苹方|宋体|黑体|楷体|仿宋|微软雅黑|微软正黑|华文|冬青黑体|思源)/i;
                    const canvasFontRe = /^(.*?\\d+(?:\\.\\d+)?(?:px|pt|em|rem|ex|ch|vw|vh|vmin|vmax|%)\\s*(?:\\/\\s*[\\d.]+(?:px|pt|em|rem|%)?\\s*)?)(.+)$/i;
                    const sanitizeFontList = (s) => {
                        if (typeof s !== 'string' || !s || !cnFontRe.test(s)) return s;
                        const parts = s.split(',');
                        const kept = [];
                        for (let i = 0; i < parts.length; i++) {
                            const p = parts[i].trim();
                            if (p && !cnFontRe.test(p)) kept.push(p);
                        }
                        return kept.length > 0 ? kept.join(', ') : 'sans-serif';
                    };
                    const sanitizeCanvasFont = (s) => {
                        if (typeof s !== 'string' || !s || !cnFontRe.test(s)) return s;
                        const m = canvasFontRe.exec(s);
                        return m ? m[1] + sanitizeFontList(m[2]) : s;
                    };
                    [win.CanvasRenderingContext2D, win.OffscreenCanvasRenderingContext2D].forEach((C) => {
                        if (!C || !C.prototype) return;
                        const fd = Object.getOwnPropertyDescriptor(C.prototype, 'font');
                        if (!fd || typeof fd.get !== 'function' || typeof fd.set !== 'function') return;
                        const origGetFont = fd.get;
                        const origSetFont = fd.set;
                        patchMethod(C.prototype, 'measureText', (orig) => function() {
                            let cur;
                            try { cur = origGetFont.call(this); } catch (_) { return orig.apply(this, arguments); }
                            const next = sanitizeCanvasFont(cur);
                            if (next === cur) return orig.apply(this, arguments);
                            origSetFont.call(this, next);
                            try { return orig.apply(this, arguments); } finally { origSetFont.call(this, cur); }
                        });
                    });
                    if (win.CSSStyleDeclaration && win.CSSStyleDeclaration.prototype) {
                        const fontCache = new Map();
                        patchAccessor(win.CSSStyleDeclaration.prototype, 'fontFamily', null, (set) => function(v) {
                            if (v != null) {
                                const str = typeof v === 'string' ? v : String(v);
                                const cached = fontCache.get(str);
                                if (cached !== undefined) return set.call(this, cached);
                                const out = sanitizeFontList(str);
                                if (fontCache.size >= 64) fontCache.clear();
                                fontCache.set(str, out);
                                return set.call(this, out);
                            }
                            return set.call(this, v);
                        });
                    }
                    if (win.FontFaceSet && win.FontFaceSet.prototype) {
                        patchMethod(win.FontFaceSet.prototype, 'check', (orig) => function(font) {
                            if (typeof font === 'string' && cnFontRe.test(font)) return false;
                            return orig.apply(this, arguments);
                        });
                    }
                }
            """)
        }

        if preventWebRTCLeak {
            sections.append("""
                // 6. WebRTC IP Leak Prevention (clear iceServers so STUN/TURN UDP never bypasses the HTTP CONNECT proxy)
                if (win.RTCPeerConnection) {
                    const stripSDP = (sdp) => {
                        if (typeof sdp !== 'string') return sdp;
                        return sdp.split(/\\r?\\n/).filter((line) => !line.startsWith('a=candidate:')).join('\\r\\n');
                    };
                    const sanitizeDescription = (desc) => {
                        if (!desc || typeof desc.sdp !== 'string') return desc;
                        const sanitizedSdp = stripSDP(desc.sdp);
                        if (sanitizedSdp === desc.sdp) return desc;
                        try {
                            if (typeof win.RTCSessionDescription === 'function') {
                                return new win.RTCSessionDescription({ type: desc.type, sdp: sanitizedSdp });
                            }
                        } catch (_) {}
                        return { type: desc.type, sdp: sanitizedSdp };
                    };
                    const isBlockedCandidate = (candidate) => {
                        return !!(candidate && typeof candidate.candidate === 'string' && candidate.candidate.length > 0);
                    };
                    const wrappedListeners = new WeakMap();
                    const originalListeners = new WeakMap();
                    const wrapListener = (fn) => {
                        let w = wrappedListeners.get(fn);
                        if (!w) {
                            w = function(ev) {
                                if (ev && ev.candidate && isBlockedCandidate(ev.candidate)) return;
                                return fn.apply(this, arguments);
                            };
                            wrappedListeners.set(fn, w);
                            originalListeners.set(w, fn);
                        }
                        return w;
                    };
                    const proto = win.RTCPeerConnection.prototype;
                    ['createOffer', 'createAnswer'].forEach((m) => patchMethod(proto, m, (orig) => function() {
                        const res = orig.apply(this, arguments);
                        return (res && typeof res.then === 'function') ? res.then(sanitizeDescription) : res;
                    }));
                    ['localDescription', 'currentLocalDescription', 'pendingLocalDescription'].forEach((p) => {
                        patchAccessor(proto, p, (get) => function() { return sanitizeDescription(get.call(this)); });
                    });
                    patchAccessor(proto, 'onicecandidate',
                        (get) => function() { const w = get.call(this); return originalListeners.get(w) || w; },
                        (set) => function(fn) { return set.call(this, typeof fn === 'function' ? wrapListener(fn) : fn); });
                    const ET = win.EventTarget && win.EventTarget.prototype;
                    if (ET) {
                        ['addEventListener', 'removeEventListener'].forEach((m) => {
                            const orig = ET[m];
                            try {
                                Object.defineProperty(proto, m, {
                                    value: wrapNative(orig, function(type, listener) {
                                        const args = slice(arguments);
                                        if (type === 'icecandidate' && typeof listener === 'function') args[1] = wrapListener(listener);
                                        return orig.apply(this, args);
                                    }),
                                    writable: true, enumerable: true, configurable: true
                                });
                            } catch (_) {}
                        });
                    }
                    const noIceServers = (c) => {
                        const safe = c ? Object.assign({}, c) : {};
                        safe.iceServers = [];
                        return safe;
                    };
                    patchMethod(proto, 'setConfiguration', (orig) => function(c) { return orig.call(this, noIceServers(c)); });
                    const OrigPC = win.RTCPeerConnection;
                    const P = wrapCtor(win, 'RTCPeerConnection', (Orig, target) => ({
                        construct(t, a, nt) {
                            a = slice(a);
                            a[0] = noIceServers(a[0]);
                            return Reflect.construct(t, a, target(nt));
                        }
                    }));
                    if (P && win.webkitRTCPeerConnection === OrigPC) {
                        try { win.webkitRTCPeerConnection = P; } catch (_) {}
                    }
                }
            """)
        }

        sections.append("""
                // 7. Same-origin about:blank / srcdoc frames and popups never get document-start user scripts.
                if (win.document) {
                    const origGetAttr = win.Element && win.Element.prototype && win.Element.prototype.getAttribute;
                    const origHasAttr = win.Element && win.Element.prototype && win.Element.prototype.hasAttribute;
                    const isLikelySameOriginFrame = (el) => {
                        try {
                            if (el && origHasAttr && origHasAttr.call(el, 'sandbox')) {
                                const sb = (origGetAttr ? (origGetAttr.call(el, 'sandbox') || '') : '').toLowerCase();
                                if (!/(?:^|\\s)allow-same-origin(?:$|\\s)/.test(sb)) return false;
                            }
                            const raw = (el && origGetAttr) ? origGetAttr.call(el, 'src') : null;
                            if (!raw || raw === 'about:blank' || raw.indexOf('about:') === 0 || raw.indexOf('javascript:') === 0) return true;
                            return new win.URL(raw, win.document.baseURI).origin === win.location.origin;
                        } catch (_) { return false; }
                    };
                    const adoptedWindows = new WeakSet();
                    const adopt = (w) => {
                        if (!w || adoptedWindows.has(w)) return;
                        adoptedWindows.add(w);
                        try { install(w); } catch (_) {}
                    };
                    ['HTMLIFrameElement', 'HTMLFrameElement'].forEach((n) => {
                        const C = win[n];
                        if (!C) return;
                        patchAccessor(C.prototype, 'contentWindow', (get) => function() {
                            const w = get.call(this);
                            if (w && !adoptedWindows.has(w) && isLikelySameOriginFrame(this)) adopt(w);
                            return w;
                        });
                        patchAccessor(C.prototype, 'contentDocument', (get) => function() {
                            const d = get.call(this);
                            if (d) {
                                const w = d.defaultView;
                                if (w && !adoptedWindows.has(w) && isLikelySameOriginFrame(this)) adopt(w);
                            }
                            return d;
                        });
                    });
                    patchMethod(win, 'open', (orig) => function() {
                        const w = orig.apply(this, arguments);
                        adopt(w);
                        return w;
                    });
                }
        """)

        if hasWorkerObservableChanges {
            sections.append("""
                // 8. Dedicated/Shared Workers: lazy blob bootstrap with strict-CSP auto-fallback and module message queue.
                if (win.document && win.Blob && win.URL && typeof win.URL.createObjectURL === 'function') {
                    let bootHead = null;
                    let blobWorkerBlocked = false;
                    const origCreateObjectURL = win.URL.createObjectURL;
                    const isBlobLike = (o) => !!(o && typeof o === 'object' && typeof o.size === 'number' && typeof o.slice === 'function' && typeof o.arrayBuffer === 'function');
                    const isScriptLikeBlob = (o) => {
                        if (!isBlobLike(o) || o.size > 4194304) return false;
                        const t = typeof o.type === 'string' ? o.type.trim().toLowerCase() : '';
                        if (!t) return true;
                        return t.indexOf('javascript') !== -1 || t.indexOf('ecmascript') !== -1 || t === 'text/plain' || t.indexOf('module') !== -1;
                    };
                    // Track same-realm and adopted-iframe script-like Blob instances by object URL (8 MB total cap)
                    // so blob: Workers work with empty MIME or immediate revoke without pinning media/image Blobs.
                    patchMethod(win.URL, 'createObjectURL', (orig) => function(obj) {
                        const url = orig.apply(this, arguments);
                        if (typeof url === 'string' && isScriptLikeBlob(obj)) {
                            const sz = obj.size || 0;
                            while (blobByURL.size >= 32 || (blobByURL.size > 0 && blobTotalBytes + sz > 8388608)) {
                                const firstKey = blobByURL.keys().next().value;
                                if (firstKey === undefined) break;
                                const evicted = blobByURL.get(firstKey);
                                blobByURL.delete(firstKey);
                                blobTotalBytes = Math.max(0, blobTotalBytes - ((evicted && evicted.size) || 0));
                            }
                            blobByURL.set(url, obj);
                            blobTotalBytes += sz;
                        }
                        return url;
                    });
                    if (typeof win.URL.revokeObjectURL === 'function') {
                        patchMethod(win.URL, 'revokeObjectURL', (orig) => function(u) {
                            const k = typeof u === 'string' ? u : String(u);
                            const existing = blobByURL.get(k);
                            if (existing !== undefined) {
                                blobByURL.delete(k);
                                blobTotalBytes = Math.max(0, blobTotalBytes - (existing.size || 0));
                            }
                            return orig.apply(this, arguments);
                        });
                    }
                    const isBlobBlockedByMetaCSP = () => {
                        try {
                            const metas = win.document.querySelectorAll('meta[http-equiv]');
                            for (let i = 0; i < metas.length; i++) {
                                const eq = metas[i].getAttribute('http-equiv');
                                if (!eq || eq.toLowerCase() !== 'content-security-policy') continue;
                                const parts = (metas[i].getAttribute('content') || '').toLowerCase().split(';');
                                const dirs = {};
                                for (let j = 0; j < parts.length; j++) {
                                    const seg = parts[j].trim();
                                    const sp = seg.search(/\\s/);
                                    if (sp > 0) {
                                        const key = seg.slice(0, sp);
                                        if (!(key in dirs)) dirs[key] = seg.slice(sp + 1);
                                    }
                                }
                                const eff = dirs['worker-src'] || dirs['child-src'] || dirs['script-src'] || dirs['default-src'];
                                if (eff && eff.indexOf('blob:') === -1) return true;
                            }
                        } catch (_) {}
                        return false;
                    };
                    const ensureBootHead = () => {
                        if (bootHead === null) {
                            bootHead = "(function(){'use strict';const cfg=" + JSON.stringify(cfg) +
                                ';const rawFnToString=Function.prototype.toString;const nativeSources=new WeakMap();const blobByURL=new Map();let blobTotalBytes=0;const install=' +
                                rawFnToString.call(install) + ';install(self,';
                        }
                        return bootHead;
                    };
                    let workerChannelSeq = 0;
                    const buildWorkerBootstrap = (href, isModule, readyChannel) => {
                        const head = ensureBootHead();
                        const chLiteral = readyChannel ? JSON.stringify(readyChannel) : '';
                        if (isModule) {
                            if (chLiteral) {
                                return head + href + ',true);})();\\n' +
                                    'const __q=[];const __cap=(e)=>{__q.push(e);};self.addEventListener("message",__cap);\\n' +
                                    'let __bc=null;try{__bc=new BroadcastChannel(' + chLiteral + ');}catch(_){}\\n' +
                                    'const __ack=(v)=>{if(__bc){const b=__bc;__bc=null;try{b.postMessage(v);}catch(_){}setTimeout(()=>{try{b.close();}catch(_){}},50);}};\\n' +
                                    'try{await import(' + href + ');__ack(1);}catch(__e){' +
                                    '__ack((__e&&(__e.name==="SecurityError"||__e.name==="NetworkError"||__e.name==="TypeError"))?0:1);throw __e;}\\n' +
                                    'self.removeEventListener("message",__cap);\\n' +
                                    'for(const __e of __q){self.dispatchEvent(new MessageEvent("message",{data:__e.data,origin:__e.origin,lastEventId:__e.lastEventId,ports:__e.ports}));}';
                            }
                            return head + href + ',true);})();\\n' +
                                'const __q=[];const __cap=(e)=>{__q.push(e);};self.addEventListener("message",__cap);\\n' +
                                'await import(' + href + ');\\n' +
                                'self.removeEventListener("message",__cap);\\n' +
                                'for(const __e of __q){self.dispatchEvent(new MessageEvent("message",{data:__e.data,origin:__e.origin,lastEventId:__e.lastEventId,ports:__e.ports}));}';
                        }
                        if (chLiteral) {
                            return head + href + ',true);})();\\n' +
                                '(function(){let __bc=null;try{__bc=new BroadcastChannel(' + chLiteral + ');}catch(_){}' +
                                'const __ack=(v)=>{if(__bc){const b=__bc;__bc=null;try{b.postMessage(v);}catch(_){}setTimeout(()=>{try{b.close();}catch(_){}},50);}};' +
                                'try{importScripts(' + href + ');__ack(1);}catch(__e){' +
                                '__ack((__e&&(__e.name==="SecurityError"||__e.name==="NetworkError"))?0:1);throw __e;}})();';
                        }
                        return head + href + ',true);})();\\nimportScripts(' + href + ');';
                    };
                    // Return real native Worker instances (never Proxy) so Worker.prototype.*.call(w) and
                    // EventTarget.prototype.*.call(w) pass WebIDL brand checks, while migrating listeners to the
                    // fallback Worker on strict HTTP CSP so delivered MessageEvents keep native `isTrusted === true`.
                    const workerStates = new WeakMap();
                    const workerProto = win.Worker && win.Worker.prototype;
                    const origWorkerPostMessage = workerProto && workerProto.postMessage;
                    const origWorkerTerminate = workerProto && workerProto.terminate;
                    const workerET = win.EventTarget && win.EventTarget.prototype;
                    const origWorkerAddListener = workerET && workerET.addEventListener;
                    const origWorkerRemoveListener = workerET && workerET.removeEventListener;
                    const workerPropSetters = {};
                    const isCaptureOpt = (opts) => (typeof opts === 'boolean' ? opts : !!(opts && opts.capture));
                    const bindForInner = (st, innerEl, fn) => {
                        if (typeof fn !== 'function') return fn;
                        let b = st.bound.get(fn);
                        if (!b) {
                            b = function(ev) { return fn.call(innerEl, ev); };
                            st.bound.set(fn, b);
                        }
                        return b;
                    };
                    if (workerProto && origWorkerPostMessage && origWorkerTerminate) {
                        patchMethod(workerProto, 'postMessage', () => function() {
                            const st = workerStates.get(this);
                            if (!st) return origWorkerPostMessage.apply(this, arguments);
                            if (st.terminated) return;
                            if (!st.ready) {
                                st.queue.push(slice(arguments));
                                return;
                            }
                            return origWorkerPostMessage.apply(st.target, arguments);
                        });
                        patchMethod(workerProto, 'terminate', () => function() {
                            const st = workerStates.get(this);
                            if (st) {
                                st.terminated = true;
                                st.cleanup();
                                const tgt = st.target;
                                workerStates.delete(this);
                                return origWorkerTerminate.call(tgt);
                            }
                            return origWorkerTerminate.apply(this, arguments);
                        });
                        ['onmessage', 'onmessageerror', 'onerror'].forEach((prop) => {
                            patchAccessor(workerProto, prop,
                                (get) => function() {
                                    const st = workerStates.get(this);
                                    if (!st || st.target === this) return get.call(this);
                                    return prop in st.handlers ? st.handlers[prop] : get.call(st.target);
                                },
                                (set) => {
                                    workerPropSetters[prop] = set;
                                    return function(fn) {
                                        const st = workerStates.get(this);
                                        if (!st) return set.call(this, fn);
                                        st.handlers[prop] = fn;
                                        if (st.target !== this) return set.call(st.target, bindForInner(st, this, fn));
                                        return set.call(this, fn);
                                    };
                                });
                        });
                        if (origWorkerAddListener && origWorkerRemoveListener) {
                            try {
                                Object.defineProperty(workerProto, 'addEventListener', {
                                    value: wrapNative(origWorkerAddListener, function(type, listener, opts) {
                                        const st = workerStates.get(this);
                                        if (!st) return origWorkerAddListener.apply(this, arguments);
                                        if (st.target !== this) {
                                            const args = slice(arguments);
                                            args[1] = bindForInner(st, this, listener);
                                            return origWorkerAddListener.apply(st.target, args);
                                        }
                                        if (typeof listener === 'function' || (listener && typeof listener.handleEvent === 'function')) {
                                            const cap = isCaptureOpt(opts);
                                            const exists = st.listeners.some((l) => l.type === type && l.fn === listener && l.cap === cap);
                                            if (!exists) st.listeners.push({ type: type, fn: listener, opts: opts, cap: cap });
                                        }
                                        return origWorkerAddListener.apply(this, arguments);
                                    }),
                                    writable: true, enumerable: true, configurable: true
                                });
                                Object.defineProperty(workerProto, 'removeEventListener', {
                                    value: wrapNative(origWorkerRemoveListener, function(type, listener, opts) {
                                        const st = workerStates.get(this);
                                        if (!st) return origWorkerRemoveListener.apply(this, arguments);
                                        if (st.target !== this) {
                                            const args = slice(arguments);
                                            if (typeof listener === 'function') {
                                                const b = st.bound.get(listener);
                                                if (b) args[1] = b;
                                            }
                                            return origWorkerRemoveListener.apply(st.target, args);
                                        }
                                        const cap = isCaptureOpt(opts);
                                        for (let i = st.listeners.length - 1; i >= 0; i--) {
                                            const l = st.listeners[i];
                                            if (l.type === type && l.fn === listener && l.cap === cap) {
                                                st.listeners.splice(i, 1);
                                            }
                                        }
                                        return origWorkerRemoveListener.apply(this, arguments);
                                    }),
                                    writable: true, enumerable: true, configurable: true
                                });
                            } catch (_) {}
                        }
                    }
                    ['Worker', 'SharedWorker'].forEach((workerName) => wrapCtor(win, workerName, (Orig, target) => ({
                        construct(t, args, nt) {
                            if (args.length > 0) {
                                try {
                                    const real = new win.URL(String(args[0]), win.document.baseURI);
                                    const proto = real.protocol;
                                    const origBlob = proto === 'blob:' ? blobByURL.get(real.href) : undefined;
                                    const sameNonOpaqueOrigin = real.origin !== 'null' && real.origin === win.location.origin;
                                    if ((proto === 'http:' || proto === 'https:' || proto === 'blob:') && (origBlob || sameNonOpaqueOrigin)) {
                                        const isHttp = proto === 'http:' || proto === 'https:';
                                        if (isHttp && (isActiveChallengePage() || blobWorkerBlocked || isBlobBlockedByMetaCSP())) {
                                            return Reflect.construct(t, args, target(nt));
                                        }
                                        const href = JSON.stringify(real.href);
                                        const isModule = !!(args[1] && args[1].type === 'module');
                                        const needsHttpCspGuard = isHttp && workerName === 'Worker' && origWorkerPostMessage && origWorkerTerminate;
                                        const readyChannel = (needsHttpCspGuard && typeof win.BroadcastChannel === 'function')
                                            ? ('__lino_w_' + (++workerChannelSeq) + '_' + Math.random().toString(36).slice(2))
                                            : null;
                                        if (proto === 'blob:' && !origBlob) {
                                            // Blob created in another WKUserScript realm (or >4MB): avoid importScripts(blob:)
                                            // racing with cross-realm revokeObjectURL / empty MIME.
                                            return Reflect.construct(t, args, target(nt));
                                        }
                                        let blobParts;
                                        if (origBlob) {
                                            // Inline the source Blob directly so empty MIME (`type: ""`) and immediate revoke both work;
                                            // modules too, since `import(blob:)` inside the worker is blocked by page CSP script-src (x.com chat).
                                            blobParts = [ensureBootHead() + href + ',true);})();\\n', origBlob];
                                        } else {
                                            blobParts = [buildWorkerBootstrap(href, isModule, readyChannel)];
                                        }
                                        const blobURL = origCreateObjectURL.call(win.URL, new win.Blob(blobParts, { type: 'text/javascript' }));
                                        const rest = slice(args).slice(1);
                                        const inner = Reflect.construct(t, [blobURL].concat(rest), target(nt));
                                        win.setTimeout(() => {
                                            try { win.URL.revokeObjectURL(blobURL); } catch (_) {}
                                        }, 60000);
                                        if (!needsHttpCspGuard) {
                                            return inner;
                                        }
                                        let bc = null;
                                        let settleTimer = null;
                                        const state = {
                                            target: inner,
                                            ready: false,
                                            terminated: false,
                                            queue: [],
                                            listeners: [],
                                            handlers: {},
                                            bound: new WeakMap(),
                                            cleanup: () => {}
                                        };
                                        const addRaw = origWorkerAddListener
                                            ? (el, ev, fn, cap) => origWorkerAddListener.call(el, ev, fn, cap)
                                            : (el, ev, fn, cap) => el.addEventListener(ev, fn, cap);
                                        const remRaw = origWorkerRemoveListener
                                            ? (el, ev, fn, cap) => origWorkerRemoveListener.call(el, ev, fn, cap)
                                            : (el, ev, fn, cap) => el.removeEventListener(ev, fn, cap);
                                        const cleanup = () => {
                                            if (settleTimer !== null) {
                                                win.clearTimeout(settleTimer);
                                                settleTimer = null;
                                            }
                                            if (bc) {
                                                try { bc.close(); } catch (_) {}
                                                bc = null;
                                            }
                                            try { win.removeEventListener('securitypolicyviolation', onViolation, true); } catch (_) {}
                                            try { remRaw(inner, 'message', onInnerReady, true); } catch (_) {}
                                        };
                                        state.cleanup = cleanup;
                                        const flushQueue = () => {
                                            const queued = state.queue.splice(0, state.queue.length);
                                            for (let i = 0; i < queued.length; i++) {
                                                try { origWorkerPostMessage.apply(state.target, queued[i]); } catch (_) {}
                                            }
                                        };
                                        const markInnerReady = () => {
                                            if (state.ready || state.terminated) return;
                                            state.ready = true;
                                            cleanup();
                                            workerStates.delete(inner);
                                            flushQueue();
                                        };
                                        const onInnerReady = () => {
                                            if (state.target === inner) markInnerReady();
                                        };
                                        const triggerFallback = () => {
                                            if (state.ready || state.terminated) return;
                                            blobWorkerBlocked = true;
                                            state.ready = true;
                                            cleanup();
                                            const fb = Reflect.construct(t, args, target(nt));
                                            state.target = fb;
                                            // Migrate property handlers & event listeners directly onto `fb` so events keep native `isTrusted === true`
                                            // and `this` stays bound to the caller's Worker handle `inner`.
                                            Object.keys(state.handlers).forEach((prop) => {
                                                const h = state.handlers[prop];
                                                const setter = workerPropSetters[prop];
                                                if (setter && h != null) {
                                                    try { setter.call(inner, null); } catch (_) {}
                                                    try { setter.call(fb, bindForInner(state, inner, h)); } catch (_) {}
                                                }
                                            });
                                            const saved = state.listeners.splice(0, state.listeners.length);
                                            for (let i = 0; i < saved.length; i++) {
                                                const l = saved[i];
                                                try { remRaw(inner, l.type, l.fn, l.opts); } catch (_) {}
                                                try { addRaw(fb, l.type, bindForInner(state, inner, l.fn), l.opts); } catch (_) {}
                                            }
                                            // Also bridge events to `inner` for any listeners attached directly via
                                            // `EventTarget.prototype.addEventListener.call(w, ...)` (normal listeners were
                                            // already removed from `inner` above so they never double-fire).
                                            addRaw(fb, 'message', (ev) => {
                                                if (state.terminated) return;
                                                try {
                                                    inner.dispatchEvent(new win.MessageEvent('message', {
                                                        data: ev.data,
                                                        origin: ev.origin,
                                                        lastEventId: ev.lastEventId,
                                                        source: ev.source,
                                                        ports: ev.ports ? Array.from(ev.ports) : []
                                                    }));
                                                } catch (_) {}
                                            }, false);
                                            addRaw(fb, 'messageerror', (ev) => {
                                                if (state.terminated) return;
                                                try {
                                                    inner.dispatchEvent(new win.MessageEvent('messageerror', {
                                                        data: ev.data,
                                                        origin: ev.origin,
                                                        lastEventId: ev.lastEventId
                                                    }));
                                                } catch (_) {}
                                            }, false);
                                            addRaw(fb, 'error', (ev) => {
                                                if (state.terminated) return;
                                                try {
                                                    inner.dispatchEvent(new win.ErrorEvent('error', {
                                                        message: ev.message,
                                                        filename: ev.filename,
                                                        lineno: ev.lineno,
                                                        colno: ev.colno,
                                                        error: ev.error
                                                    }));
                                                } catch (_) {}
                                            }, false);
                                            flushQueue();
                                        };
                                        const onViolation = (ev) => {
                                            if (state.ready || state.terminated) return;
                                            const blocked = String((ev && ev.blockedURI) || '');
                                            const dir = String((ev && (ev.effectiveDirective || ev.violatedDirective)) || '');
                                            if (blocked.indexOf('blob') === 0 || blocked === blobURL || dir.indexOf('worker') !== -1 || dir.indexOf('script') !== -1) {
                                                triggerFallback();
                                            }
                                        };
                                        if (readyChannel) {
                                            try {
                                                bc = new win.BroadcastChannel(readyChannel);
                                                bc.onmessage = (ev) => {
                                                    if (ev && ev.data === 0) triggerFallback();
                                                    else markInnerReady();
                                                };
                                            } catch (_) { bc = null; }
                                        }
                                        workerStates.set(inner, state);
                                        win.addEventListener('securitypolicyviolation', onViolation, true);
                                        addRaw(inner, 'message', onInnerReady, true);
                                        addRaw(inner, 'error', (ev) => {
                                            if (state.target !== inner) {
                                                if (ev && typeof ev.stopImmediatePropagation === 'function') ev.stopImmediatePropagation();
                                                if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
                                                return;
                                            }
                                            const msg = String((ev && ev.message) || '');
                                            const isBootstrapLoadErr = !msg || (ev && ev.filename === blobURL) || /security|csp|load failed/i.test(msg);
                                            if (!state.ready && isBootstrapLoadErr) {
                                                if (ev && typeof ev.stopImmediatePropagation === 'function') ev.stopImmediatePropagation();
                                                if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
                                                triggerFallback();
                                            }
                                        }, true);
                                        settleTimer = win.setTimeout(markInnerReady, bc ? 2000 : 150);
                                        return inner;
                                    }
                                } catch (_) {}
                            }
                            return Reflect.construct(t, args, target(nt));
                        }
                    })));
                }
            """)
        }

        sections.append("""
            };
            install(window, undefined, true);
        })();
        """)
        return compactJavaScriptSource(sections.joined(separator: "\n"))
    }

    /// Strips pure-comment lines and redundant leading/trailing indentation from generated JS
    /// while preserving template literals verbatim and keeping `\n` boundaries for ASI safety.
    /// Runs once per cached Space profile to slash per-iframe WKUserScript parse/IPC payload.
    private static func compactJavaScriptSource(_ source: String) -> String {
        var out = String()
        out.reserveCapacity(source.utf8.count / 2)

        var inSingleQuote = false
        var inDoubleQuote = false
        var inTemplate = false
        var inBlockComment = false
        var escaped = false

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if inTemplate {
                out.append(contentsOf: rawLine)
                out.append("\n")
            } else {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    continue
                }
                if !inSingleQuote && !inDoubleQuote && !inBlockComment && trimmed.hasPrefix("//") {
                    continue
                }
                if !inSingleQuote && !inDoubleQuote && !inBlockComment
                    && trimmed.hasPrefix("/*") && trimmed.hasSuffix("*/") && trimmed.count >= 4 {
                    continue
                }
                out.append(trimmed)
                out.append("\n")
            }

            // Track multiline template-literal / block-comment state across line boundaries.
            let bytes = Array(rawLine.utf8)
            var i = 0
            while i < bytes.count {
                let b = bytes[i]
                if inBlockComment {
                    if b == 0x2A && i + 1 < bytes.count && bytes[i + 1] == 0x2F { // */
                        inBlockComment = false
                        i += 2
                        continue
                    }
                    i += 1
                    continue
                }
                if inSingleQuote {
                    if escaped { escaped = false }
                    else if b == 0x5C { escaped = true }
                    else if b == 0x27 { inSingleQuote = false }
                    i += 1
                    continue
                }
                if inDoubleQuote {
                    if escaped { escaped = false }
                    else if b == 0x5C { escaped = true }
                    else if b == 0x22 { inDoubleQuote = false }
                    i += 1
                    continue
                }
                if inTemplate {
                    if escaped { escaped = false }
                    else if b == 0x5C { escaped = true }
                    else if b == 0x60 { inTemplate = false }
                    i += 1
                    continue
                }
                if b == 0x2F && i + 1 < bytes.count {
                    if bytes[i + 1] == 0x2F { break } // //
                    if bytes[i + 1] == 0x2A { inBlockComment = true; i += 2; continue } // /*
                }
                if b == 0x27 { inSingleQuote = true }
                else if b == 0x22 { inDoubleQuote = true }
                else if b == 0x60 { inTemplate = true }
                i += 1
            }
            // Single/double-quoted JS strings cannot span unescaped lines.
            if !escaped {
                inSingleQuote = false
                inDoubleQuote = false
            }
            escaped = false
        }
        return out
    }
}
