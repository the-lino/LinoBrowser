import ContentFeature from '../content-feature';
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
        const profile = args.profile;
        const navProto = globalThis.Navigator?.prototype;
        if (navProto) {
            if (navigator.maxTouchPoints !== profile.maxTouchPoints) {
                this.wrapProperty(navProto, 'maxTouchPoints', { get: () => profile.maxTouchPoints });
            }
            if (navigator.webdriver !== profile.webdriver) {
                this.wrapProperty(navProto, 'webdriver', { get: () => profile.webdriver });
            }
            if (navigator.platform !== profile.platform) {
                this.wrapProperty(navProto, 'platform', { get: () => profile.platform });
            }
            if (navigator.vendor !== profile.vendor) {
                this.wrapProperty(navProto, 'vendor', { get: () => profile.vendor });
            }
        }

        const scrProto = globalThis.Screen?.prototype;
        if (scrProto) {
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
        this.wrapProperty(globalThis, 'devicePixelRatio', { get: () => profile.devicePixelRatio });

        if (navigator.mediaDevices && typeof navigator.mediaDevices.enumerateDevices === 'function') {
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

        const wrapWebGLContext = (contextType, isWebGL2) => {
            if (!contextType || !contextType.prototype) return;
            const versionStr = isWebGL2 ? 'WebGL 2.0' : profile.webGLVersion;
            const glslStr = isWebGL2 ? 'WebGL GLSL ES 3.00' : profile.webGLShadingLanguageVersion;
            this.wrapMethod(contextType.prototype, 'getParameter', function (original, p) {
                if (p === 37445) return profile.webGLVendor;
                if (p === 37446) return profile.webGLRenderer;
                if (p === 7936) return profile.webGLVendor;
                if (p === 7937) return profile.webGLRendererName;
                if (p === 7938) return versionStr;
                if (p === 35724) return glslStr;
                return original.apply(this, Array.prototype.slice.call(arguments, 1));
            });
        };
        wrapWebGLContext(globalThis.WebGLRenderingContext, false);
        wrapWebGLContext(globalThis.WebGL2RenderingContext, true);

        // Ensure OfflineAudioContext renders pick up audio perturbation consistently.
        if (globalThis.OfflineAudioContext?.prototype) {
            this.wrapMethod(globalThis.OfflineAudioContext.prototype, 'startRendering', function (original) {
                return Promise.resolve(original.apply(this, Array.prototype.slice.call(arguments, 1))).then((buffer) => {
                    if (buffer && typeof buffer.numberOfChannels === 'number') {
                        for (let ch = 0; ch < buffer.numberOfChannels; ch += 1) {
                            try {
                                buffer.getChannelData(ch);
                            } catch (_) {}
                        }
                    }
                    return buffer;
                });
            });
        }
    }
}

(function () {
    if (window !== window.top) {
        const proto = location.protocol;
        if (proto !== 'http:' && proto !== 'https:') return;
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
              };

    const domain = (location.hostname || 'localhost').toLowerCase();
    const sessionKey = String(profile.sessionKey || 'lino-session-v1');
    const args = {
        platform: { name: 'macos' },
        site: { domain, url: location.href, isBroken: false, allowlisted: false },
        sessionKey,
        profile,
        featureSettings: {
            fingerprintingHardware: {
                hardwareConcurrency: { type: 'number', value: profile.hardwareConcurrency },
                deviceMemory: { type: 'number', value: profile.deviceMemory },
            },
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
