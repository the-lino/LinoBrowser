import {
    defineProperty as ddgDefineProperty,
    wrapMethod as ddgWrapMethod,
    wrapProperty as ddgWrapProperty,
    wrapToString,
} from '__DDG_CSS_SRC__/injected/src/wrapper-utils.js';
import { getOwnPropertyDescriptor } from '__DDG_CSS_SRC__/injected/src/captured-globals.js';
import { processAttr } from '__DDG_CSS_SRC__/injected/src/utils.js';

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
        const wrapped = { ...descriptor };
        if (typeof wrapped.get === 'function' && typeof origDescriptor.get === 'function') {
            const getter = wrapped.get;
            const origGet = origDescriptor.get;
            wrapped.get = wrapToString(function () {
                origGet.call(this);
                return getter.apply(this, arguments);
            }, origGet);
        }
        if (typeof wrapped.set === 'function' && typeof origDescriptor.set === 'function') {
            wrapped.set = wrapToString(wrapped.set, origDescriptor.set);
        }
        return ddgWrapProperty(object, propertyName, wrapped, ddgDefineProperty);
    }

    wrapMethod(object, propertyName, wrapperFn) {
        return ddgWrapMethod(object, propertyName, wrapperFn, ddgDefineProperty);
    }
}
