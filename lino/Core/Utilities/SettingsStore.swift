import AppKit
import Foundation
import SwiftUI

extension Notification.Name {
    static let webInspectorSettingChanged = Notification.Name("WebInspectorSettingChanged")
    static let privateSpaceVisibilityDidChange = Notification.Name("SettingsStore.privateSpaceVisibilityDidChange")
}

struct SitePermissionSettings: Codable, Hashable, Identifiable {
    var id: String {
        host
    }

    let host: String
    var camera: Bool
    var microphone: Bool
    var location: Bool
    var notifications: Bool
}

enum AutoClearTabsAfter: String, CaseIterable, Identifiable, Codable {
    case never = "Never"
    case oneHour = "1 Hour"
    case oneDay = "1 Day"
    case oneWeek = "1 Week"
    var id: String {
        rawValue
    }

    var displayName: String {
        L10n.string(rawValue)
    }

    var seconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .oneHour: return 3600
        case .oneDay: return 86400
        case .oneWeek: return 604_800
        }
    }
}

enum TabMemoryMode: String, CaseIterable, Identifiable, Codable {
    case balanced
    case maxTabs
    case lowMemory

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .balanced: return L10n.string("Balanced")
        case .maxTabs: return L10n.string("Keep More Tabs")
        case .lowMemory: return L10n.string("Low Memory")
        }
    }

    var summaryText: String {
        switch self {
        case .balanced:
            return L10n.string("Freezes idle tabs at 0% CPU for instant switching; unloads only under memory pressure.")
        case .maxTabs:
            return L10n.string("Keeps as many tabs ready as possible; unloads only when macOS memory is critically tight.")
        case .lowMemory:
            return L10n.string("Freezes faster and trims background tabs earlier to minimize total RAM usage.")
        }
    }
}

struct CustomSearchEngine: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let searchURL: String
    let aliases: [String]
    let faviconData: Data?
    let faviconBackgroundColorData: Data?
    let isAIChat: Bool

    init(
        id: String = UUID().uuidString,
        name: String,
        searchURL: String,
        aliases: [String] = [],
        faviconData: Data? = nil,
        faviconBackgroundColorData: Data? = nil,
        isAIChat: Bool = false
    ) {
        self.id = id
        self.name = name
        self.searchURL = searchURL
        self.aliases = aliases
        self.faviconData = faviconData
        self.faviconBackgroundColorData = faviconBackgroundColorData
        self.isAIChat = isAIChat
    }

    var favicon: NSImage? {
        guard let data = faviconData else { return nil }
        return NSImage(data: data)
    }

    var faviconBackgroundColor: Color? {
        guard let data = faviconBackgroundColorData else { return nil }
        do {
            let nsColor = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
            return nsColor.map(Color.init)
        } catch {
            return nil
        }
    }

    static func createWithFavicon(
        id: String = UUID().uuidString,
        name: String,
        searchURL: String,
        aliases: [String] = [],
        isAIChat: Bool = false,
        completion: @escaping (CustomSearchEngine) -> Void
    ) {
        let faviconService = FaviconService.shared

        // Try to fetch favicon synchronously first (from cache)
        if let favicon = faviconService.getFavicon(for: searchURL) {
            let faviconData = favicon.tiffRepresentation
            let backgroundColor = Color(favicon.averageColor())
            let colorData = try? NSKeyedArchiver.archivedData(
                withRootObject: NSColor(backgroundColor),
                requiringSecureCoding: false
            )

            let engine = CustomSearchEngine(
                id: id,
                name: name,
                searchURL: searchURL,
                aliases: aliases,
                faviconData: faviconData,
                faviconBackgroundColorData: colorData,
                isAIChat: isAIChat
            )
            completion(engine)
        } else {
            // Fetch async and update
            faviconService.fetchFaviconSync(for: searchURL) { favicon in
                DispatchQueue.main.async {
                    var faviconData: Data?
                    var colorData: Data?

                    if let favicon {
                        faviconData = favicon.tiffRepresentation
                        let backgroundColor = Color(favicon.averageColor())
                        colorData = try? NSKeyedArchiver.archivedData(
                            withRootObject: NSColor(backgroundColor),
                            requiringSecureCoding: false
                        )
                    }

                    let engine = CustomSearchEngine(
                        id: id,
                        name: name,
                        searchURL: searchURL,
                        aliases: aliases,
                        faviconData: faviconData,
                        faviconBackgroundColorData: colorData,
                        isAIChat: isAIChat
                    )
                    completion(engine)
                }
            }
        }
    }
}

enum AgentDefaultSpaceMode: Equatable, Hashable, Sendable {
    case ask
    case active
    case specific(UUID)

    init(rawStorageValue: String?) {
        guard let raw = rawStorageValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            self = .ask
            return
        }
        if raw == "ask" {
            self = .ask
        } else if raw == "active" {
            self = .active
        } else if raw.hasPrefix("space:"),
                  let uuid = UUID(uuidString: String(raw.dropFirst("space:".count)))
        {
            self = .specific(uuid)
        } else if let uuid = UUID(uuidString: raw) {
            self = .specific(uuid)
        } else {
            self = .ask
        }
    }

    var rawStorageValue: String {
        switch self {
        case .ask: return "ask"
        case .active: return "active"
        case .specific(let id): return "space:\(id.uuidString)"
        }
    }
}

