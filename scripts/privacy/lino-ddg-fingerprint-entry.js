import ContentFeature, { registerNativeSource, wrapNative } from '../content-feature';
import FingerprintingHardware from '__DDG_CSS_SRC__/injected/src/features/fingerprinting-hardware.js';
import FingerprintingCanvas from '__DDG_CSS_SRC__/injected/src/features/fingerprinting-canvas.js';
import FingerprintingAudio from '__DDG_CSS_SRC__/injected/src/features/fingerprinting-audio.js';
import FingerprintingBattery from '__DDG_CSS_SRC__/injected/src/features/fingerprinting-battery.js';
import FingerprintingTemporaryStorage from '__DDG_CSS_SRC__/injected/src/features/fingerprinting-temporary-storage.js';

function isChallengeFrame() {
    const isChl = (h, p) =>
        /(?:^|\.)(?:challenges\.cloudflare\.com|hcaptcha\.com|recaptcha\.net|arkoselabs\.com|funcaptcha\.com|geetest\.com|captcha-delivery\.com|awswaf\.com)$/.test(h) ||
        (h === 'www.google.com' && p.indexOf('/recaptcha/') === 0);
    let h = (location.hostname || '').toLowerCase();
    let p = (location.pathname || '').toLowerCase();
    if (isChl(h, p)) return true;
    if (!h && window !== window.top) {
        let cur = window;
        try {
            while (!h && cur.parent && cur.parent !== cur) {
                cur = cur.parent;
                h = (cur.location.hostname || '').toLowerCase();
                p = (cur.location.pathname || '').toLowerCase();
            }
        } catch (_) {}
        if (h && isChl(h, p)) return true;
        if (!h && document.referrer) {
            try {
                const u = new URL(document.referrer);
                if (isChl(u.hostname.toLowerCase(), u.pathname.toLowerCase())) return true;
            } catch (_) {}
        }
        const ao = location.ancestorOrigins;
        if (ao && ao.length) {
            for (let i = 0; i < ao.length; i++) {
                try {
                    const u = new URL(ao[i]);
                    if (isChl(u.hostname.toLowerCase(), '')) return true;
                } catch (_) {}
            }
        }
    }
    return false;
}

