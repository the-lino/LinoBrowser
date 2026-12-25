import Foundation
@preconcurrency import WebKit

// swiftlint:disable type_body_length function_body_length
struct FingerprintingProtectionProfile: Equatable {
    let hardwareConcurrency: Int
    let deviceMemory: Int
    let maxTouchPoints: Int
    let webdriver: Bool
    let platform: String
    let vendor: String
    let language: String
    let languages: [String]
    let screenWidth: Int
    let screenHeight: Int
    let availWidth: Int
    let availHeight: Int
    let colorDepth: Int
    let pixelDepth: Int
    let devicePixelRatio: Double
    let webGLVendor: String
    let webGLRenderer: String
    let webGLRendererName: String
    let webGLVersion: String
    let webGLShadingLanguageVersion: String
    let canvasShift: Int
    let audioNoise: Double
    let audioBucketSize: Int
    let mediaDeviceKinds: [String]

    static let balanced = FingerprintingProtectionProfile(
        hardwareConcurrency: 8,
        deviceMemory: 8,
        maxTouchPoints: 0,
        webdriver: false,
        platform: "MacIntel",
        vendor: "Apple Computer, Inc.",
        language: "en-US",
        languages: ["en-US", "en"],
        screenWidth: 1440,
        screenHeight: 900,
        availWidth: 1440,
        availHeight: 877,
        colorDepth: 24,
        pixelDepth: 24,
        devicePixelRatio: 2,
        webGLVendor: "Apple Inc.",
        webGLRenderer: "Apple GPU",
        webGLRendererName: "WebKit WebGL",
        webGLVersion: "WebGL 1.0",
        webGLShadingLanguageVersion: "WebGL GLSL ES 1.0",
        canvasShift: 1,
        audioNoise: 0.000_015_258_789_062_5,
        audioBucketSize: 64,
        mediaDeviceKinds: ["audioinput", "audiooutput", "videoinput"]
    )