class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    // MARK: - Global keys

    private let autoUpdateKey = "settings.autoUpdateEnabled"
    private let trackingThirdPartyKey = "settings.tracking.blockThirdParty"
    private let fingerprintingKey = "settings.tracking.blockFingerprinting"
    private let adBlockingKey = "settings.tracking.adBlocking"
    private let cookiesPolicyKey = "settings.cookies.policy"
    private let sitePermissionsKey = "settings.permissions.sitePermissions"
    private let customSearchEnginesKey = "settings.customSearchEngines"
    private let globalDefaultSearchEngineKey = "settings.globalDefaultSearchEngine"
    private let customKeyboardShortcutsKey = "settings.customKeyboardShortcuts"
    private let tabAliveTimeoutKey = "settings.tabAliveTimeout"
    private let tabRemovalTimeoutKey = "settings.tabRemovalTimeout"
    private let maxRecentTabsKey = "settings.maxRecentTabs"
    private let tabMemoryModeKey = "settings.tabMemoryMode"
    private let alwaysActiveDomainsKey = "settings.alwaysActiveDomains"
    private let autoPiPEnabledKey = "settings.autoPiPEnabled"
    private let passwordsEnabledKey = "settings.passwords.enabled"
    private let passwordManagerProviderKey = "settings.passwords.provider"
    private let passwordAutofillEnabledKey = "settings.passwords.autofillEnabled"
    private let passwordAutofillSubmitEnabledKey = "settings.passwords.autofillSubmitEnabled"
    private let passwordSavePromptsEnabledKey = "settings.passwords.savePromptsEnabled"
    private let passkeyInterceptionEnabledKey = "settings.passwords.passkeyInterceptionEnabled"
    private let allowBuiltInPasskeysWithExternalPasswordManagerKey = "settings.passwords.allowBuiltInPasskeysWithExternal"
    private let suppressedPasswordSavePromptHostsKey = "settings.passwords.suppressedSavePromptHosts"
    private let trustedNativeMessagingHostsKey = "settings.webExtensions.trustedNativeMessagingHosts"
    private let pinchToZoomPageEnabledKey = "settings.zoom.pinchToZoomPageEnabled"
    private let siteZoomLevelsKey = "settings.zoom.siteZoomLevels"
    private let proxySubscriptionsKey = "settings.proxy.subscriptions"
    private let customProxyNodesKey = "settings.proxy.customNodes"
    private let savedProxiesKey = "settings.proxy.savedProxies"
    private let proxyBypassLocalNetworksKey = "settings.proxy.bypassLocalNetworks"
    private let proxyBypassRulesKey = "settings.proxy.bypassRules"
    private let proxyDecoupledMigrationKey = "settings.proxy.decoupledMigrationV1"
    private let proxyDedupMigrationKey = "settings.proxy.dedupMigrationV2"
    private let agentInterfaceEnabledKey = "settings.agent.enabled"
    private let agentEdgeGlowEnabledKey = "settings.agent.edgeGlowEnabled"
    private let agentDefaultSpaceModeKey = "settings.agent.defaultSpaceMode"
    private let legacyDefaultAgentSpaceIDKey = "settings.agent.defaultSpaceID"
    private let webInspectorEnabledKey = "settings.developer.webInspectorEnabled"
    private let hasCompletedOnboardingKey = "settings.onboarding.completed"
    private let showSpaceTabCountKey = "settings.sidebar.showSpaceTabCount"
    private let spaceOrderKey = "settings.sidebar.spaceOrder"
    private let hapticFeedbackEnabledKey = "settings.general.hapticFeedbackEnabled"

    // MARK: - Per-Container

    private func keyForDefaultSearch(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).defaultSearch"
    }

    private func keyForDefaultAI(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).defaultAI"
    }

    private func keyForAutoClear(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).autoClearTabsAfter"
    }

    private func keyForPrivacySettings(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).privacy"
    }

    private func keyForEnvironmentSettings(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).environment"
    }

    private func keyForShowInPrivateMode(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).showInPrivateMode"
    }

    private let cacheLock = NSLock()
    private var privacySettingsCache: [UUID: SpacePrivacySettings] = [:]
    private var environmentSettingsCache: [UUID: SpaceEnvironmentSettings] = [:]
    private(set) var customSearchEnginesRevision: Int = 0

    @Published var autoUpdateEnabled: Bool {
        didSet { defaults.set(autoUpdateEnabled, forKey: autoUpdateKey) }
    }

    @Published var blockThirdPartyTrackers: Bool {
        didSet {
            defaults.set(blockThirdPartyTrackers, forKey: trackingThirdPartyKey)
            invalidatePrivacyCache()
        }
    }

    @Published var blockFingerprinting: Bool {
        didSet {
            defaults.set(blockFingerprinting, forKey: fingerprintingKey)
            invalidatePrivacyCache()
        }
    }

    @Published var adBlocking: Bool {
        didSet {
            defaults.set(adBlocking, forKey: adBlockingKey)
            invalidatePrivacyCache()
        }
    }

    @Published var cookiesPolicy: CookiesPolicy {
        didSet {
            defaults.set(cookiesPolicy.rawValue, forKey: cookiesPolicyKey)
            invalidatePrivacyCache()
        }
    }

    @Published var sitePermissions: [String: SitePermissionSettings] {
        didSet { saveCodable(sitePermissions, forKey: sitePermissionsKey) }
    }

    @Published var customSearchEngines: [CustomSearchEngine] {
        didSet {
            customSearchEnginesRevision &+= 1
            saveCodable(customSearchEngines, forKey: customSearchEnginesKey)
        }
    }

    @Published var globalDefaultSearchEngine: String? {
        didSet { defaults.set(globalDefaultSearchEngine, forKey: globalDefaultSearchEngineKey) }
    }

    @Published var customKeyboardShortcuts: [String: KeyChord] {
        didSet { saveCodable(customKeyboardShortcuts, forKey: customKeyboardShortcutsKey) }
    }

    @Published var tabAliveTimeout: TimeInterval {
        didSet { defaults.set(tabAliveTimeout, forKey: tabAliveTimeoutKey) }
    }

    @Published var tabRemovalTimeout: TimeInterval {
        didSet { defaults.set(tabRemovalTimeout, forKey: tabRemovalTimeoutKey) }
    }

    @Published var maxRecentTabs: Int {
        didSet { defaults.set(maxRecentTabs, forKey: maxRecentTabsKey) }
    }

    @Published var tabMemoryMode: TabMemoryMode {
        didSet { defaults.set(tabMemoryMode.rawValue, forKey: tabMemoryModeKey) }
    }

    @Published var alwaysActiveDomains: [String] {
        didSet { defaults.set(alwaysActiveDomains, forKey: alwaysActiveDomainsKey) }
    }

    @Published var autoPiPEnabled: Bool {
        didSet { defaults.set(autoPiPEnabled, forKey: autoPiPEnabledKey) }
    }

    @Published var passwordsEnabled: Bool {
        didSet {
            defaults.set(passwordsEnabled, forKey: passwordsEnabledKey)
            if oldValue != passwordsEnabled {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    @Published var passwordManagerProvider: PasswordManagerProviderKind {
        didSet {
            defaults.set(passwordManagerProvider.rawValue, forKey: passwordManagerProviderKey)
            if oldValue != passwordManagerProvider {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    @Published var passwordAutofillEnabled: Bool {
        didSet {
            defaults.set(passwordAutofillEnabled, forKey: passwordAutofillEnabledKey)
            if oldValue != passwordAutofillEnabled {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    @Published var passwordAutofillSubmitEnabled: Bool {
        didSet { defaults.set(passwordAutofillSubmitEnabled, forKey: passwordAutofillSubmitEnabledKey) }
    }

    @Published var passwordSavePromptsEnabled: Bool {
        didSet {
            defaults.set(passwordSavePromptsEnabled, forKey: passwordSavePromptsEnabledKey)
            if oldValue != passwordSavePromptsEnabled {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    @Published var passkeyInterceptionEnabled: Bool {
        didSet {
            defaults.set(passkeyInterceptionEnabled, forKey: passkeyInterceptionEnabledKey)
            if oldValue != passkeyInterceptionEnabled {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    /// Advanced override allowing Lino's built-in passkey interceptor to stay active even when an
    /// external password manager extension is selected (defaults to `false` to avoid conflicts).
    @Published var allowBuiltInPasskeysWithExternalPasswordManager: Bool {
        didSet {
            defaults.set(
                allowBuiltInPasskeysWithExternalPasswordManager,
                forKey: allowBuiltInPasskeysWithExternalPasswordManagerKey
            )
            if oldValue != allowBuiltInPasskeysWithExternalPasswordManager {
                NotificationCenter.default.post(name: .passwordManagerSettingsChanged, object: self)
            }
        }
    }

    @Published private(set) var trustedNativeMessagingHosts: [TrustedNativeMessagingHost] {
        didSet { saveCodable(trustedNativeMessagingHosts, forKey: trustedNativeMessagingHostsKey) }
    }

    var activePasswordProviderDescriptor: PasswordManagerProviderDescriptor {
        PasswordManagerProviderRegistry.shared.descriptor(for: passwordManagerProvider)
    }

    var effectiveBuiltInPasswordsEnabled: Bool {
        passwordsEnabled && activePasswordProviderDescriptor.usesBuiltInVault
    }

    var effectivePasskeyInterceptionEnabled: Bool {
        guard passkeyInterceptionEnabled else { return false }
        if activePasswordProviderDescriptor.yieldsPasskeyByDefault {
            return allowBuiltInPasskeysWithExternalPasswordManager
        }
        return true
    }

    @Published private(set) var suppressedPasswordSavePromptHosts: Set<String> {
        didSet { defaults.set(
            Array(suppressedPasswordSavePromptHosts).sorted(),
            forKey: suppressedPasswordSavePromptHostsKey
        ) }
    }

    @Published var pinchToZoomPageEnabled: Bool {
        didSet { defaults.set(pinchToZoomPageEnabled, forKey: pinchToZoomPageEnabledKey) }
    }

    @Published private(set) var siteZoomLevels: [String: Double] {
        didSet { saveCodable(siteZoomLevels, forKey: siteZoomLevelsKey) }
    }

    @Published var proxySubscriptions: [ProxySubscription] {
        didSet { saveCodable(proxySubscriptions, forKey: proxySubscriptionsKey) }
    }

    @Published var customProxyNodes: [ProxyNode] {
        didSet {
            saveCodable(customProxyNodes, forKey: customProxyNodesKey)
            // Latency/exit-IP test results don't affect routing; don't reconfigure every proxied tab for them.
            guard oldValue.map(\.withoutTestResults) != customProxyNodes.map(\.withoutTestResults) else { return }
            notifySpacesAffectedByProxyConfigChange()
        }
    }

    @Published var savedProxies: [SavedProxyProfile] {
        didSet {
            saveCodable(savedProxies, forKey: savedProxiesKey)
            notifySpacesAffectedByProxyConfigChange()
        }
    }

    @Published var proxyBypassLocalNetworks: Bool {
        didSet {
            defaults.set(proxyBypassLocalNetworks, forKey: proxyBypassLocalNetworksKey)
            notifySpacesAffectedByProxyConfigChange()
        }
    }

    @Published var proxyBypassRules: [String] {
        didSet {
            defaults.set(proxyBypassRules, forKey: proxyBypassRulesKey)
            notifySpacesAffectedByProxyConfigChange()
        }
    }

    private func notifySpacesAffectedByProxyConfigChange() {
        cacheLock.lock()
        let cachedSpaces = environmentSettingsCache
        cacheLock.unlock()

        for (spaceId, env) in cachedSpaces where env.proxyBinding.requiresSingBox {
            notifySpaceEnvironmentSettingsChanged(for: spaceId)
        }
    }

    @Published var agentInterfaceEnabled: Bool {
        didSet {
            defaults.set(agentInterfaceEnabled, forKey: agentInterfaceEnabledKey)
            AgentBridgeServer.shared.startIfEnabled()
        }
    }

    @Published var agentEdgeGlowEnabled: Bool {
        didSet {
            defaults.set(agentEdgeGlowEnabled, forKey: agentEdgeGlowEnabledKey)
        }
    }

    @Published var agentDefaultSpaceMode: AgentDefaultSpaceMode {
        didSet {
            defaults.set(agentDefaultSpaceMode.rawStorageValue, forKey: agentDefaultSpaceModeKey)
        }
    }

    @Published var webInspectorEnabled: Bool {
        didSet {
            defaults.set(webInspectorEnabled, forKey: webInspectorEnabledKey)
            NotificationCenter.default.post(
                name: .webInspectorSettingChanged,
                object: nil,
                userInfo: ["enabled": webInspectorEnabled]
            )
        }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet {
            defaults.set(hasCompletedOnboarding, forKey: hasCompletedOnboardingKey)
        }
    }

    @Published var showSpaceTabCount: Bool {
        didSet {
            defaults.set(showSpaceTabCount, forKey: showSpaceTabCountKey)
        }
    }

    @Published var spaceOrder: [UUID] {
        didSet {
            defaults.set(spaceOrder.map(\.uuidString), forKey: spaceOrderKey)
        }
    }

    @Published var hapticFeedbackEnabled: Bool {
        didSet {
            defaults.set(hapticFeedbackEnabled, forKey: hapticFeedbackEnabledKey)
        }
    }

    var hasStoredOnboardingFlag: Bool {
        defaults.object(forKey: hasCompletedOnboardingKey) != nil
    }

    init() {
        autoUpdateEnabled = defaults.object(forKey: autoUpdateKey) as? Bool ?? true
        hasCompletedOnboarding = defaults.bool(forKey: hasCompletedOnboardingKey)
        showSpaceTabCount = defaults.object(forKey: showSpaceTabCountKey) as? Bool ?? true
        spaceOrder = (defaults.stringArray(forKey: spaceOrderKey) ?? []).compactMap(UUID.init(uuidString:))
        hapticFeedbackEnabled = defaults.object(forKey: hapticFeedbackEnabledKey) as? Bool ?? true
        let defaultWebInspectorEnabled = false
        webInspectorEnabled = defaults.object(forKey: webInspectorEnabledKey) as? Bool ?? defaultWebInspectorEnabled
        blockThirdPartyTrackers = defaults.object(forKey: trackingThirdPartyKey) as? Bool ?? true
        blockFingerprinting = defaults.object(forKey: fingerprintingKey) as? Bool ?? false
        adBlocking = defaults.object(forKey: adBlockingKey) as? Bool ?? true
        if let raw = defaults.string(forKey: cookiesPolicyKey),
           let policy = CookiesPolicy(rawValue: raw)
        {
            cookiesPolicy = policy
        } else {
            cookiesPolicy = .allowAll
        }

        sitePermissions =
            Self.loadCodable([String: SitePermissionSettings].self, key: sitePermissionsKey) ?? [:]

        customSearchEngines =
            Self.loadCodable([CustomSearchEngine].self, key: customSearchEnginesKey) ?? []

        globalDefaultSearchEngine = defaults.string(forKey: globalDefaultSearchEngineKey)

        customKeyboardShortcuts =
            Self.loadCodable([String: KeyChord].self, key: customKeyboardShortcutsKey) ?? [:]

        let supportedTimeouts: [TimeInterval] = [
            60 * 60,           // 1 hour
            6 * 60 * 60,       // 6 hours
            12 * 60 * 60,      // 12 hours
            24 * 60 * 60,      // 1 day
            2 * 24 * 60 * 60,  // 2 days
            365 * 24 * 60 * 60 // "Never" sentinel
        ]

        let hasStoredAlive = defaults.object(forKey: tabAliveTimeoutKey) != nil
        let aliveTimeoutValue = defaults.double(forKey: tabAliveTimeoutKey)
        let normalizedAlive = Self.normalizeTimeout(
            aliveTimeoutValue,
            defaultSeconds: 60 * 60,
            supported: supportedTimeouts
        )
        if !hasStoredAlive || aliveTimeoutValue != normalizedAlive {
            defaults.set(normalizedAlive, forKey: tabAliveTimeoutKey)
        }
        tabAliveTimeout = normalizedAlive

        let hasStoredRemoval = defaults.object(forKey: tabRemovalTimeoutKey) != nil
        let removalTimeoutValue = defaults.double(forKey: tabRemovalTimeoutKey)
        let normalizedRemoval = Self.normalizeTimeout(
            removalTimeoutValue,
            defaultSeconds: 24 * 60 * 60,
            supported: supportedTimeouts
        )
        if !hasStoredRemoval || removalTimeoutValue != normalizedRemoval {
            defaults.set(normalizedRemoval, forKey: tabRemovalTimeoutKey)
        }
        tabRemovalTimeout = normalizedRemoval

        let maxRecentTabsValue = defaults.integer(forKey: maxRecentTabsKey)
        maxRecentTabs = maxRecentTabsValue == 0 ? 5 : maxRecentTabsValue

        if let rawMode = defaults.string(forKey: tabMemoryModeKey),
           let parsedMode = TabMemoryMode(rawValue: rawMode)
        {
            tabMemoryMode = parsedMode
        } else {
            tabMemoryMode = .balanced
        }

        let storedKeepAlive = defaults.stringArray(forKey: alwaysActiveDomainsKey) ?? []
        var normalizedDomains: [String] = []
        var seenDomains: Set<String> = []
        for raw in storedKeepAlive {
            if let host = Self.normalizedKeepAliveHost(from: raw), seenDomains.insert(host).inserted {
                normalizedDomains.append(host)
            }
        }
        alwaysActiveDomains = normalizedDomains

        autoPiPEnabled = defaults.object(forKey: autoPiPEnabledKey) as? Bool ?? true
        passwordsEnabled = defaults.object(forKey: passwordsEnabledKey) as? Bool ?? true
        if let raw = defaults.string(forKey: passwordManagerProviderKey) {
            passwordManagerProvider = PasswordManagerProviderKind(persistedRawValue: raw)
        } else {
            passwordManagerProvider = .lino
        }
        passwordAutofillEnabled = defaults.object(forKey: passwordAutofillEnabledKey) as? Bool ?? true
        passwordAutofillSubmitEnabled = defaults.object(forKey: passwordAutofillSubmitEnabledKey) as? Bool ?? false
        passwordSavePromptsEnabled = defaults.object(forKey: passwordSavePromptsEnabledKey) as? Bool ?? true
        passkeyInterceptionEnabled = defaults.object(forKey: passkeyInterceptionEnabledKey) as? Bool ?? true
        allowBuiltInPasskeysWithExternalPasswordManager = defaults.object(
            forKey: allowBuiltInPasskeysWithExternalPasswordManagerKey
        ) as? Bool ?? false
        trustedNativeMessagingHosts = Self.loadCodable(
            [TrustedNativeMessagingHost].self,
            key: trustedNativeMessagingHostsKey
        ) ?? []
        suppressedPasswordSavePromptHosts = Set(defaults
            .stringArray(forKey: suppressedPasswordSavePromptHostsKey) ?? [])
        pinchToZoomPageEnabled = defaults.object(forKey: pinchToZoomPageEnabledKey) as? Bool ?? false
        siteZoomLevels = Self.loadCodable([String: Double].self, key: siteZoomLevelsKey) ?? [:]
        proxySubscriptions =
            Self.loadCodable([ProxySubscription].self, key: proxySubscriptionsKey) ?? []
        customProxyNodes =
            Self.loadCodable([ProxyNode].self, key: customProxyNodesKey) ?? []
        savedProxies =
            Self.loadCodable([SavedProxyProfile].self, key: savedProxiesKey) ?? []
        proxyBypassLocalNetworks = defaults.object(forKey: proxyBypassLocalNetworksKey) as? Bool ?? true
        proxyBypassRules = defaults.stringArray(forKey: proxyBypassRulesKey) ?? []
        agentInterfaceEnabled = defaults.object(forKey: agentInterfaceEnabledKey) as? Bool ?? true
        agentEdgeGlowEnabled = defaults.object(forKey: agentEdgeGlowEnabledKey) as? Bool ?? true
        if let rawMode = defaults.string(forKey: agentDefaultSpaceModeKey) {
            agentDefaultSpaceMode = AgentDefaultSpaceMode(rawStorageValue: rawMode)
        } else if let legacySpaceID = defaults.string(forKey: legacyDefaultAgentSpaceIDKey),
                  let uuid = UUID(uuidString: legacySpaceID)
        {
            agentDefaultSpaceMode = .specific(uuid)
            defaults.set(agentDefaultSpaceMode.rawStorageValue, forKey: agentDefaultSpaceModeKey)
        } else {
            agentDefaultSpaceMode = .ask
        }

        migrateProxySettingsIfNeeded()
        deduplicateLegacySubscriptionNodesIfNeeded()
    }

    /// Removes custom node entries that were accidentally duplicated from subscription nodes during V1 migration
    /// (same UUID as a subscription node), re-pointing any Space binding cleanly back to the subscription node.
    func deduplicateLegacySubscriptionNodesIfNeeded(userDefaults: UserDefaults? = nil) {
        let store = userDefaults ?? defaults
        guard !store.bool(forKey: proxyDedupMigrationKey) else { return }

        let subNodesById = Dictionary(
            proxySubscriptions.flatMap(\.nodes).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let duplicateIDs = Set(customProxyNodes.map(\.id)).intersection(subNodesById.keys)

        if !duplicateIDs.isEmpty {
            let prefix = "settings.container."
            let suffix = ".environment"
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            for key in store.dictionaryRepresentation().keys where key.hasPrefix(prefix) && key.hasSuffix(suffix) {
                guard let data = store.data(forKey: key),
                      var env = try? decoder.decode(SpaceEnvironmentSettings.self, from: data),
                      case .customNode(let nodeId) = env.proxyBinding,
                      duplicateIDs.contains(nodeId),
                      let subNode = subNodesById[nodeId]
                else { continue }

                env.proxyBinding = .node(subNode)
                if let encoded = try? encoder.encode(env) {
                    store.set(encoded, forKey: key)
                }
            }

            customProxyNodes.removeAll { duplicateIDs.contains($0.id) }
        }

        store.set(true, forKey: proxyDedupMigrationKey)
    }

    /// One-time idempotent migration when decoupling per-Space proxy binding from fingerprint isolation:
    /// 1. Any legacy Space with `isIsolationEnabled == false` had its proxy inactive before; reset it to `.system`
    ///    so upgrading never unexpectedly activates an old stale proxy.
    /// 2. Any legacy `SavedProxyProfile` without `preHop` is promoted into `customProxyNodes` and its Space
    ///    bindings are re-pointed to `.customNode(nodeId)`.
    func migrateProxySettingsIfNeeded(userDefaults: UserDefaults? = nil) {
        let store = userDefaults ?? defaults
        guard !store.bool(forKey: proxyDecoupledMigrationKey) else { return }

        var migratedProfileToNode: [UUID: UUID] = [:]
        var updatedCustomNodes = customProxyNodes
        var remainingChains: [SavedProxyProfile] = []
        for profile in savedProxies {
            if profile.preHop == nil {
                var node = profile.primaryNode
                if !profile.name.isEmpty {
                    node.name = profile.name
                }
                if !updatedCustomNodes.contains(where: { $0.id == node.id }) {
                    updatedCustomNodes.append(node)
                }
                migratedProfileToNode[profile.id] = node.id
            } else {
                remainingChains.append(profile)
            }
        }

        let prefix = "settings.container."
        let suffix = ".environment"
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for key in store.dictionaryRepresentation().keys where key.hasPrefix(prefix) && key.hasSuffix(suffix) {
            guard let data = store.data(forKey: key),
                  var env = try? decoder.decode(SpaceEnvironmentSettings.self, from: data)
            else { continue }

            var changed = false
            if !env.isIsolationEnabled, env.proxyBinding != .system {
                env.proxyBinding = .system
                changed = true
            } else if case .savedProxy(let profileId) = env.proxyBinding,
                      let migratedNodeId = migratedProfileToNode[profileId]
            {
                env.proxyBinding = .customNode(migratedNodeId)
                changed = true
            }

            if changed, let encoded = try? encoder.encode(env) {
                store.set(encoded, forKey: key)
            }
        }

        if !migratedProfileToNode.isEmpty {
            customProxyNodes = updatedCustomNodes
            savedProxies = remainingChains
        }

        store.set(true, forKey: proxyDecoupledMigrationKey)
    }

    // MARK: - Per-container helpers

    func defaultSearchEngineId(for containerId: UUID) -> String? {
        defaults.string(forKey: keyForDefaultSearch(for: containerId))
    }

    func setDefaultSearchEngineId(_ id: String?, for containerId: UUID) {
        defaults.set(id, forKey: keyForDefaultSearch(for: containerId))
        objectWillChange.send()
    }

    func defaultAIEngineId(for containerId: UUID) -> String? {
        defaults.string(forKey: keyForDefaultAI(for: containerId))
    }

    func setDefaultAIEngineId(_ id: String?, for containerId: UUID) {
        defaults.set(id, forKey: keyForDefaultAI(for: containerId))
        objectWillChange.send()
    }

    func autoClearTabsAfter(for containerId: UUID) -> AutoClearTabsAfter {
        if let raw = defaults.string(forKey: keyForAutoClear(for: containerId)),
           let value = AutoClearTabsAfter(rawValue: raw)
        {
            return value
        }
        return .never
    }

    func setAutoClearTabsAfter(_ value: AutoClearTabsAfter, for containerId: UUID) {
        defaults.set(value.rawValue, forKey: keyForAutoClear(for: containerId))
        objectWillChange.send()
    }

    private func invalidatePrivacyCache() {
        cacheLock.lock()
        privacySettingsCache.removeAll()
        cacheLock.unlock()
    }

    func privacySettings(for containerId: UUID) -> SpacePrivacySettings {
        cacheLock.lock()
        if let cached = privacySettingsCache[containerId] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = Self.loadCodable(SpacePrivacySettings.self, key: keyForPrivacySettings(for: containerId))
            ?? legacyPrivacySettings

        cacheLock.lock()
        privacySettingsCache[containerId] = resolved
        cacheLock.unlock()
        return resolved
    }

    /// Returns persisted privacy settings across configured Spaces so AdBlock launch prewarm only
    /// maps rule lists and advanced engines that the user's Spaces actually enable.
    func configuredSpacePrivacySettings() -> [SpacePrivacySettings] {
        let prefix = "settings.container."
        let suffix = ".privacy"
        var results: [SpacePrivacySettings] = []
        for (key, value) in defaults.dictionaryRepresentation() {
            guard key.hasPrefix(prefix), key.hasSuffix(suffix), let data = value as? Data else {
                continue
            }
            if let decoded = try? JSONDecoder().decode(SpacePrivacySettings.self, from: data) {
                results.append(decoded)
            }
        }
        return results.isEmpty ? [legacyPrivacySettings] : results
    }

    func setPrivacySettings(_ value: SpacePrivacySettings, for containerId: UUID) {
        cacheLock.lock()
        privacySettingsCache[containerId] = value
        cacheLock.unlock()
        saveCodable(value, forKey: keyForPrivacySettings(for: containerId))
        objectWillChange.send()
    }

    func notifySpacePrivacySettingsChanged(for containerId: UUID, reloadTabs: Bool = false) {
        NotificationCenter.default.post(
            name: .spacePrivacySettingsChanged,
            object: nil,
            userInfo: [
                "containerId": containerId,
                "reloadTabs": reloadTabs
            ]
        )
    }

    func setAdBlockDomainAllowed(
        _ allowed: Bool,
        host: String,
        for containerId: UUID,
        reloadTabs: Bool = true
    ) {
        var updated = privacySettings(for: containerId)
        updated.adBlock.setDomainAllowed(allowed, host: host)
        setPrivacySettings(updated, for: containerId)
        notifySpacePrivacySettingsChanged(for: containerId, reloadTabs: reloadTabs)
    }

    func environmentSettings(for containerId: UUID) -> SpaceEnvironmentSettings {
        cacheLock.lock()
        if let cached = environmentSettingsCache[containerId] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = Self.loadCodable(SpaceEnvironmentSettings.self, key: keyForEnvironmentSettings(for: containerId))
            ?? SpaceEnvironmentSettings.defaultSettings(for: containerId)

        cacheLock.lock()
        environmentSettingsCache[containerId] = resolved
        cacheLock.unlock()
        return resolved
    }

    func setEnvironmentSettings(_ value: SpaceEnvironmentSettings, for containerId: UUID) {
        cacheLock.lock()
        environmentSettingsCache[containerId] = value
        cacheLock.unlock()
        saveCodable(value, forKey: keyForEnvironmentSettings(for: containerId))
        objectWillChange.send()
    }

    func showInPrivateMode(for containerId: UUID) -> Bool {
        defaults.bool(forKey: keyForShowInPrivateMode(for: containerId))
    }

    func setShowInPrivateMode(_ enabled: Bool, for containerId: UUID) {
        defaults.set(enabled, forKey: keyForShowInPrivateMode(for: containerId))
        objectWillChange.send()
        NotificationCenter.default.post(
            name: .privateSpaceVisibilityDidChange,
            object: nil,
            userInfo: [
                "containerId": containerId,
                "enabled": enabled
            ]
        )
    }

    enum SpaceEnvironmentApplyAction: Equatable {
        case none
        case applyWithoutReload
        case applyAndReloadTabs
        case applyAndResolveTimezoneThenReloadTabs
    }

    static func environmentApplyAction(
        from previous: SpaceEnvironmentSettings,
        to updated: SpaceEnvironmentSettings
    ) -> SpaceEnvironmentApplyAction {
        guard updated != previous else { return .none }

        let proxyChanged = updated.proxyBinding != previous.proxyBinding
        let isolationChanged = updated.isIsolationEnabled != previous.isIsolationEnabled

        guard updated.isIsolationEnabled else {
            // Turning isolation off must reload live tabs to strip injected fingerprint scripts;
            // otherwise (proxy-only changes with isolation off) switch proxy without reloading tabs.
            return isolationChanged ? .applyAndReloadTabs : .applyWithoutReload
        }

        if proxyChanged || isolationChanged {
            return updated.needsGeoIPResolution
                ? .applyAndResolveTimezoneThenReloadTabs
                : .applyAndReloadTabs
        }

        let environmentRuntimeChanged =
            updated.devicePresetId != previous.devicePresetId
            || updated.timezoneMode != previous.timezoneMode
            || updated.languageMode != previous.languageMode
            || updated.fontIsolationEnabled != previous.fontIsolationEnabled
            || updated.preventWebRTCLeak != previous.preventWebRTCLeak
            || updated.effectiveTimezone != previous.effectiveTimezone
            || updated.effectiveLanguages != previous.effectiveLanguages

        return environmentRuntimeChanged ? .applyAndReloadTabs : .applyWithoutReload
    }

    private struct TimezoneResolutionEntry {
        let token: UUID
        let binding: SpaceProxyBinding
        var reloadTabs: Bool
        let task: Task<Void, Never>
    }

    private var timezoneResolutionTasks: [UUID: TimezoneResolutionEntry] = [:]

    func applyEnvironmentSettings(_ updated: SpaceEnvironmentSettings, for containerId: UUID) {
        let previous = environmentSettings(for: containerId)
        let action = Self.environmentApplyAction(from: previous, to: updated)
        guard action != .none else { return }

        setEnvironmentSettings(updated, for: containerId)

        switch action {
        case .none:
            return
        case .applyWithoutReload:
            if !updated.isIsolationEnabled || updated.proxyBinding != previous.proxyBinding {
                cancelTimezoneResolution(for: containerId)
            }
            notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: false)
        case .applyAndReloadTabs:
            cancelTimezoneResolution(for: containerId)
            notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: true)
        case .applyAndResolveTimezoneThenReloadTabs:
            notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: false)
            resolveProxyTimezoneIfNeeded(for: containerId, reloadTabs: true)
        }
    }

    private func cancelTimezoneResolution(for containerId: UUID) {
        cacheLock.lock()
        let existing = timezoneResolutionTasks.removeValue(forKey: containerId)
        cacheLock.unlock()
        existing?.task.cancel()
    }

    /// System-proxy Spaces exit through whatever the Mac VPN currently routes, so their cached GeoIP can go stale.
    static func shouldRefreshSystemProxyGeoIP(_ settings: SpaceEnvironmentSettings) -> Bool {
        settings.isIsolationEnabled
            && settings.proxyBinding == .system
            && (settings.resolvedProxyTimezone != nil || settings.resolvedProxyCountryCode != nil)
    }

    private var systemProxyGeoIPRefreshedThisSession: Set<UUID> = []
    private var systemProxyGeoIPRefreshWork: DispatchWorkItem?

    /// Main thread. Network path change / wake: re-probe every loaded system-proxy Space (debounced, the monitor fires in bursts).
    func scheduleSystemProxyGeoIPRefresh() {
        cacheLock.lock()
        let hasEligibleSpace = environmentSettingsCache.values.contains(where: Self.shouldRefreshSystemProxyGeoIP)
        cacheLock.unlock()
        guard hasEligibleSpace else {
            systemProxyGeoIPRefreshWork?.cancel()
            systemProxyGeoIPRefreshWork = nil
            return
        }

        systemProxyGeoIPRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cacheLock.lock()
            let snapshot = self.environmentSettingsCache
            self.cacheLock.unlock()
            for (id, settings) in snapshot where Self.shouldRefreshSystemProxyGeoIP(settings) {
                self.systemProxyGeoIPRefreshedThisSession.insert(id)
                self.resolveProxyTimezoneIfNeeded(for: id, force: true)
            }
        }
        systemProxyGeoIPRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// First use of a system-proxy Space after launch: the cached exit may be from a previous VPN session.
    func refreshSystemProxyGeoIPOnceIfNeeded(for containerId: UUID) {
        guard Self.shouldRefreshSystemProxyGeoIP(environmentSettings(for: containerId)),
              systemProxyGeoIPRefreshedThisSession.insert(containerId).inserted
        else { return }
        resolveProxyTimezoneIfNeeded(for: containerId, force: true)
    }

    func resolveProxyTimezoneIfNeeded(for containerId: UUID, reloadTabs: Bool = false, force: Bool = false) {
        let current = environmentSettings(for: containerId)
        guard current.needsGeoIPResolution || (force && Self.shouldRefreshSystemProxyGeoIP(current)) else {
            if reloadTabs {
                notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: true)
            }
            return
        }

        let binding = current.proxyBinding
        let token = UUID()

        cacheLock.lock()
        if var existing = timezoneResolutionTasks[containerId], existing.binding == binding {
            if reloadTabs && !existing.reloadTabs {
                existing.reloadTabs = true
                timezoneResolutionTasks[containerId] = existing
            }
            cacheLock.unlock()
            return
        }
        let staleTask = timezoneResolutionTasks.removeValue(forKey: containerId)?.task
        cacheLock.unlock()
        staleTask?.cancel()

        let customNodes = customProxyNodes
        let saved = savedProxies
        let task = Task {
            let result = await SingBoxManager.shared.testConnection(
                for: binding,
                customNodes: customNodes,
                savedProxies: saved
            )
            await MainActor.run {
                self.cacheLock.lock()
                guard let entry = self.timezoneResolutionTasks[containerId], entry.token == token else {
                    self.cacheLock.unlock()
                    return
                }
                self.timezoneResolutionTasks.removeValue(forKey: containerId)
                let shouldReload = entry.reloadTabs
                self.cacheLock.unlock()

                guard !Task.isCancelled else { return }

                var latest = self.environmentSettings(for: containerId)
                guard latest.isIsolationEnabled,
                      latest.proxyBinding == binding
                else {
                    return
                }

                let before = latest
                if let result {
                    // Forced refreshes overwrite only on success, so a failed probe keeps the last good values.
                    if case .followProxy = latest.timezoneMode,
                       force || latest.resolvedProxyTimezone == nil,
                       let timezone = result.timezone,
                       !timezone.isEmpty
                    {
                        latest.resolvedProxyTimezone = timezone
                    }
                    if force || latest.resolvedProxyCountryCode == nil,
                       let country = result.countryCode,
                       !country.isEmpty
                    {
                        latest.resolvedProxyCountryCode = country
                    }
                }
                if latest != before {
                    self.setEnvironmentSettings(latest, for: containerId)
                    // Only reload live tabs when triggered by an explicit proxy/container switch;
                    // passive background GeoIP keeps reloadTabs == false so OAuth/verification flows don't break.
                    self.notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: shouldReload)
                } else if shouldReload {
                    self.notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: true)
                }
            }
        }

        cacheLock.lock()
        timezoneResolutionTasks[containerId] = TimezoneResolutionEntry(
            token: token,
            binding: binding,
            reloadTabs: reloadTabs,
            task: task
        )
        cacheLock.unlock()
    }

    func notifySpaceEnvironmentSettingsChanged(for containerId: UUID, reloadTabs: Bool = false) {
        NotificationCenter.default.post(
            name: .spaceEnvironmentSettingsChanged,
            object: nil,
            userInfo: [
                "containerId": containerId,
                "reloadTabs": reloadTabs
            ]
        )
    }

    func removeContainerSettings(for containerId: UUID) {
        cacheLock.lock()
        privacySettingsCache.removeValue(forKey: containerId)
        environmentSettingsCache.removeValue(forKey: containerId)
        cacheLock.unlock()
        defaults.removeObject(forKey: keyForDefaultSearch(for: containerId))
        defaults.removeObject(forKey: keyForDefaultAI(for: containerId))
        defaults.removeObject(forKey: keyForAutoClear(for: containerId))
        defaults.removeObject(forKey: keyForPrivacySettings(for: containerId))
        defaults.removeObject(forKey: keyForEnvironmentSettings(for: containerId))
        defaults.removeObject(forKey: keyForShowInPrivateMode(for: containerId))
        removeContainerFromOrder(containerId)
        objectWillChange.send()
    }

    /// Removes orphaned `settings.container.<UUID>.*` keys for Spaces that no longer exist in SwiftData
    /// so `UserDefaults` stays compact over months of creating/deleting Spaces.
    @discardableResult
    func pruneOrphanedContainerSettings(
        keeping validContainerIDs: Set<UUID>,
        userDefaults: UserDefaults? = nil
    ) -> Int {
        guard !validContainerIDs.isEmpty else { return 0 }
        let store = userDefaults ?? defaults
        let prefix = "settings.container."
        var removedCount = 0
        var removedIDs: Set<UUID> = []

        for key in store.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let remainder = key.dropFirst(prefix.count)
            guard let dotIdx = remainder.firstIndex(of: ".") else { continue }
            let uuidString = String(remainder[..<dotIdx])
            guard let uuid = UUID(uuidString: uuidString), !validContainerIDs.contains(uuid) else {
                continue
            }
            store.removeObject(forKey: key)
            removedCount += 1
            removedIDs.insert(uuid)
        }

        if !removedIDs.isEmpty, userDefaults == nil {
            cacheLock.lock()
            for id in removedIDs {
                privacySettingsCache.removeValue(forKey: id)
                environmentSettingsCache.removeValue(forKey: id)
            }
            cacheLock.unlock()
        }

        let storedOrder = (store.stringArray(forKey: spaceOrderKey) ?? []).compactMap(UUID.init(uuidString:))
        let filteredOrder = storedOrder.filter { validContainerIDs.contains($0) }
        if filteredOrder.count != storedOrder.count {
            removedCount += storedOrder.count - filteredOrder.count
            if userDefaults == nil {
                if Thread.isMainThread {
                    spaceOrder = filteredOrder
                } else {
                    // Remove only the known-orphaned UUIDs on main so a newly created or reordered Space is never clobbered.
                    let orphanedIDs = Set(storedOrder).subtracting(validContainerIDs)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let liveFiltered = self.spaceOrder.filter { !orphanedIDs.contains($0) }
                        if liveFiltered.count != self.spaceOrder.count {
                            self.spaceOrder = liveFiltered
                        }
                    }
                }
            } else {
                store.set(filteredOrder.map(\.uuidString), forKey: spaceOrderKey)
            }
        }
        return removedCount
    }

    // MARK: - Permissions

    func upsertSitePermission(_ permission: SitePermissionSettings) {
        var copy = sitePermissions
        copy[permission.host] = permission
        sitePermissions = copy
    }

    func removeSitePermission(host: String) {
        var copy = sitePermissions
        copy.removeValue(forKey: host)
        sitePermissions = copy
    }

    // MARK: - Custom Search Engines

    func addCustomSearchEngine(_ engine: CustomSearchEngine) {
        var engines = customSearchEngines
        engines.append(engine)
        customSearchEngines = engines
    }

    func removeCustomSearchEngine(withId id: String) {
        customSearchEngines = customSearchEngines.filter { $0.id != id }
    }

    func updateCustomSearchEngine(_ engine: CustomSearchEngine) {
        var engines = customSearchEngines
        if let index = engines.firstIndex(where: { $0.id == engine.id }) {
            engines[index] = engine
            customSearchEngines = engines
        }
    }

    // MARK: - Custom Keyboard Shortcuts

    func setCustomKeyboardShortcut(id: String, keyChord: KeyChord) {
        var shortcuts = customKeyboardShortcuts
        shortcuts[id] = keyChord
        customKeyboardShortcuts = shortcuts
    }

    func removeCustomKeyboardShortcut(id: String) {
        var shortcuts = customKeyboardShortcuts
        shortcuts.removeValue(forKey: id)
        customKeyboardShortcuts = shortcuts
    }

    // MARK: - Password prompts

    func suppressPasswordSavePrompts(for host: String) {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return }
        suppressedPasswordSavePromptHosts.insert(normalizedHost)
    }

    func allowPasswordSavePrompts(for host: String) {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return }
        suppressedPasswordSavePromptHosts.remove(normalizedHost)
    }

    func allowsPasswordSavePrompts(for host: String) -> Bool {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return true }
        return !suppressedPasswordSavePromptHosts.contains(normalizedHost)
    }

    // MARK: - Always-Active Tab Domains

    static func normalizedKeepAliveHost(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let candidateHost: String
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            candidateHost = host
        } else if let url = URL(string: "https://\(trimmed)"), let host = url.host, !host.isEmpty {
            candidateHost = host
        } else {
            return nil
        }
        var host = candidateHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        guard !host.isEmpty, !host.contains(" "), host.contains(".") || host == "localhost" else {
            return nil
        }
        return host
    }

    static func normalizedKeepAliveHost(from url: URL?) -> String? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host
        else {
            return nil
        }
        return normalizedKeepAliveHost(from: host)
    }

    func isAlwaysActiveDomain(for url: URL?) -> Bool {
        guard let host = Self.normalizedKeepAliveHost(from: url) else { return false }
        return alwaysActiveDomains.contains { rule in
            host == rule || host.hasSuffix(".\(rule)")
        }
    }

    @discardableResult
    func addAlwaysActiveDomain(_ raw: String) -> String? {
        guard let host = Self.normalizedKeepAliveHost(from: raw) else { return nil }
        if !alwaysActiveDomains.contains(host) {
            alwaysActiveDomains.append(host)
        }
        return host
    }

    func removeAlwaysActiveDomain(_ host: String) {
        let normalized = Self.normalizedKeepAliveHost(from: host) ?? host.lowercased()
        alwaysActiveDomains.removeAll { $0 == normalized }
    }

    @discardableResult
    func toggleAlwaysActiveDomain(for url: URL?) -> Bool {
        guard let host = Self.normalizedKeepAliveHost(from: url) else { return false }
        if let existing = alwaysActiveDomains.first(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            alwaysActiveDomains.removeAll { $0 == existing }
            return false
        }
        alwaysActiveDomains.append(host)
        return true
    }

    // MARK: - Space Ordering

    static func sortedContainers(_ containers: [TabContainer], order: [UUID]) -> [TabContainer] {
        guard !order.isEmpty else {
            return containers.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(order.count)
        for (idx, id) in order.enumerated() where indexByID[id] == nil {
            indexByID[id] = idx
        }

        return containers.sorted { lhs, rhs in
            let leftIndex = indexByID[lhs.id]
            let rightIndex = indexByID[rhs.id]
            switch (leftIndex, rightIndex) {
            case (let l?, let r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    func sortedContainers(_ containers: [TabContainer]) -> [TabContainer] {
        Self.sortedContainers(containers, order: spaceOrder)
    }

    static func reorderedIDs(
        for containers: [TabContainer],
        currentOrder: [UUID],
        moving sourceID: UUID,
        to destinationID: UUID
    ) -> [UUID]? {
        guard sourceID != destinationID else { return nil }
        var orderedIDs = sortedContainers(containers, order: currentOrder).map(\.id)
        guard let fromIndex = orderedIDs.firstIndex(of: sourceID),
              let toIndex = orderedIDs.firstIndex(of: destinationID),
              fromIndex != toIndex
        else { return nil }

        let moved = orderedIDs.remove(at: fromIndex)
        orderedIDs.insert(moved, at: toIndex)
        return orderedIDs
    }

    func reorderContainers(_ containers: [TabContainer], moving sourceID: UUID, to destinationID: UUID) {
        guard let orderedIDs = Self.reorderedIDs(
            for: containers,
            currentOrder: spaceOrder,
            moving: sourceID,
            to: destinationID
        ) else { return }
        spaceOrder = orderedIDs
    }

    func removeContainerFromOrder(_ containerID: UUID) {
        guard spaceOrder.contains(containerID) else { return }
        spaceOrder.removeAll { $0 == containerID }
    }

    // MARK: - Page Zoom

    func siteZoomLevel(for url: URL?) -> CGFloat {
        guard let url, let host = PasswordManagerService.normalizedHost(from: url),
              let saved = siteZoomLevels[host]
        else {
            return 1.0
        }
        return BrowserPage.clampPageZoom(CGFloat(saved))
    }

    func setSiteZoomLevel(_ zoom: CGFloat, for url: URL?) {
        guard let url, let host = PasswordManagerService.normalizedHost(from: url) else {
            return
        }
        let clamped = BrowserPage.clampPageZoom(zoom)
        if abs(clamped - 1.0) < 0.005 {
            if siteZoomLevels[host] != nil {
                siteZoomLevels.removeValue(forKey: host)
            }
        } else {
            siteZoomLevels[host] = Double(clamped)
        }
    }

    // MARK: - Native Messaging Trust

    func isNativeMessagingHostTrusted(
        extensionID: String,
        hostName: String,
        canonicalBinaryPath: String
    ) -> Bool {
        trustedNativeMessagingHosts.contains {
            $0.extensionID == extensionID
                && $0.hostName == hostName
                && $0.canonicalBinaryPath == canonicalBinaryPath
        }
    }

    func trustNativeMessagingHost(
        extensionID: String,
        extensionName: String,
        hostName: String,
        canonicalBinaryPath: String
    ) {
        guard !isNativeMessagingHostTrusted(
            extensionID: extensionID,
            hostName: hostName,
            canonicalBinaryPath: canonicalBinaryPath
        ) else { return }
        trustedNativeMessagingHosts.append(
            TrustedNativeMessagingHost(
                extensionID: extensionID,
                extensionName: extensionName,
                hostName: hostName,
                canonicalBinaryPath: canonicalBinaryPath,
                grantedAt: Date()
            )
        )
    }

    func revokeTrustedNativeMessagingHost(_ host: TrustedNativeMessagingHost) {
        trustedNativeMessagingHosts.removeAll { $0.id == host.id }
    }

    // MARK: - Codable helpers

    private func saveCodable(_ value: some Encodable, forKey key: String) {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, key: String) -> T? {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Normalization helpers

    private static func normalizeTimeout(
        _ raw: TimeInterval,
        defaultSeconds: TimeInterval,
        supported: [TimeInterval]
    ) -> TimeInterval {
        let value: TimeInterval = raw == 0 ? defaultSeconds : raw

        if supported.contains(value) {
            return value
        }

        return supported.min { lhs, rhs in
            abs(lhs - value) < abs(rhs - value)
        } ?? defaultSeconds
    }

    private var legacyPrivacySettings: SpacePrivacySettings {
        SpacePrivacySettings(
            blockThirdPartyTrackers: blockThirdPartyTrackers,
            blockFingerprinting: blockFingerprinting,
            adBlocking: adBlocking,
            cookiesPolicy: cookiesPolicy
        )
    }
}
