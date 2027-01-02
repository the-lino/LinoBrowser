import Foundation
import ObjectiveC
@preconcurrency import WebKit

/// Native macOS WebKit performance, privacy, storage, GPC, and zero-IPC content-rule-list
/// policy helpers extracted from `BrowserPage` for modularity.
extension BrowserPage {
    private static let globalPrivacyControlSelector = NSSelectorFromString("setGlobalPrivacyControlEnabled:")

    private static let webKitFeaturesByKey: [String: AnyObject] = {
        let featuresSelector = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: featuresSelector),
              let raw = WKPreferences.perform(featuresSelector)?.takeUnretainedValue() as? [AnyObject]
        else {
            return [:]
        }
        var map: [String: AnyObject] = [:]
        let keySelector = NSSelectorFromString("key")
        for feature in raw {
            guard feature.responds(to: keySelector),
                  let key = feature.perform(keySelector)?.takeUnretainedValue() as? String
            else { continue }
            map[key] = feature
        }
        return map
    }()

    static func invokeBoolSetter(_ selectorName: String, value: Bool, on target: AnyObject) {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(type(of: target), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(target, selector, value)
    }

    static func invokeDoubleSetter(_ selectorName: String, value: Double, on target: AnyObject) {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(type(of: target), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Double) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(target, selector, value)
    }

    static func setWebKitFeature(_ key: String, enabled: Bool, on preferences: WKPreferences) {
        guard let feature = webKitFeaturesByKey[key] else { return }
        let selector = NSSelectorFromString("_setEnabled:forFeature:")
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(preferences, selector, enabled, feature)
    }

    /// Applies Safari-parity timer throttling, off-main-thread AX isolation, idle scheduling, and
    /// WebKit rendering optimizations that avoid root-layer fixed-position repaints and main-thread
    /// CSS animation stalls while keeping AppKit gestures, 60fps pacing, and Safari's default
    /// (non-experimental) SVG engine intact.
    static func applyPerformancePreferences(to preferences: WKPreferences) {
        invokeBoolSetter("_setHiddenPageDOMTimerThrottlingAutoIncreases:", value: true, on: preferences)
        invokeBoolSetter("_setPageVisibilityBasedProcessSuppressionEnabled:", value: true, on: preferences)
        invokeBoolSetter("_setInvisibleMediaAutoplayNotPermitted:", value: true, on: preferences)
        invokeBoolSetter("_setAccessibilityIsolatedTreeEnabled:", value: true, on: preferences)
        setWebKitFeature("AcceleratedCompositingForFixedPositionEnabled", enabled: true, on: preferences)
        setWebKitFeature("ThreadedTimeBasedAnimationsEnabled", enabled: true, on: preferences)
        setWebKitFeature("RequestIdleCallbackEnabled", enabled: true, on: preferences)
        setWebKitFeature("EventHandlerDrivenSmoothKeyboardScrollingEnabled", enabled: true, on: preferences)
        setWebKitFeature("AsynchronousSpellCheckingEnabled", enabled: true, on: preferences)
        setWebKitFeature("MultiProcessBackForwardCacheEnabled", enabled: true, on: preferences)
    }

    static func applyStorageBlockingPolicy(for policy: CookiesPolicy, to preferences: WKPreferences) {
        let rawPolicy: Int
        switch policy {
        case .allowAll:
            rawPolicy = 0 // WKStorageBlockingPolicyAllowAll
        case .blockThirdParty:
            rawPolicy = 1 // WKStorageBlockingPolicyBlockThirdParty
        case .blockAll:
            rawPolicy = 2 // WKStorageBlockingPolicyBlockAll
        }
        let selector = NSSelectorFromString("_setStorageBlockingPolicy:")
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Int) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(preferences, selector, rawPolicy)
    }

    static func shouldEnableGlobalPrivacyControl(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings
    ) -> Bool {
        privacySettings.blockThirdPartyTrackers || environmentSettings.isIsolationEnabled
    }

    static let supportsPerNavigationContentRuleListExceptions: Bool =
        WKWebpagePreferences.instancesRespond(to: NSSelectorFromString("_setContentRuleListsEnabled:exceptions:"))

    /// Applies per-site AdBlock/TrackerRadar allowlisting natively on `WKWebpagePreferences`
    /// without calling `WKUserContentController.removeAllContentRuleLists()` over XPC.
    static func applyContentRuleListAllowlistPolicy(
        for url: URL?,
        privacySettings: SpacePrivacySettings,
        liteMode: Bool,
        to webpagePreferences: WKWebpagePreferences
    ) {
        guard supportsPerNavigationContentRuleListExceptions else { return }
        let selector = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
        guard let method = class_getInstanceMethod(type(of: webpagePreferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool, NSSet?) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)

        let isAllowlisted = privacySettings.adBlock.isDomainAllowed(for: url)
        if isAllowlisted {
            let preserveIDs = BrowserPrivacyService.shared.auxiliaryRuleListIdentifiersToPreserveOnAllowlist(
                for: privacySettings,
                liteMode: liteMode
            )
            fn(webpagePreferences, selector, false, preserveIDs.isEmpty ? nil : NSSet(set: preserveIDs))
        } else {
            fn(webpagePreferences, selector, true, nil)
        }
    }

    static func applyGlobalPrivacyControlPolicy(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings,
        to webpagePreferences: WKWebpagePreferences
    ) {
        let selector = globalPrivacyControlSelector
        guard let method = class_getInstanceMethod(type(of: webpagePreferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(
            webpagePreferences,
            selector,
            shouldEnableGlobalPrivacyControl(
                environmentSettings: environmentSettings,
                privacySettings: privacySettings
            )
        )
    }

    /// Native WebKit font visibility: hides user-installed fonts but keeps macOS-bundled ones, like stock Safari.
    static func applyUserInstalledFontsPolicy(for settings: SpaceEnvironmentSettings, to preferences: WKPreferences) {
        let allow = !(settings.isIsolationEnabled && settings.fontIsolationEnabled)
        invokeBoolSetter("_setShouldAllowUserInstalledFonts:", value: allow, on: preferences)
    }

    /// Applies zero-JS native WebKit privacy hardening (fonts, ICE/interface filtering, speculative DNS prefetch,
    /// Safari Link Tracking Protection, and Global Privacy Control) with runtime selector guards.
    static func applyNativePrivacyPolicies(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings,
        to preferences: WKPreferences,
        webpagePreferences: WKWebpagePreferences? = nil
    ) {
        applyUserInstalledFontsPolicy(for: environmentSettings, to: preferences)

        let filterICECandidates = !environmentSettings.isIsolationEnabled || environmentSettings.preventWebRTCLeak
        invokeBoolSetter("_setICECandidateFilteringEnabled:", value: filterICECandidates, on: preferences)
        invokeBoolSetter("_setEnumeratingAllNetworkInterfacesEnabled:", value: !filterICECandidates, on: preferences)
        setWebKitFeature("WebRTCSocketsProxyingEnabled", enabled: true, on: preferences)
        setWebKitFeature("WebRTCRelayBypassDisabled", enabled: filterICECandidates, on: preferences)

        let allowDNSPrefetch = !environmentSettings.isIsolationEnabled && environmentSettings.proxyBinding == .system
        invokeBoolSetter("_setDNSPrefetchingEnabled:", value: allowDNSPrefetch, on: preferences)
        setWebKitFeature("LinkPrefetchEnabled", enabled: allowDNSPrefetch, on: preferences)
        setWebKitFeature("SpeculationRulesPrefetchEnabled", enabled: allowDNSPrefetch, on: preferences)

        let stripLinkTrackers = privacySettings.blockThirdPartyTrackers
        setWebKitFeature("FilterLinkDecorationByDefaultEnabled", enabled: stripLinkTrackers, on: preferences)
        setWebKitFeature("LinkSanitizerEnabled", enabled: stripLinkTrackers, on: preferences)

        if let webpagePreferences {
            applyGlobalPrivacyControlPolicy(
                environmentSettings: environmentSettings,
                privacySettings: privacySettings,
                to: webpagePreferences
            )
        }
    }
}