class LinoSurfaceNormalization extends ContentFeature {
    init(args) {
        const profile = args.profile || {};
        const navProto = globalThis.Navigator?.prototype;

        // 1. Optional surface normalization (general anti-fingerprinting mode; skipped in Space isolation
        //    so CSS @media device-width/DPR stay 100% consistent with WebKit's native window geometry).
        if (profile.normalizeSurface !== false) {
            if (navProto) {
                if (typeof profile.maxTouchPoints === 'number' && navigator.maxTouchPoints !== profile.maxTouchPoints) {
                    this.wrapProperty(navProto, 'maxTouchPoints', { get: () => profile.maxTouchPoints });
                }
                if (typeof profile.webdriver === 'boolean' && navigator.webdriver !== profile.webdriver) {
                    this.wrapProperty(navProto, 'webdriver', { get: () => profile.webdriver });
                }
                if (profile.platform && navigator.platform !== profile.platform) {
                    this.wrapProperty(navProto, 'platform', { get: () => profile.platform });
                }
                if (profile.vendor && navigator.vendor !== profile.vendor) {
                    this.wrapProperty(navProto, 'vendor', { get: () => profile.vendor });
                }
            }

            const scrProto = globalThis.Screen?.prototype;
            if (scrProto && typeof profile.screenWidth === 'number') {
                // Use window.innerWidth/innerHeight (never outerWidth/outerHeight) to avoid
                // WebKit's synchronous GetWindowFrame UI-process IPC.
                this.wrapProperty(scrProto, 'width', {
                    get: () => Math.max(profile.screenWidth, window.innerWidth || 0),
                });
                this.wrapProperty(scrProto, 'height', {
                    get: () => Math.max(profile.screenHeight, window.innerHeight || 0),
                });
                this.wrapProperty(scrProto, 'availWidth', {
                    get: () => Math.max(profile.availWidth, window.innerWidth || 0),
                });
                this.wrapProperty(scrProto, 'availHeight', {
                    get: () => Math.max(profile.availHeight, window.innerHeight || 0),
                });
                this.wrapProperty(scrProto, 'colorDepth', { get: () => profile.colorDepth });
                this.wrapProperty(scrProto, 'pixelDepth', { get: () => profile.pixelDepth });
            }
            if (typeof profile.devicePixelRatio === 'number') {
                this.wrapProperty(globalThis, 'devicePixelRatio', { get: () => profile.devicePixelRatio });
            }

            if (
                Array.isArray(profile.mediaDeviceKinds) &&
                navigator.mediaDevices &&
                typeof navigator.mediaDevices.enumerateDevices === 'function'
            ) {
                const mediaProto = Object.getPrototypeOf(navigator.mediaDevices) || navigator.mediaDevices;
                this.wrapMethod(mediaProto, 'enumerateDevices', function (original) {
                    return original.apply(this, Array.prototype.slice.call(arguments, 1)).then((devices) => {
                        if (Array.isArray(devices) && devices.some((d) => !!(d && d.label))) {
                            return devices;
                        }
                        return profile.mediaDeviceKinds.map((kind) =>
                            Object.freeze({
                                deviceId: '',
                                groupId: '',
                                kind,
                                label: '',
                                toJSON: () => ({ deviceId: '', groupId: '', kind, label: '' }),
                            }),
                        );
                    });
                });
            }
        }

        // 2. Per-Space Language & Accept-Language (lightweight: navigator + SpeechSynthesis + fetch/XHR)
        if (Array.isArray(profile.languages) && profile.languages.length > 0) {
            const langs = Object.freeze(profile.languages.slice());
            const primary = langs[0];
            if (navProto) {
                this.wrapProperty(navProto, 'language', { get: () => primary });
                this.wrapProperty(navProto, 'languages', { get: () => langs });
            }
            // Keep default Intl.* formatter locales aligned with navigator.language (0 DOM/scroll tax).
            if (globalThis.Intl) {
                const isDefLoc = (v) => v === undefined || (Array.isArray(v) && v.length === 0);
                const intlCtors = [
                    'DateTimeFormat',
                    'NumberFormat',
                    'Collator',
                    'PluralRules',
                    'RelativeTimeFormat',
                    'ListFormat',
                    'Segmenter',
                    'DisplayNames',
                ];
                for (let idx = 0; idx < intlCtors.length; idx += 1) {
                    const ctorName = intlCtors[idx];
                    const OrigCtor = globalThis.Intl[ctorName];
                    if (typeof OrigCtor !== 'function') continue;
                    const CtorProxy = new Proxy(OrigCtor, {
                        construct(target, argList, newTarget) {
                            const next = isDefLoc(argList[0])
                                ? [primary].concat(Array.prototype.slice.call(argList, 1))
                                : argList;
                            return Reflect.construct(target, next, newTarget === CtorProxy ? target : newTarget);
                        },
                        apply(target, thisArg, argList) {
                            const next = isDefLoc(argList[0])
                                ? [primary].concat(Array.prototype.slice.call(argList, 1))
                                : argList;
                            return Reflect.apply(target, thisArg, next);
                        },
                    });
                    try {
                        registerNativeSource(CtorProxy, OrigCtor);
                        Object.defineProperty(OrigCtor.prototype, 'constructor', {
                            value: CtorProxy,
                            writable: true,
                            enumerable: false,
                            configurable: true,
                        });
                        this.defineProperty(globalThis.Intl, ctorName, {
                            value: CtorProxy,
                            writable: true,
                            enumerable: false,
                            configurable: true,
                        });
                    } catch (_) {}
                }
            }
            // Keep Date.prototype.toString/toTimeString parenthesized timezone name aligned with navigator.language
            // (zero hot-path Date construction/epoch overhead).
            if (globalThis.Date?.prototype && globalThis.Intl?.DateTimeFormat) {
                const formatLocalizedTzName = (date) => {
                    try {
                        const parts = new globalThis.Intl.DateTimeFormat(primary, {
                            timeZoneName: 'long',
                        }).formatToParts(date);
                        for (let i = 0; i < parts.length; i += 1) {
                            if (parts[i].type === 'timeZoneName' && parts[i].value) {
                                return parts[i].value;
                            }
                        }
                    } catch (_) {}
                    return null;
                };
                const localizeTzLabel = (date, str) => {
                    if (typeof str !== 'string') return str;
                    const openIdx = str.lastIndexOf(' (');
                    if (openIdx === -1 || !str.endsWith(')')) return str;
                    const tzName = formatLocalizedTzName(date);
                    if (!tzName) return str;
                    return str.slice(0, openIdx + 2) + tzName + ')';
                };
                this.wrapMethod(globalThis.Date.prototype, 'toString', function (original) {
                    const str = original.call(this);
                    return localizeTzLabel(this, str);
                });
                this.wrapMethod(globalThis.Date.prototype, 'toTimeString', function (original) {
                    const str = original.call(this);
                    return localizeTzLabel(this, str);
                });
            }
            if (globalThis.SpeechSynthesis?.prototype) {
                const primaryLower = primary.toLowerCase();
                const base = primaryLower.split('-')[0];
                this.wrapMethod(globalThis.SpeechSynthesis.prototype, 'getVoices', function (original) {
                    const voices = original.apply(this, Array.prototype.slice.call(arguments, 1));
                    if (!Array.isArray(voices) || voices.length < 2) return voices;
                    const exact = [];
                    const baseList = [];
                    const rest = [];
                    for (let i = 0; i < voices.length; i++) {
                        const v = voices[i];
                        const vl = String((v && v.lang) || '').toLowerCase().replace('_', '-');
                        if (vl === primaryLower) exact.push(v);
                        else if (vl === base || vl.indexOf(base + '-') === 0) baseList.push(v);
                        else rest.push(v);
                    }
                    return exact.concat(baseList, rest);
                });
            }
        }

        if (typeof profile.acceptLanguage === 'string' && profile.acceptLanguage) {
            const acceptLang = profile.acceptLanguage;
            const defaultInit = { headers: { 'Accept-Language': acceptLang } };
            const isActiveChallenge = () => {
                try {
                    return !!globalThis._cf_chl_opt;
                } catch (_) {
                    return false;
                }
            };
            if (typeof globalThis.fetch === 'function') {
                const origFetch = globalThis.fetch;
                const wrappedFetch = wrapNative(origFetch, function (input, init) {
                    if (isActiveChallenge()) {
                        return origFetch.apply(this, arguments);
                    }
                    const isReq = typeof globalThis.Request === 'function' && input instanceof globalThis.Request;
                    if (init === undefined && !isReq) {
                        return origFetch.call(this, input, defaultInit);
                    }
                    try {
                        if (isReq && init === undefined) {
                            if (!input.headers.has('Accept-Language') && input.body == null) {
                                const h = new globalThis.Headers(input.headers);
                                h.set('Accept-Language', acceptLang);
                                return origFetch.call(this, input, { headers: h });
                            }
                        } else if (!(isReq && input.body != null && !(init && 'body' in init))) {
                            const src = (init && init.headers) || (isReq ? input.headers : undefined);
                            const h = new globalThis.Headers(src);
                            if (!h.has('Accept-Language')) {
                                h.set('Accept-Language', acceptLang);
                                return origFetch.call(this, input, Object.assign({}, init, { headers: h }));
                            }
                        }
                    } catch (_) {}
                    return origFetch.apply(this, arguments);
                });
                try {
                    this.defineProperty(globalThis, 'fetch', {
                        value: wrappedFetch,
                        writable: true,
                        enumerable: true,
                        configurable: true,
                    });
                } catch (_) {}
            }
            if (globalThis.XMLHttpRequest?.prototype) {
                const xhrProto = globalThis.XMLHttpRequest.prototype;
                const langSet = new WeakSet();
                const origSetHeader = xhrProto.setRequestHeader;
                this.wrapMethod(xhrProto, 'open', function (original) {
                    langSet.delete(this);
                    return original.apply(this, Array.prototype.slice.call(arguments, 1));
                });
                this.wrapMethod(xhrProto, 'setRequestHeader', function (original, name) {
                    if (typeof name === 'string' && name.toLowerCase() === 'accept-language') {
                        langSet.add(this);
                    }
                    return original.apply(this, Array.prototype.slice.call(arguments, 1));
                });
                this.wrapMethod(xhrProto, 'send', function (original) {
                    if (!langSet.has(this) && !isActiveChallenge()) {
                        try {
                            origSetHeader.call(this, 'Accept-Language', acceptLang);
                        } catch (_) {}
                    }
                    return original.apply(this, Array.prototype.slice.call(arguments, 1));
                });
            }
        }

        // 3. WebGL masking (only when explicitly requested; native Apple GPU passes through untouched in Space mode)
        if (profile.wrapWebGL !== false && (profile.webGLVendor || profile.webGLRenderer)) {
            const wrapWebGLContext = (contextType, isWebGL2) => {
                if (!contextType || !contextType.prototype) return;
                const versionStr = isWebGL2 ? 'WebGL 2.0' : profile.webGLVersion;
                const glslStr = isWebGL2 ? 'WebGL GLSL ES 3.00' : profile.webGLShadingLanguageVersion;
                this.wrapMethod(contextType.prototype, 'getParameter', function (original, p) {
                    if (p === 37445 && profile.webGLVendor) return profile.webGLVendor;
                    if (p === 37446 && profile.webGLRenderer) return profile.webGLRenderer;
                    if (p === 7936 && profile.webGLVendor) return profile.webGLVendor;
                    if (p === 7937 && profile.webGLRendererName) return profile.webGLRendererName;
                    if (p === 7938 && versionStr) return versionStr;
                    if (p === 35724 && glslStr) return glslStr;
                    return original.apply(this, Array.prototype.slice.call(arguments, 1));
                });
            };
            wrapWebGLContext(globalThis.WebGLRenderingContext, false);
            wrapWebGLContext(globalThis.WebGL2RenderingContext, true);
        }

        // 4. Lean WebRTC IP-leak guard (supplements native WebKit ICE/interface filtering so STUN/TURN UDP
        //    cannot bypass HTTP CONNECT proxies). Zero EventTarget prototype patching.
        if (profile.preventWebRTCLeak === true && typeof globalThis.RTCPeerConnection === 'function') {
            const stripSDP = (sdp) =>
                typeof sdp === 'string'
                    ? sdp.split(/\r?\n/).filter((line) => !line.startsWith('a=candidate:')).join('\r\n')
                    : sdp;
            const sanitizeDesc = (desc) => {
                if (!desc || typeof desc.sdp !== 'string') return desc;
                const clean = stripSDP(desc.sdp);
                if (clean === desc.sdp) return desc;
                try {
                    if (typeof globalThis.RTCSessionDescription === 'function') {
                        return new globalThis.RTCSessionDescription({ type: desc.type, sdp: clean });
                    }
                } catch (_) {}
                return { type: desc.type, sdp: clean };
            };
            const noIceServers = (cfg) => Object.assign({}, cfg || {}, { iceServers: [] });
            const pcProto = globalThis.RTCPeerConnection.prototype;
            this.wrapMethod(pcProto, 'setConfiguration', function (original, cfg) {
                return original.call(this, noIceServers(cfg));
            });
            for (const m of ['createOffer', 'createAnswer']) {
                this.wrapMethod(pcProto, m, function (original) {
                    const res = original.apply(this, Array.prototype.slice.call(arguments, 1));
                    return res && typeof res.then === 'function' ? res.then(sanitizeDesc) : res;
                });
            }
            for (const p of ['localDescription', 'currentLocalDescription', 'pendingLocalDescription']) {
                const origDesc = Object.getOwnPropertyDescriptor(pcProto, p);
                if (origDesc && typeof origDesc.get === 'function') {
                    const origGet = origDesc.get;
                    this.wrapProperty(pcProto, p, {
                        get() {
                            return sanitizeDesc(origGet.call(this));
                        },
                    });
                }
            }
            const OrigPC = globalThis.RTCPeerConnection;
            const WrappedPC = new Proxy(OrigPC, {
                construct(target, argList, newTarget) {
                    const nextArgs = Array.prototype.slice.call(argList);
                    nextArgs[0] = noIceServers(nextArgs[0]);
                    return Reflect.construct(target, nextArgs, newTarget === WrappedPC ? target : newTarget);
                },
            });
            try {
                registerNativeSource(WrappedPC, OrigPC);
                Object.defineProperty(OrigPC.prototype, 'constructor', {
                    value: WrappedPC,
                    writable: true,
                    enumerable: false,
                    configurable: true,
                });
                const pcDesc = Object.getOwnPropertyDescriptor(globalThis, 'RTCPeerConnection');
                if (pcDesc && pcDesc.configurable === false) {
                    globalThis.RTCPeerConnection = WrappedPC;
                } else {
                    this.defineProperty(globalThis, 'RTCPeerConnection', {
                        value: WrappedPC,
                        writable: true,
                        enumerable: false,
                        configurable: true,
                    });
                }
                if (globalThis.webkitRTCPeerConnection === OrigPC) {
                    globalThis.webkitRTCPeerConnection = WrappedPC;
                }
            } catch (_) {}
        }
    }
}

