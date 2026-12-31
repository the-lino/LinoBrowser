import Foundation
import Network
import ObjectiveC
@preconcurrency import WebKit

final class BrowserEngineProfile {
    private enum AppliedProxyState: Equatable {
        case unset
        case system
        case direct
        case localProxy(port: Int, excludedDomains: [String])
        case failClosed
    }

    let identifier: UUID
    let isPrivate: Bool
    let dataStore: WKWebsiteDataStore
    let fingerprintSeed: UInt32
    private var lastAppliedCookiePolicy: CookiesPolicy?
    private let cookiePolicyLock = NSLock()
    private var lastAppliedProxyState: AppliedProxyState = .unset
    private(set) var proxyConfigurationApplyCount: Int = 0
    private let proxyLock = NSLock()
    private var lastAppliedAcceptLanguages: String?
    private let acceptLangLock = NSLock()
    private var singBoxRestartObserver: NSObjectProtocol?

    init(identifier: UUID, isPrivate: Bool) {
        self.identifier = identifier
        self.isPrivate = isPrivate
        if isPrivate {
            self.dataStore = WKWebsiteDataStore.nonPersistent()
            self.fingerprintSeed = UInt32.random(in: 1...UInt32.max)
        } else {
            self.dataStore = WKWebsiteDataStore(forIdentifier: identifier)
            self.fingerprintSeed = Self.deterministicFingerprintSeed(for: identifier)
        }

        self.singBoxRestartObserver = NotificationCenter.default.addObserver(
            forName: .singBoxDidRestart,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let spaceId = note.userInfo?["spaceId"] as? UUID,
                  spaceId == self.identifier
            else { return }
            if let port = note.userInfo?["port"] as? Int {
                let excluded = Self.currentExcludedDomains()
                self.applyResolvedProxyState(.localProxy(port: port, excludedDomains: excluded), forceApply: true)
            } else {
                self.applyResolvedProxyState(.failClosed, forceApply: true)
            }
        }
    }

    deinit {
        if let observer = singBoxRestartObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    static func deterministicFingerprintSeed(for identifier: UUID) -> UInt32 {
        let hash = withUnsafeBytes(of: identifier.uuid) { bytes -> UInt32 in
            var h: UInt32 = 0x811c_9dc5
            for b in bytes {
                h ^= UInt32(b)
                h = h &* 0x0100_0193
            }
            return h
        }
        return hash == 0 ? 1 : hash
    }

    static func applyTrackingPreventionPolicy(for policy: CookiesPolicy, to dataStore: WKWebsiteDataStore) {
        let shouldEnableITP = (policy != .allowAll)
        let selector = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
        guard let method = class_getInstanceMethod(type(of: dataStore), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(dataStore, selector, shouldEnableITP)
    }

    func applyCookiePolicyIfNeeded(
        _ policy: CookiesPolicy,
        completion: @escaping () -> Void
    ) {
        cookiePolicyLock.lock()
        if lastAppliedCookiePolicy == policy {
            cookiePolicyLock.unlock()
            completion()
            return
        }
        lastAppliedCookiePolicy = policy
        cookiePolicyLock.unlock()

        let wkPolicy: WKHTTPCookieStore.CookiePolicy = (policy == .blockAll) ? .disallow : .allow
        let apply = { [dataStore] in
            Self.applyTrackingPreventionPolicy(for: policy, to: dataStore)
            dataStore.httpCookieStore.setCookiePolicy(wkPolicy, completionHandler: completion)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func applyAcceptLanguages(_ acceptLanguages: String?) {
        acceptLangLock.lock()
        lastAppliedAcceptLanguages = acceptLanguages
        acceptLangLock.unlock()
    }

    func canNavigateImmediately(
        for environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings
    ) -> Bool {
        if environmentSettings.proxyBinding.requiresSingBox {
            guard SingBoxManager.shared.runningPortIfMatching(
                for: identifier,
                binding: environmentSettings.proxyBinding,
                customNodes: SettingsStore.shared.customProxyNodes,
                savedProxies: SettingsStore.shared.savedProxies,
                bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
                bypassRules: SettingsStore.shared.proxyBypassRules
            ) != nil else {
                return false
            }
        }
        let usesDefaultSystemProxy = environmentSettings.proxyBinding == .system
        proxyLock.lock()
        let proxyApplied = lastAppliedProxyState != .unset || usesDefaultSystemProxy
        proxyLock.unlock()
        cookiePolicyLock.lock()
        let cookieApplied = lastAppliedCookiePolicy == privacySettings.cookiesPolicy
        cookiePolicyLock.unlock()
        return proxyApplied && cookieApplied
    }

    private static func currentExcludedDomains() -> [String] {
        SingBoxConfigBuilder.webKitExcludedDomains(
            bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
            bypassRules: SettingsStore.shared.proxyBypassRules
        )
    }

    private func updateProxyStateIfNeeded(_ newState: AppliedProxyState) -> Bool {
        proxyLock.lock()
        defer { proxyLock.unlock() }
        if lastAppliedProxyState == newState {
            return false
        }
        lastAppliedProxyState = newState
        return true
    }

    private func applyResolvedProxyState(
        _ state: AppliedProxyState,
        forceApply: Bool = false,
        completion: (() -> Void)? = nil
    ) {
        let changed = updateProxyStateIfNeeded(state)
        guard changed || forceApply else {
            completion?()
            return
        }

        let configurations: [ProxyConfiguration]
        switch state {
        case .unset, .system, .direct:
            configurations = []
        case .localProxy(let port, let excludedDomains):
            if let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
                var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
                proxy.excludedDomains = excludedDomains
                configurations = [proxy]
            } else {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 1)!)
                configurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
            }
        case .failClosed:
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 1)!)
            configurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
        }