    func scriptSource() -> String {
        let profileObject: [String: Any] = [
            "audioBucketSize": audioBucketSize,
            "audioNoise": audioNoise,
            "availHeight": availHeight,
            "availWidth": availWidth,
            "canvasShift": canvasShift,
            "colorDepth": colorDepth,
            "deviceMemory": deviceMemory,
            "devicePixelRatio": devicePixelRatio,
            "hardwareConcurrency": hardwareConcurrency,
            "language": language,
            "languages": languages,
            "maxTouchPoints": maxTouchPoints,
            "mediaDeviceKinds": mediaDeviceKinds,
            "pixelDepth": pixelDepth,
            "platform": platform,
            "screenHeight": screenHeight,
            "screenWidth": screenWidth,
            "vendor": vendor,
            "webdriver": webdriver,
            "webGLRenderer": webGLRenderer,
            "webGLRendererName": webGLRendererName,
            "webGLShadingLanguageVersion": webGLShadingLanguageVersion,
            "webGLVendor": webGLVendor,
            "webGLVersion": webGLVersion
        ]

        guard JSONSerialization.isValidJSONObject(profileObject),
              let data = try? JSONSerialization.data(withJSONObject: profileObject, options: [.sortedKeys]),
              let profileJSON = String(data: data, encoding: .utf8)
        else {
            return ""
        }

        return """
        (function () {
            if (window !== window.top) {
                var __linoFpProto = location.protocol;
                if (__linoFpProto !== 'http:' && __linoFpProto !== 'https:') return;
            }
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

            if (window.__linoFingerprintingProtectionInstalled) {
                return;
            }
            try {
                Object.defineProperty(window, '__linoFingerprintingProtectionInstalled', {
                    value: true,
                    enumerable: false,
                    configurable: true
                });
            } catch (_) {}

            const profile = \(profileJSON);

            const nativeNames = new WeakMap();
            const origFnToString = Function.prototype.toString;
            let sameOriginRoot = window;
            try {
                while (sameOriginRoot.parent && sameOriginRoot.parent !== sameOriginRoot) {
                    if (sameOriginRoot.parent.Function) sameOriginRoot = sameOriginRoot.parent;
                    else break;
                }
            } catch (_) {}
            const delegateRoot = sameOriginRoot !== window ? sameOriginRoot : null;
            let inRootFallback = false;
            const patchedToString = ({ toString() {
                const name = nativeNames.get(this);
                if (name !== undefined) {
                    return 'function ' + name + '() {\\n    [native code]\\n}';
                }
                if (!inRootFallback && delegateRoot) {
                    inRootFallback = true;
                    try {
                        return delegateRoot.Function.prototype.toString.call(this);
                    } catch (_) {} finally {
                        inRootFallback = false;
                    }
                }
                return origFnToString.call(this);
            } }).toString;
            nativeNames.set(patchedToString, 'toString');
            try {
                Object.defineProperty(Function.prototype, 'toString', {
                    value: patchedToString,
                    writable: true,
                    enumerable: false,
                    configurable: true
                });
            } catch (_) {}

            function markNative(fn, name) {
                if (typeof fn === 'function') {
                    nativeNames.set(fn, name);
                }
                return fn;
            }

            function defineValue(target, property, value) {
                if (!target) return;
                try {
                    const origDesc = Object.getOwnPropertyDescriptor(target, property);
                    const origGet = origDesc && typeof origDesc.get === 'function' ? origDesc.get : null;
                    const getter = markNative(({ [property]() { if (origGet) origGet.call(this); return value; } })[property], 'get ' + property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        get: getter
                    });
                } catch (_) {}
            }

            function defineGetter(target, property, getterFn) {
                if (!target) return;
                try {
                    const origDesc = Object.getOwnPropertyDescriptor(target, property);
                    const origGet = origDesc && typeof origDesc.get === 'function' ? origDesc.get : null;
                    const getter = markNative(({ [property]() { if (origGet) origGet.call(this); return getterFn.apply(this, arguments); } })[property], 'get ' + property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        get: getter
                    });
                } catch (_) {}
            }

            function wrapMethod(target, property, wrapper) {
                if (!target || typeof target[property] !== 'function') return;
                const original = target[property];
                try {
                    const wrapped = markNative(wrapper(original), property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        writable: true,
                        value: wrapped
                    });
                } catch (_) {}
            }

            const navProto = Navigator.prototype;
            defineValue(navProto, 'hardwareConcurrency', profile.hardwareConcurrency);
            if ('deviceMemory' in navigator) {
                defineValue(navProto, 'deviceMemory', profile.deviceMemory);
            }
            if (navigator.maxTouchPoints !== profile.maxTouchPoints) {
                defineValue(navProto, 'maxTouchPoints', profile.maxTouchPoints);
            }
            if (navigator.webdriver !== profile.webdriver) {
                defineValue(navProto, 'webdriver', profile.webdriver);
            }
            if (navigator.platform !== profile.platform) {
                defineValue(navProto, 'platform', profile.platform);
            }
            if (navigator.vendor !== profile.vendor) {
                defineValue(navProto, 'vendor', profile.vendor);
            }

            const scrProto = Screen.prototype;
            defineGetter(scrProto, 'width', function () {
                return Math.max(profile.screenWidth, window.outerWidth || 0);
            });
            defineGetter(scrProto, 'height', function () {
                return Math.max(profile.screenHeight, window.outerHeight || 0);
            });
            defineGetter(scrProto, 'availWidth', function () {
                return Math.max(profile.availWidth, window.outerWidth || 0);
            });
            defineGetter(scrProto, 'availHeight', function () {
                return Math.max(profile.availHeight, window.outerHeight || 0);
            });
            defineValue(scrProto, 'colorDepth', profile.colorDepth);
            defineValue(scrProto, 'pixelDepth', profile.pixelDepth);
            defineValue(window, 'devicePixelRatio', profile.devicePixelRatio);

            if (navigator.mediaDevices && typeof navigator.mediaDevices.enumerateDevices === 'function') {
                const mediaProto = Object.getPrototypeOf(navigator.mediaDevices) || navigator.mediaDevices;
                wrapMethod(mediaProto, 'enumerateDevices', function (original) {
                    return function () {
                        return original.apply(this, arguments).then(function (devices) {
                            if (Array.isArray(devices) && devices.some(function (d) { return !!(d && d.label); })) {
                                return devices;
                            }
                            return profile.mediaDeviceKinds.map(function (kind) {
                                return Object.freeze({
                                    deviceId: '',
                                    groupId: '',
                                    kind: kind,
                                    label: '',
                                    toJSON: function () { return { deviceId: '', groupId: '', kind: kind, label: '' }; }
                                });
                            });
                        });
                    };
                });
            }

            function mutatePixelData(data, w, h) {
                if (!data || !data.length || w < 3 || h < 3 || w * h > 262144) return false;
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

                const shift = profile.canvasShift;
                const rowStride = w * 4;
                const edits = [];
                for (let y = 1; y < h - 1; y++) {
                    let idx = (y * w + 1) * 4;
                    for (let x = 1; x < w - 1; x++, idx += 4) {
                        if (data[idx + 3] !== 255) continue;
                        const r = data[idx], g = data[idx + 1], b = data[idx + 2];
                        const isEdge =
                            data[idx - 4] !== r || data[idx - 3] !== g || data[idx - 2] !== b || data[idx - 1] !== 255 ||
                            data[idx + 4] !== r || data[idx + 5] !== g || data[idx + 6] !== b || data[idx + 7] !== 255 ||
                            data[idx - rowStride] !== r || data[idx - rowStride + 1] !== g || data[idx - rowStride + 2] !== b || data[idx - rowStride + 3] !== 255 ||
                            data[idx + rowStride] !== r || data[idx + rowStride + 1] !== g || data[idx + rowStride + 2] !== b || data[idx + rowStride + 3] !== 255;
                        if (!isEdge || ((x * 31 + y * 17) & 7) !== 0) continue;
                        const nr = r > 255 - shift ? r - shift : r + shift;
                        const ng = g > 255 - shift ? g - shift : g + shift;
                        edits.push(idx, nr, idx + 1, ng);
                    }
                }
                for (let i = 0; i < edits.length; i += 2) {
                    data[edits[i]] = edits[i + 1];
                }
                return edits.length > 0;
            }

            const ctx2dProto = window.CanvasRenderingContext2D && CanvasRenderingContext2D.prototype;
            const origGetImageData = ctx2dProto && ctx2dProto.getImageData;
            const origCreateElement = window.Document && Document.prototype && Document.prototype.createElement;

            function cloneAndSanitizeCanvas(canvas) {
                if (!canvas || !origGetImageData || !origCreateElement) return canvas;
                const w = canvas.width || 0;
                const h = canvas.height || 0;
                if (w < 3 || h < 3 || w * h > 262144) return canvas;
                try {
                    const clone = origCreateElement.call(document, 'canvas');
                    clone.width = w;
                    clone.height = h;
                    const ctx = clone.getContext('2d');
                    if (!ctx) return canvas;
                    ctx.drawImage(canvas, 0, 0);
                    const img = origGetImageData.call(ctx, 0, 0, w, h);
                    if (mutatePixelData(img.data, w, h)) {
                        ctx.putImageData(img, 0, 0);
                        return clone;
                    }
                } catch (_) {}
                return canvas;
            }

            const canvasProto = window.HTMLCanvasElement && HTMLCanvasElement.prototype;
            wrapMethod(canvasProto, 'toDataURL', function (original) {
                return function () { return original.apply(cloneAndSanitizeCanvas(this), arguments); };
            });
            wrapMethod(canvasProto, 'toBlob', function (original) {
                return function () { return original.apply(cloneAndSanitizeCanvas(this), arguments); };
            });
            wrapMethod(ctx2dProto, 'getImageData', function (original) {
                return function () {
                    const result = original.apply(this, arguments);
                    const c = this && this.canvas;
                    if (!c || !result || !result.data) return result;
                    const w = result.width || 0;
                    const h = result.height || 0;
                    if (w >= 3 && h >= 3 && w * h <= 262144) {
                        mutatePixelData(result.data, w, h);
                    }
                    return result;
                };
            });

            function wrapWebGLContext(contextType, isWebGL2) {
                if (!contextType || !contextType.prototype) return;
                const versionStr = isWebGL2
                    ? 'WebGL 2.0'
                    : profile.webGLVersion;
                const glslStr = isWebGL2
                    ? 'WebGL GLSL ES 3.00'
                    : profile.webGLShadingLanguageVersion;
                wrapMethod(contextType.prototype, 'getParameter', function (original) {
                    return function (p) {
                        if (p === 37445) return profile.webGLVendor;
                        if (p === 37446) return profile.webGLRenderer;
                        if (p === 7936) return profile.webGLVendor;
                        if (p === 7937) return profile.webGLRendererName;
                        if (p === 7938) return versionStr;
                        if (p === 35724) return glslStr;
                        return original.apply(this, arguments);
                    };
                });
            }
            wrapWebGLContext(window.WebGLRenderingContext, false);
            wrapWebGLContext(window.WebGL2RenderingContext, true);

            if (window.OfflineAudioContext && window.OfflineAudioContext.prototype) {
                wrapMethod(window.OfflineAudioContext.prototype, 'startRendering', function (original) {
                    return function () {
                        return Promise.resolve(original.apply(this, arguments)).then(function (buffer) {
                            if (!buffer || typeof buffer.numberOfChannels !== 'number') return buffer;
                            const stride = Math.max(profile.audioBucketSize, 32);
                            const noise = profile.audioNoise;
                            for (let ch = 0; ch < buffer.numberOfChannels; ch += 1) {
                                try {
                                    const samples = buffer.getChannelData(ch);
                                    for (let i = 0; i < samples.length; i += stride) {
                                        samples[i] = Math.fround((samples[i] || 0) + noise);
                                    }
                                } catch (_) {}
                            }
                            return buffer;
                        });
                    };
                });
            }

            if (window.AnalyserNode && window.AnalyserNode.prototype) {
                const aProto = window.AnalyserNode.prototype;
                const sanitizeArr = function (values, isFloat) {
                    if (!values || typeof values.length !== 'number') return;
                    const stride = Math.max(profile.audioBucketSize, 16);
                    const noise = profile.audioNoise;
                    if (isFloat) {
                        for (let i = 0; i < values.length; i += stride) {
                            values[i] = Math.fround((values[i] || 0) + noise);
                        }
                    } else {
                        for (let i = 0; i < values.length; i += stride) {
                            values[i] = Math.min(255, (values[i] || 0) + 1);
                        }
                    }
                };
                wrapMethod(aProto, 'getFloatFrequencyData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, true); return r; }; });
                wrapMethod(aProto, 'getFloatTimeDomainData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, true); return r; }; });
                wrapMethod(aProto, 'getByteFrequencyData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, false); return r; }; });
                wrapMethod(aProto, 'getByteTimeDomainData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, false); return r; }; });
            }
        })();
        """
    }
}

