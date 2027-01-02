import {
    defineProperty as ddgDefineProperty,
} from '__DDG_CSS_SRC__/injected/src/wrapper-utils.js';
import { getOwnPropertyDescriptor } from '__DDG_CSS_SRC__/injected/src/captured-globals.js';
import { processAttr } from '__DDG_CSS_SRC__/injected/src/utils.js';

const nativeSources = new WeakMap();
const rawFnToString = Function.prototype.toString;
let toStringInstalled = false;

function sourceOf(fn) {
    const known = nativeSources.get(fn);
    return known !== undefined ? known : rawFnToString.call(fn);
}

/**
 * Installs a stealth, method-shorthand `Function.prototype.toString` once per realm
 * with same-origin parent delegation so cross-realm `about:blank` / phantom-iframe
 * checks see native strings without ever exposing WebKit's `function ProxyObject()`.
 */
export function ensureToStringStealth() {
    if (toStringInstalled) return;
    toStringInstalled = true;
    const FnProto = globalThis.Function && globalThis.Function.prototype;
    if (!FnProto) return;
    const realmToString = FnProto.toString;

    let sameOriginRoot = globalThis;
    try {
        while (sameOriginRoot.parent && sameOriginRoot.parent !== sameOriginRoot) {
            if (sameOriginRoot.parent.Function) sameOriginRoot = sameOriginRoot.parent;
            else break;
        }
    } catch (_) {}
    const delegateRoot = sameOriginRoot !== globalThis ? sameOriginRoot : null;
    let inRootFallback = false;

    const patchedToString = ({
        toString() {
            const src = nativeSources.get(this);
            if (src !== undefined) return src;
            if (!inRootFallback && delegateRoot) {
                inRootFallback = true;
                try {
                    return delegateRoot.Function.prototype.toString.call(this);
                } catch (_) {
                } finally {
                    inRootFallback = false;
                }
            }
            return realmToString.call(this);
        },
    }).toString;

    nativeSources.set(patchedToString, sourceOf(realmToString));
    try {
        Object.setPrototypeOf(patchedToString, FnProto);
    } catch (_) {}
    try {
        Object.defineProperty(FnProto, 'toString', {
            value: patchedToString,
            writable: true,
            enumerable: false,
            configurable: true,
        });
    } catch (_) {}
}

export function registerNativeSource(wrapped, original) {
    ensureToStringStealth();
    if (typeof wrapped === 'function' && typeof original === 'function') {
        try {
            nativeSources.set(wrapped, sourceOf(original));
        } catch (_) {}
    }
}

/**
 * Wraps a native method or getter/setter using an ES6 method shorthand so the
 * resulting function has no `.prototype`, owns only `['length', 'name']`, throws
 * native `TypeError` on `new fn()` and cyclic `setPrototypeOf`, and never leaks
 * WebKit JavaScriptCore's `function ProxyObject() { [native code] }`.
 */
export function wrapNative(orig, impl) {
    ensureToStringStealth();
    const name = orig.name;
    const fn = ({
        [name]() {
            return impl.apply(this, arguments);
        },
    })[name];
    try {
        Object.defineProperty(fn, 'length', { value: orig.length, configurable: true });
    } catch (_) {}
    try {
        Object.setPrototypeOf(fn, Function.prototype);
    } catch (_) {}
    try {
        nativeSources.set(fn, sourceOf(orig));
    } catch (_) {}
    return fn;
}

/**
 * Minimal ContentFeature base class for standalone Lino WebKit bundling of
 * official duckduckgo/content-scope-scripts fingerprinting modules without
 * pulling in DDG's remote-config JSON-patch / URLPattern / messaging runtime.
 */
export default class ContentFeature {
    constructor(featureName, _importConfig, _features, args) {
        this.name = featureName;
        this.args = args || {};
        this.platform = this.args.platform || { name: 'macos' };
    }

    addDebugFlag() {}

    getFeatureSetting(key, featureName) {
        const name = featureName || this.name;
        return this.args?.featureSettings?.[name]?.[key];
    }

    getFeatureSettingEnabled(key, defaultState, featureName) {
        const val = this.getFeatureSetting(key, featureName) || defaultState;
        const state = typeof val === 'object' && val !== null ? val.state : val;
        return state === 'enabled';
    }

    getFeatureAttr(key, defaultValue) {
        return processAttr(this.getFeatureSetting(key), defaultValue);
    }

    defineProperty(object, propertyName, descriptor) {
        return ddgDefineProperty(object, propertyName, descriptor);
    }

    wrapProperty(object, propertyName, descriptor) {
        if (!object) return;
        const origDescriptor = getOwnPropertyDescriptor(object, propertyName);
        if (!origDescriptor) return;
        const nextDesc = {
            enumerable: origDescriptor.enumerable,
            configurable: true,
            get: origDescriptor.get,
            set: origDescriptor.set,
        };
        if (typeof descriptor.get === 'function' && typeof origDescriptor.get === 'function') {
            const getter = descriptor.get;
            const origGet = origDescriptor.get;
            nextDesc.get = wrapNative(origGet, function () {
                origGet.call(this);
                return getter.apply(this, arguments);
            });
        }
        if (typeof descriptor.set === 'function' && typeof origDescriptor.set === 'function') {
            const setter = descriptor.set;
            const origSet = origDescriptor.set;
            nextDesc.set = wrapNative(origSet, function () {
                return setter.apply(this, arguments);
            });
        }
        ddgDefineProperty(object, propertyName, nextDesc);
        return origDescriptor;
    }

    wrapMethod(object, propertyName, wrapperFn) {
        if (!object) return;
        const origDescriptor = getOwnPropertyDescriptor(object, propertyName);
        if (!origDescriptor || typeof origDescriptor.value !== 'function') return;
        const origFn = origDescriptor.value;
        const wrapped = wrapNative(origFn, function () {
            const args = new Array(arguments.length + 1);
            args[0] = origFn;
            for (let i = 0; i < arguments.length; i++) args[i + 1] = arguments[i];
            return wrapperFn.apply(this, args);
        });
        ddgDefineProperty(object, propertyName, {
            value: wrapped,
            writable: origDescriptor.writable,
            enumerable: origDescriptor.enumerable,
            configurable: true,
        });
        return origDescriptor;
    }
}
