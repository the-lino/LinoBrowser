import SwiftData
import SwiftUI

// swiftlint:disable type_body_length large_tuple
struct SpacesSettingsView: View {
    private enum ClearDataAction: Hashable {
        case cache(UUID)
        case cookies(UUID)
        case history(UUID)
    }

    @Query var rawContainers: [TabContainer]

    @ObservedObject private var settings = SettingsStore.shared

    private var containers: [TabContainer] {
        settings.sortedContainers(rawContainers)
    }
    @ObservedObject private var adBlockEngine = AdBlockEngine.shared
    @State private var searchService = SearchEngineService()
    @State private var selectedContainerId: UUID?
    @State private var completedClearActions: Set<ClearDataAction> = []
    @State private var newAllowedDomainInput: String = ""
    @Environment(\.modelContext) private var modelContext
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager

    private var selectedContainer: TabContainer? {
        containers.first { $0.id == selectedContainerId } ?? containers.first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left spaces switcher
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(containers) { container in
                        SettingsSubRailItem(
                            emoji: container.emoji,
                            title: container.name,
                            isSelected: selectedContainer?.id == container.id
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                selectedContainerId = container.id
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 176)

            Rectangle()
                .fill(theme.foreground.opacity(0.07))
                .frame(width: 1)

            // Right details
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let container = selectedContainer {
                        SettingsCard(header: "Defaults") {
                            SettingsRow(title: "Search Engine") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.defaultSearchEngineId(for: container.id) },
                                        set: { settings.setDefaultSearchEngineId($0, for: container.id) }
                                    )
                                ) {
                                    Text("Use Global Default").tag(nil as String?)
                                    Divider()
                                    ForEach(
                                        searchService.searchEngines.filter { !$0.isAIChat },
                                        id: \.name
                                    ) { engine in
                                        Text(engine.name).tag(Optional(engine.name))
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }

                            SettingsRow(title: "AI Chat") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.defaultAIEngineId(for: container.id) },
                                        set: { settings.setDefaultAIEngineId($0, for: container.id) }
                                    )
                                ) {
                                    Text("Use Global Default").tag(nil as String?)
                                    Divider()
                                    ForEach(
                                        searchService.searchEngines.filter(\.isAIChat),
                                        id: \.name
                                    ) { engine in
                                        Text(engine.name).tag(Optional(engine.name))
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }

                            SettingsRow(title: "Auto Clear Tabs") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.autoClearTabsAfter(for: container.id) },
                                        set: { settings.setAutoClearTabsAfter($0, for: container.id) }
                                    )
                                ) {
                                    ForEach(AutoClearTabsAfter.allCases) { value in
                                        Text(value.displayName).tag(value)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }
                        }

                        environmentSettingsCard(for: container)
                        privacySettingsCard(for: container)
                        adBlockingSettingsCard(for: container)

                        SettingsCard(
                            header: "Clear Data",
                            showDivider: false
                        ) {
                            HStack(spacing: 10) {
                                let cacheDone = completedClearActions.contains(.cache(container.id))
                                LinoButton(
                                    label: clearDataButtonTitle(
                                        for: .cache(container.id),
                                        defaultTitle: "Clear Cache",
                                        completedTitle: "Cache Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: cacheDone,
                                    leadingIcon: cacheDone ? "checkmark" : "archivebox"
                                ) {
                                    PrivacyService.clearCache(container) {
                                        DispatchQueue.main.async {
                                            completedClearActions.insert(.cache(container.id))
                                            toastManager.show(L10n.string("Cache cleared"), icon: .system("trash"))
                                        }
                                    }
                                }
                                .help("\(L10n.string("Clear Cache")) (\(KeyboardShortcuts.ClearData.clearCache.display))")

                                let cookiesDone = completedClearActions.contains(.cookies(container.id))
                                LinoButton(
                                    label: clearDataButtonTitle(
                                        for: .cookies(container.id),
                                        defaultTitle: "Clear Cookies",
                                        completedTitle: "Cookies Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: cookiesDone,
                                    leadingIcon: cookiesDone ? "checkmark" : "globe"
                                ) {
                                    PrivacyService.clearCookies(container) {
                                        DispatchQueue.main.async {
                                            completedClearActions.insert(.cookies(container.id))
                                            toastManager.show(L10n.string("Cookies cleared"), icon: .system("trash"))
                                        }
                                    }
                                }
                                .help("\(L10n.string("Clear Cookies")) (\(KeyboardShortcuts.ClearData.clearCookies.display))")

                                let historyDone = completedClearActions.contains(.history(container.id))
                                LinoButton(
                                    label: clearDataButtonTitle(
                                        for: .history(container.id),
                                        defaultTitle: "Clear History",
                                        completedTitle: "History Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: historyDone,
                                    leadingIcon: historyDone ? "checkmark" : "clock.arrow.circlepath"
                                ) {
                                    let containerId = container.id
                                    let modelContainer = modelContext.container
                                    Task {
                                        if await HistoryManager.clearHistory(
                                            for: containerId,
                                            modelContainer: modelContainer
                                        ) {
                                            completedClearActions.insert(.history(containerId))
                                            toastManager.show(L10n.string("History cleared"), icon: .system("trash"))
                                        }
                                    }
                                }
                                .help("\(L10n.string("Clear History")) (\(KeyboardShortcuts.ClearData.clearHistory.display))")
                            }
                            .padding(.top, 4)
                        }

                    } else {
                        Text("No spaces found")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onAppear {
            if selectedContainerId == nil { selectedContainerId = containers.first?.id }
        }
    }

    @ViewBuilder
    private func environmentSettingsCard(for container: TabContainer) -> some View {
        let envBinding = Binding<SpaceEnvironmentSettings>(
            get: { settings.environmentSettings(for: container.id) },
            set: { newValue in
                if container.isEphemeral != newValue.isEphemeral {
                    container.isEphemeral = newValue.isEphemeral
                    try? modelContext.save()
                }
                settings.applyEnvironmentSettings(newValue, for: container.id)
            }
        )

        SettingsCard(header: "Network Proxy") {
            SpaceProxyPickerRow(settings: envBinding, showsManageButton: true)
        }

        SettingsCard(header: "Isolated Environment") {
            SettingsToggleRow(
                title: L10n.string("Enable isolated hardware & fingerprint"),
                isLocalized: false,
                isOn: Binding(
                    get: { envBinding.wrappedValue.isIsolationEnabled },
                    set: { enabled in
                        var updated = envBinding.wrappedValue
                        updated.isIsolationEnabled = enabled
                        envBinding.wrappedValue = updated
                    }
                )
            )

            if envBinding.wrappedValue.isIsolationEnabled {
                SpaceEnvironmentEditorView(settings: envBinding)
                    .padding(.top, 4)
            }
        }
    }

    private func clearDataButtonTitle(
        for action: ClearDataAction,
        defaultTitle: String,
        completedTitle: String
    ) -> String {
        completedClearActions.contains(action) ? completedTitle : defaultTitle
    }

    private func privacySettingsCard(for container: TabContainer) -> some View {
        SettingsCard(header: "Privacy") {
            SettingsToggleRow(
                title: "Block fingerprinting",
                isOn: privacyBinding(for: container, keyPath: \.blockFingerprinting)
            )

            SettingsRow(title: "Cookies") {
                Picker("", selection: privacyBinding(for: container, keyPath: \.cookiesPolicy)) {
                    ForEach(CookiesPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsToggleRow(
                title: "Use bookmarks in Private windows",
                isOn: Binding(
                    get: { settings.showInPrivateMode(for: container.id) },
                    set: { settings.setShowInPrivateMode($0, for: container.id) }
                )
            )
        }
    }

    @ViewBuilder
    private func adBlockingSettingsCard(for container: TabContainer) -> some View {
        let privacy = settings.privacySettings(for: container.id)
        let activeRules = adBlockEngine.activeRuleCount(for: privacy)

        SettingsCard(header: "Ad Blocking") {
            SettingsToggleRow(
                title: "Enable Ad Blocking",
                isOn: privacyBinding(for: container, keyPath: \.adBlock.enabled)
            )

            if privacy.adBlock.enabled {
                SettingsToggleRow(
                    title: "Block trackers & analytics",
                    isOn: privacyBinding(for: container, keyPath: \.blockThirdPartyTrackers)
                )

                SettingsToggleRow(
                    title: "Chinese regional filters",
                    isOn: privacyBinding(for: container, keyPath: \.adBlock.blockRegional)
                )

                SettingsToggleRow(
                    title: "Block annoyances & cookie popups",
                    isOn: privacyBinding(for: container, keyPath: \.adBlock.blockAnnoyances)
                )

                SettingsToggleRow(
                    title: "Advanced element blocking (JS)",
                    isOn: privacyBinding(for: container, keyPath: \.adBlock.advancedBlocking)
                )

                SettingsRow(title: "Filter Lists") {
                    HStack(spacing: 10) {
                        VStack(alignment: .trailing, spacing: 1) {
                            if activeRules > 0 {
                                Text(L10n.format("%@ rules", activeRules.formatted()))
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.mutedForeground)
                                    .monospacedDigit()
                            }
                            if let lastUpdated = adBlockEngine.lastUpdated {
                                Text(L10n.format("Updated %@", lastUpdated.formatted(.relative(presentation: .named))))
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.mutedForeground.opacity(0.8))
                            }
                        }

                        if adBlockEngine.isUpdating {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            LinoButton(
                                label: "Update Now",
                                variant: .secondary,
                                size: .sm
                            ) {
                                Task {
                                    await adBlockEngine.updateFilters(force: true)
                                }
                            }
                        }
                    }
                }

                allowedDomainsSection(for: container, allowedDomains: privacy.adBlock.allowedDomains)
            }
        }
    }

    @ViewBuilder
    private func allowedDomainsSection(for container: TabContainer, allowedDomains: [String]) -> some View {
        let canAdd = SpaceAdBlockSettings.normalizeDomain(newAllowedDomainInput) != nil

        VStack(alignment: .leading, spacing: 8) {
            Text("Allowed Sites (Paused in this Space)")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.foreground)

            HStack(spacing: 8) {
                LinoInput(
                    text: $newAllowedDomainInput,
                    placeholder: "example.com",
                    size: .sm,
                    leadingIcon: "globe",
                    height: 30,
                    onSubmit: { addAllowedDomain(for: container) }
                )

                LinoButton(
                    label: "Add",
                    variant: canAdd ? .default : .secondary,
                    size: .sm,
                    isDisabled: !canAdd,
                    height: 30
                ) {
                    addAllowedDomain(for: container)
                }
            }

            if !allowedDomains.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(allowedDomains.enumerated()), id: \.element) { index, domain in
                        if index > 0 {
                            SettingsListDivider(leadingInset: 28)
                        }
                        SpaceAllowedDomainRow(domain: domain) {
                            settings.setAdBlockDomainAllowed(false, host: domain, for: container.id, reloadTabs: false)
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func addAllowedDomain(for container: TabContainer) {
        guard let normalized = SpaceAdBlockSettings.normalizeDomain(newAllowedDomainInput) else { return }
        settings.setAdBlockDomainAllowed(true, host: normalized, for: container.id, reloadTabs: false)
        newAllowedDomainInput = ""
    }

    private func privacyBinding<Value>(
        for container: TabContainer,
        keyPath: WritableKeyPath<SpacePrivacySettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                settings.privacySettings(for: container.id)[keyPath: keyPath]
            },
            set: { newValue in
                var updatedSettings = settings.privacySettings(for: container.id)
                updatedSettings[keyPath: keyPath] = newValue
                settings.setPrivacySettings(updatedSettings, for: container.id)
                settings.notifySpacePrivacySettingsChanged(for: container.id)
            }
        )
    }
}

private struct SpaceAllowedDomainRow: View {
    let domain: String
    let onRemove: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            SiteFaviconView(host: domain, size: 18, cornerRadius: 4)
            Text(domain)
                .font(.system(size: 13))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
            Spacer()
            SettingsInlineIconButton(
                systemName: "xmark",
                helpText: "Remove",
                action: onRemove
            )
            .opacity(isHovered ? 1 : 0.85)
        }
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? theme.foreground.opacity(0.035) : .clear)
                .padding(.horizontal, -8)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// swiftlint:enable type_body_length large_tuple