        let apply = { [weak self, dataStore] in
            self?.proxyLock.lock()
            self?.proxyConfigurationApplyCount += 1
            self?.proxyLock.unlock()
            dataStore.proxyConfigurations = configurations
            completion?()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func applyEnvironmentProxy(
        _ settings: SpaceEnvironmentSettings,
        savedProxies: [SavedProxyProfile]
    ) {
        let binding = settings.proxyBinding
        if !binding.requiresSingBox {
            SingBoxManager.shared.stopInstance(for: identifier)
            applyResolvedProxyState(.system)
            return
        }

        let customNodes = SettingsStore.shared.customProxyNodes
        let bypassLocal = SettingsStore.shared.proxyBypassLocalNetworks
        let bypassRules = SettingsStore.shared.proxyBypassRules

        if let port = SingBoxManager.shared.ensureProxyPort(
            for: identifier,
            binding: binding,
            customNodes: customNodes,
            savedProxies: savedProxies,
            bypassLocalNetworks: bypassLocal,
            bypassRules: bypassRules
        ) {
            let excluded = SingBoxConfigBuilder.webKitExcludedDomains(
                bypassLocalNetworks: bypassLocal,
                bypassRules: bypassRules
            )
            applyResolvedProxyState(.localProxy(port: port, excludedDomains: excluded))
        } else {
            applyResolvedProxyState(.failClosed)
        }
    }

    /// Non-blocking proxy application: returns synchronously on fast paths (system or already-running sing-box),
    /// and starts sing-box on a background queue without blocking the main thread.
    func applyEnvironmentProxyAsync(
        _ settings: SpaceEnvironmentSettings,
        savedProxies: [SavedProxyProfile],
        completion: @escaping () -> Void
    ) {
        let finishWithTimezoneCheck: () -> Void = { [identifier] in
            if settings.needsGeoIPResolution {
                Task { @MainActor in
                    SettingsStore.shared.resolveProxyTimezoneIfNeeded(for: identifier)
                }
            } else if SettingsStore.shouldRefreshSystemProxyGeoIP(settings) {
                Task { @MainActor in
                    SettingsStore.shared.refreshSystemProxyGeoIPOnceIfNeeded(for: identifier)
                }
            }
            completion()
        }

        let binding = settings.proxyBinding
        if !binding.requiresSingBox {
            SingBoxManager.shared.stopInstance(for: identifier)
            applyResolvedProxyState(.system, completion: finishWithTimezoneCheck)
            return
        }

        let customNodes = SettingsStore.shared.customProxyNodes
        let bypassLocal = SettingsStore.shared.proxyBypassLocalNetworks
        let bypassRules = SettingsStore.shared.proxyBypassRules

        let excludedDomains = SingBoxConfigBuilder.webKitExcludedDomains(
            bypassLocalNetworks: bypassLocal,
            bypassRules: bypassRules
        )

        if let existingPort = SingBoxManager.shared.runningPortIfMatching(
            for: identifier,
            binding: binding,
            customNodes: customNodes,
            savedProxies: savedProxies,
            bypassLocalNetworks: bypassLocal,
            bypassRules: bypassRules
        ) {
            applyResolvedProxyState(
                .localProxy(port: existingPort, excludedDomains: excludedDomains),
                completion: finishWithTimezoneCheck
            )
            return
        }

        SingBoxManager.shared.ensureProxyPortAsync(
            for: identifier,
            binding: binding,
            customNodes: customNodes,
            savedProxies: savedProxies,
            bypassLocalNetworks: bypassLocal,
            bypassRules: bypassRules
        ) { [weak self] port in
            DispatchQueue.main.async {
                guard let self else {
                    completion()
                    return
                }
                if let port {
                    self.applyResolvedProxyState(
                        .localProxy(port: port, excludedDomains: excludedDomains),
                        completion: finishWithTimezoneCheck
                    )
                } else {
                    self.applyResolvedProxyState(.failClosed, completion: finishWithTimezoneCheck)
                }
            }
        }
    }

    func clearData(
        ofTypes types: Set<BrowserWebsiteDataType>,
        forHost host: String? = nil,
        completion: (() -> Void)? = nil
    ) {
        let mappedTypes = mapWebsiteDataTypes(types)
        guard !mappedTypes.isEmpty else {
            completion?()
            return
        }

        let execute = { [dataStore] in
            guard let host, !host.isEmpty else {
                dataStore.removeData(ofTypes: mappedTypes, modifiedSince: .distantPast) {
                    completion?()
                }
                return
            }

            dataStore.fetchDataRecords(ofTypes: mappedTypes) { records in
                let targetRecords = records.filter { $0.displayName.localizedCaseInsensitiveContains(host) }
                guard !targetRecords.isEmpty else {
                    completion?()
                    return
                }

                dataStore.removeData(ofTypes: mappedTypes, for: targetRecords) {
                    completion?()
                }
            }
        }

        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }

    private func mapWebsiteDataTypes(_ types: Set<BrowserWebsiteDataType>) -> Set<String> {
        if types.contains(.all) {
            return WKWebsiteDataStore.allWebsiteDataTypes()
        }

        var mapped: Set<String> = []
        if types.contains(.cookies) {
            mapped.insert(WKWebsiteDataTypeCookies)
        }
        if types.contains(.cache) {
            mapped.formUnion([
                WKWebsiteDataTypeDiskCache,
                WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeFetchCache
            ])
        }
        return mapped
    }
}