(function () {
    if (window !== window.top && location.protocol === 'file:') {
        return;
    }
    try {
        if (isChallengeFrame()) return;
    } catch (_) {}

    const guardKey = Symbol.for('lino.ddg.fp');
    if (globalThis[guardKey]) return;
    try {
        Object.defineProperty(globalThis, guardKey, {
            value: true,
            enumerable: false,
            configurable: true,
        });
    } catch (_) {}

    const rawProfile = '$LINO_PRIVACY_PROFILE_JSON$';
    const profile =
        rawProfile && typeof rawProfile === 'object'
            ? rawProfile
            : {
                  hardwareConcurrency: 8,
                  deviceMemory: 8,
                  maxTouchPoints: 0,
                  webdriver: false,
                  platform: 'MacIntel',
                  vendor: 'Apple Computer, Inc.',
                  screenWidth: 1440,
                  screenHeight: 900,
                  availWidth: 1440,
                  availHeight: 877,
                  colorDepth: 24,
                  pixelDepth: 24,
                  devicePixelRatio: 2,
                  webGLVendor: 'Apple Inc.',
                  webGLRenderer: 'Apple GPU',
                  webGLRendererName: 'WebKit WebGL',
                  webGLVersion: 'WebGL 1.0',
                  webGLShadingLanguageVersion: 'WebGL GLSL ES 1.0',
                  mediaDeviceKinds: ['audioinput', 'audiooutput', 'videoinput'],
                  normalizeSurface: true,
                  wrapWebGL: true,
                  preventWebRTCLeak: false,
              };

    const domain = (location.hostname || 'localhost').toLowerCase();
    const sessionKey = String(profile.sessionKey || 'lino-session-v1');
    const hardwareSettings = {};
    if (typeof profile.hardwareConcurrency === 'number') {
        hardwareSettings.hardwareConcurrency = { type: 'number', value: profile.hardwareConcurrency };
    }
    if (typeof profile.deviceMemory === 'number') {
        hardwareSettings.deviceMemory = { type: 'number', value: profile.deviceMemory };
    }

    const args = {
        platform: { name: 'macos' },
        site: { domain, url: location.href, isBroken: false, allowlisted: false },
        sessionKey,
        profile,
        featureSettings: {
            fingerprintingHardware: hardwareSettings,
            fingerprintingCanvas: {
                additionalEnabledCheck: 'enabled',
                webGl: 'disabled',
            },
            fingerprintingAudio: {},
            fingerprintingBattery: {},
            fingerprintingTemporaryStorage: {},
            linoSurfaceNormalization: {},
        },
    };

    const importConfig = { injectName: 'apple' };
    const features = [
        ['fingerprintingHardware', FingerprintingHardware],
        ['fingerprintingCanvas', FingerprintingCanvas],
        ['fingerprintingAudio', FingerprintingAudio],
        ['fingerprintingBattery', FingerprintingBattery],
        ['fingerprintingTemporaryStorage', FingerprintingTemporaryStorage],
        ['linoSurfaceNormalization', LinoSurfaceNormalization],
    ];

    for (const [name, FeatureClass] of features) {
        try {
            const feature = new FeatureClass(name, importConfig, {}, args);
            feature.init(args);
        } catch (_) {}
    }
})();
