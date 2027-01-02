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

    private static let bundleResourceName = "ddg-content-scope-fingerprint"
    private static let profilePlaceholder = "\"$LINO_PRIVACY_PROFILE_JSON$\""
    private static let cachedBundleTemplate: String? = {
        let url = Bundle.main.url(forResource: bundleResourceName, withExtension: "js")
            ?? Bundle(for: BrowserPrivacyService.self).url(forResource: bundleResourceName, withExtension: "js")
        guard let url else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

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
            "normalizeSurface": true,
            "pixelDepth": pixelDepth,
            "platform": platform,
            "preventWebRTCLeak": false,
            "screenHeight": screenHeight,
            "screenWidth": screenWidth,
            "vendor": vendor,
            "webGLRenderer": webGLRenderer,
            "webGLRendererName": webGLRendererName,
            "webGLShadingLanguageVersion": webGLShadingLanguageVersion,
            "webGLVendor": webGLVendor,
            "webGLVersion": webGLVersion,
            "webdriver": webdriver,
            "wrapWebGL": true
        ]

        return Self.renderBundledScript(profileObject: profileObject)
    }

    static func renderBundledScript(profileObject: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(profileObject),
              let data = try? JSONSerialization.data(
                  withJSONObject: profileObject,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let profileJSON = String(data: data, encoding: .utf8),
              let template = Self.cachedBundleTemplate,
              template.contains(Self.profilePlaceholder)
        else {
            return ""
        }

        return template.replacingOccurrences(of: Self.profilePlaceholder, with: profileJSON)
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
        privacySettings.blockThirdPartyTrackers
            || !AdBlockBucket.activeBuckets(for: privacySettings).isEmpty
            || !auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode).isEmpty
    }

    /// Identifiers of non-AdBlock rule lists (e.g. `blockAll` cookies or agent lite mode)
    /// that must remain active even when a domain is allowlisted for AdBlock/TrackerRadar.
    func auxiliaryRuleListIdentifiersToPreserveOnAllowlist(
        for privacySettings: SpacePrivacySettings,
        liteMode: Bool
    ) -> Set<String> {
        Set(auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode))
    }

    /// Synchronous 0ms rule-list swap when all required rule lists are already cached in memory.
    /// Returns `true` if applied synchronously, `false` if async compilation/loading is needed.
    @MainActor
    @discardableResult
    func applyCachedContentRuleListsIfReady(
        to contentController: WKUserContentController,
        privacySettings: SpacePrivacySettings,
        url: URL?,
        liteMode: Bool,
        usePerNavigationAllowlist: Bool = BrowserPage.supportsPerNavigationContentRuleListExceptions
    ) -> Bool {
        let domainAllowed = !usePerNavigationAllowlist && privacySettings.adBlock.isDomainAllowed(for: url)
        var combinedLists: [WKContentRuleList] = []

        if privacySettings.blockThirdPartyTrackers && !domainAllowed {
            guard let trackerList = TrackerRadarEngine.shared.cachedRuleListIfReady() else {
                return false
            }
            combinedLists.append(trackerList)
        }

        guard let adBlockLists = AdBlockEngine.shared.cachedRuleListsIfReady(
            for: privacySettings,
            url: url,
            ignoreDomainAllowlist: usePerNavigationAllowlist
        ) else {
            return false
        }
        combinedLists.append(contentsOf: adBlockLists)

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
        for ruleList in combinedLists + auxLists {
            contentController.add(ruleList)
        }
        return true
    }

    func applyContentRuleLists(
        to contentController: WKUserContentController,
        privacySettings: SpacePrivacySettings,
        url: URL? = nil,
        liteMode: Bool,
        usePerNavigationAllowlist: Bool = BrowserPage.supportsPerNavigationContentRuleListExceptions,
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
                   liteMode: liteMode,
                   usePerNavigationAllowlist: usePerNavigationAllowlist
               )
           })
        {
            completion()
            return
        }

        let domainAllowed = !usePerNavigationAllowlist && privacySettings.adBlock.isDomainAllowed(for: url)
        let auxIDs = auxiliaryRuleListIdentifiers(for: privacySettings, liteMode: liteMode)
        let group = DispatchGroup()
        let listsLock = NSLock()
        var trackerList: WKContentRuleList?
        var adBlockLists: [WKContentRuleList] = []
        var auxLists = [WKContentRuleList?](repeating: nil, count: auxIDs.count)

        if privacySettings.blockThirdPartyTrackers && !domainAllowed {
            group.enter()
            TrackerRadarEngine.shared.ruleList { list in
                listsLock.lock()
                trackerList = list
                listsLock.unlock()
                group.leave()
            }
        }

        group.enter()
        AdBlockEngine.shared.ruleLists(
            for: privacySettings,
            url: url,
            ignoreDomainAllowlist: usePerNavigationAllowlist
        ) { lists in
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
            var finalLists: [WKContentRuleList] = []
            if let trackerList {
                finalLists.append(trackerList)
            }
            finalLists.append(contentsOf: adBlockLists)
            finalLists.append(contentsOf: auxLists.compactMap({ $0 }))
            for ruleList in finalLists {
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