// swiftlint:enable type_body_length function_body_length

final class BrowserPrivacyService {
    private enum StaticRuleListIdentifier: String, CaseIterable {
        case allCookies = "com.linobrowser.privacy.cookies.all.v1"
        case agentLite = "com.linobrowser.agent.lite.v2"
    }

    private static let legacyRuleListIdentifiers = [
        "com.linobrowser.privacy.trackers.v1",
        "com.linobrowser.privacy.adblock.v1",
        "com.linobrowser.privacy.trackers.easyprivacy.v2",
        "com.linobrowser.privacy.adblock.core.v2",
        "com.linobrowser.privacy.adblock.easylist.v2",
        "com.linobrowser.privacy.adblock.regional.v2",
        "com.linobrowser.privacy.adblock.cosmetic.v2",
        "com.linobrowser.privacy.cookies.third-party.v1",
        "com.linobrowser.agent.lite.v1"
    ]

    static let shared = BrowserPrivacyService()

    private let ruleListStore = WKContentRuleListStore.default()!
    private let cacheLock = NSLock()
    private var cachedRuleLists: [String: WKContentRuleList] = [:]
    private var pendingRuleListCallbacks: [String: [(WKContentRuleList?) -> Void]] = [:]

    init() {
        cleanupLegacyRuleLists()
    }

    private func cleanupLegacyRuleLists() {
        for legacyIdentifier in Self.legacyRuleListIdentifiers {
            ruleListStore.removeContentRuleList(forIdentifier: legacyIdentifier) { _ in }
        }
    }

    func needsContentRuleLists(for privacySettings: SpacePrivacySettings, liteMode: Bool) -> Bool {
        !AdBlockBucket.activeBuckets(for: privacySettings).isEmpty
            || !auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode).isEmpty
    }

    /// Synchronous 0ms rule-list swap when all required rule lists are already cached in memory.
    /// Returns `true` if applied synchronously, `false` if async compilation/loading is needed.
    @MainActor
    @discardableResult
    func applyCachedContentRuleListsIfReady(
        to contentController: WKUserContentController,
        privacySettings: SpacePrivacySettings,
        url: URL?,
        liteMode: Bool
    ) -> Bool {
        guard let adBlockLists = AdBlockEngine.shared.cachedRuleListsIfReady(for: privacySettings, url: url) else {
            return false
        }

        let auxIDs = auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode)
        var auxLists: [WKContentRuleList] = []
        cacheLock.lock()
        for id in auxIDs {
            guard let cached = cachedRuleLists[id] else {
                cacheLock.unlock()
                return false
            }
            auxLists.append(cached)
        }
        cacheLock.unlock()

        contentController.removeAllContentRuleLists()
        for ruleList in adBlockLists + auxLists {
            contentController.add(ruleList)
        }
        return true
    }

    func applyContentRuleLists(
        to contentController: WKUserContentController,
        privacySettings: SpacePrivacySettings,
        url: URL? = nil,
        liteMode: Bool,
        shouldApply: (() -> Bool)? = nil,
        completion: @escaping () -> Void
    ) {
        if let shouldApply, !shouldApply() {
            completion()
            return
        }

        if Thread.isMainThread,
           MainActor.assumeIsolated({
               applyCachedContentRuleListsIfReady(
                   to: contentController,
                   privacySettings: privacySettings,
                   url: url,
                   liteMode: liteMode
               )
           })
        {
            completion()
            return
        }

        let auxIDs = auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode)
        let group = DispatchGroup()
        let listsLock = NSLock()
        var adBlockLists: [WKContentRuleList] = []
        var auxLists = [WKContentRuleList?](repeating: nil, count: auxIDs.count)

        group.enter()
        AdBlockEngine.shared.ruleLists(for: privacySettings, url: url) { lists in
            listsLock.lock()
            adBlockLists = lists
            listsLock.unlock()
            group.leave()
        }

        for (index, identifier) in auxIDs.enumerated() {
            group.enter()
            contentRuleList(for: identifier) { ruleList in
                listsLock.lock()
                auxLists[index] = ruleList
                listsLock.unlock()
                group.leave()
            }
        }

        group.notify(queue: .main) {
            if let shouldApply, !shouldApply() {
                completion()
                return
            }
            contentController.removeAllContentRuleLists()
            for ruleList in adBlockLists + auxLists.compactMap({ $0 }) {
                contentController.add(ruleList)
            }
            completion()
        }
    }

    static func privacyScripts(for privacySettings: SpacePrivacySettings) -> [BrowserUserScript] {
        guard privacySettings.blockFingerprinting else { return [] }

        return [
            BrowserUserScript(
                name: "lino-fingerprinting-protection",
                source: fingerprintingProtectionScriptSource(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        ]
    }

    private static let cachedBalancedScriptSource: String = FingerprintingProtectionProfile.balanced.scriptSource()

    static func fingerprintingProtectionScriptSource() -> String {
        cachedBalancedScriptSource
    }

    private func auxiliaryRuleListIdentifiers(
        for privacySettings: SpacePrivacySettings,
        liteMode: Bool
    ) -> [String] {
        var identifiers: [String] = []

        switch privacySettings.cookiesPolicy {
        case .allowAll, .blockThirdParty:
            // `.blockThirdParty` is enforced natively via WebKit ITP + `_setStorageBlockingPolicy(1)`
            // so Safari's OAuth popup heuristics and Storage Access API keep working for Google/SSO login.
            break
        case .blockAll:
            identifiers.append(StaticRuleListIdentifier.allCookies.rawValue)
        }

        if liteMode {
            identifiers.append(StaticRuleListIdentifier.agentLite.rawValue)
        }

        return identifiers
    }

    private func contentRuleList(
        for identifier: String,
        completion: @escaping (WKContentRuleList?) -> Void
    ) {
        cacheLock.lock()
        if let cachedRuleList = cachedRuleLists[identifier] {
            cacheLock.unlock()
            completion(cachedRuleList)
            return
        }

        if pendingRuleListCallbacks[identifier] != nil {
            pendingRuleListCallbacks[identifier, default: []].append(completion)
            cacheLock.unlock()
            return
        }

        pendingRuleListCallbacks[identifier] = [completion]
        cacheLock.unlock()

        ruleListStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] ruleList, _ in
            guard let self else { return }
            if let ruleList {
                self.finishLoadingRuleList(identifier, ruleList: ruleList)
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                guard let encoded = Self.encodedRuleList(for: identifier) else {
                    self.finishLoadingRuleList(identifier, ruleList: nil)
                    return
                }

                DispatchQueue.main.async {
                    self.ruleListStore.compileContentRuleList(
                        forIdentifier: identifier,
                        encodedContentRuleList: encoded
                    ) { [weak self] compiled, error in
                        if let error {
                            print("Failed to compile privacy rule list \(identifier): \(error.localizedDescription)")
                        }
                        self?.finishLoadingRuleList(identifier, ruleList: compiled)
                    }
                }
            }
        }
    }

    private func finishLoadingRuleList(_ identifier: String, ruleList: WKContentRuleList?) {
        cacheLock.lock()
        if let ruleList {
            cachedRuleLists[identifier] = ruleList
        }
        let callbacks = pendingRuleListCallbacks.removeValue(forKey: identifier) ?? []
        cacheLock.unlock()

        callbacks.forEach { $0(ruleList) }
    }

    private static func encodedRuleList(for identifier: String) -> String? {
        switch identifier {
        case StaticRuleListIdentifier.allCookies.rawValue:
            return encodeRules([
                [
                    "trigger": ["url-filter": ".*"],
                    "action": ["type": "block-cookies"]
                ]
            ])
        case StaticRuleListIdentifier.agentLite.rawValue:
            return encodeRules([
                [
                    "trigger": [
                        "url-filter": "^https?://",
                        "resource-type": ["image", "media"]
                    ],
                    "action": ["type": "block"]
                ]
            ])
        default:
            return nil
        }
    }

    private static func loadBundledRuleList(named resourceName: String) -> String? {
        let bundles = [Bundle.main, Bundle(for: BrowserPrivacyService.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: resourceName, withExtension: "json", subdirectory: "ContentBlockers")
                ?? bundle.url(forResource: resourceName, withExtension: "json"),
               let contents = try? String(contentsOf: url, encoding: .utf8) {
                return contents
            }
        }
        print("Missing bundled content blocker resource: \(resourceName).json")
        return nil
    }

    static func regexForDomain(_ domain: String) -> String {
        let escapedDomain = NSRegularExpression.escapedPattern(for: domain)
        // WebKit Content Blocker uses a restricted DFA regex engine (no `(?:...)` or `|`).
        // WebKit normalizes HTTP(S) URLs to include a trailing `/` or `:port`.
        return "^https?://([^/]+\\.)?\(escapedDomain)[/:]"
    }

    private static func encodeRules(_ rules: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let encoded = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return encoded
    }
}
