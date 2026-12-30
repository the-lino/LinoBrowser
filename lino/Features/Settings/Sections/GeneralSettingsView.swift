import AppKit
import SwiftData
import SwiftUI

struct GeneralSettingsView: View {
    @Query private var rawContainers: [TabContainer]
    @Environment(\.theme) private var theme
    @EnvironmentObject var appearanceManager: AppearanceManager
    @EnvironmentObject var updateService: UpdateService
    @EnvironmentObject var localizationManager: LocalizationManager
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var defaultBrowserManager = DefaultBrowserManager.shared
    @ObservedObject private var navigationState = SettingsNavigationState.shared
    @State private var newAlwaysActiveDomain: String = ""
    @State private var isShowingImportSheet = false
    @State private var preferredImportContainerID: UUID?
    @State private var selectedPasswordImportContainerID: UUID?

    private var containers: [TabContainer] {
        settings.sortedContainers(rawContainers)
    }

    private var effectivePasswordImportContainer: TabContainer? {
        if let selectedPasswordImportContainerID,
           let matched = containers.first(where: { $0.id == selectedPasswordImportContainerID })
        {
            return matched
        }
        return containers.first
    }

    private func cleanLabel(_ key: String) -> String {
        L10n.string(key).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
    }

    private var updateStatusSubtitle: String? {
        if let result = updateService.lastCheckResult {
            return result
        }
        if let lastCheck = updateService.lastCheckDate {
            return L10n.format("Last checked: %@", lastCheck.formatted(date: .abbreviated, time: .shortened))
        }
        return nil
    }

    var body: some View {
        SettingsSection {
            heroSection

            AppearanceSelector(selection: $appearanceManager.appearance)

            SettingsCard(header: "Language") {
                SettingsRow(
                    title: cleanLabel("Display language:"),
                    subtitle: L10n.string("Menu bar items update fully after restarting Lino."),
                    isLocalized: false
                ) {
                    Picker("", selection: $localizationManager.language) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            importDataSection

            SettingsCard(header: "Tab Management") {
                SettingsRow(
                    title: L10n.string("Memory mode"),
                    isLocalized: false
                ) {
                    memoryModeSelector
                }

                SettingsRow(
                    title: cleanLabel("Suspend inactive tabs after:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.tabAliveTimeout) {
                        Text("1 hour").tag(TimeInterval(60 * 60))
                        Text("6 hours").tag(TimeInterval(6 * 60 * 60))
                        Text("12 hours").tag(TimeInterval(12 * 60 * 60))
                        Text("1 day").tag(TimeInterval(24 * 60 * 60))
                        Text("2 days").tag(TimeInterval(2 * 24 * 60 * 60))
                        Text("Never").tag(TimeInterval(365 * 24 * 60 * 60))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsRow(
                    title: cleanLabel("Remove tabs after:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.tabRemovalTimeout) {
                        Text("1 hour").tag(TimeInterval(60 * 60))
                        Text("6 hours").tag(TimeInterval(6 * 60 * 60))
                        Text("12 hours").tag(TimeInterval(12 * 60 * 60))
                        Text("1 day").tag(TimeInterval(24 * 60 * 60))
                        Text("2 days").tag(TimeInterval(2 * 24 * 60 * 60))
                        Text("Never").tag(TimeInterval(365 * 24 * 60 * 60))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsRow(
                    title: cleanLabel("Max recent tabs:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.maxRecentTabs) {
                        ForEach(1 ... 10, id: \.self) { num in
                            Text("\(num)").tag(num)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsToggleRow(
                    title: "Auto Picture-in-Picture on tab switch",
                    isOn: $settings.autoPiPEnabled
                )

                SettingsToggleRow(
                    title: "Show open tab count in sidebar",
                    isOn: $settings.showSpaceTabCount
                )

                SettingsToggleRow(
                    title: "Haptic feedback",
                    isOn: $settings.hapticFeedbackEnabled
                )
            }

            alwaysActiveSitesSection

            SettingsCard(header: "Developer") {
                SettingsToggleRow(
                    title: "Enable Web Inspector (Developer Tools)",
                    isOn: $settings.webInspectorEnabled
                )
            }

            AgentSettingsView()

            SettingsCard(header: "Updates", showDivider: false) {
                SettingsToggleRow(
                    title: "Auto-check for updates",
                    isOn: $settings.autoUpdateEnabled
                )

                SettingsRow(
                    title: L10n.string("Check for Updates"),
                    subtitle: updateStatusSubtitle,
                    isLocalized: false
                ) {
                    HStack(spacing: 8) {
                        if updateService.isCheckingForUpdates {
                            ProgressView()
                                .scaleEffect(0.55)
                                .frame(width: 16, height: 16)
                        }

                        if updateService.updateAvailable {
                            Text("Update available!")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.accent)
                        }

                        LinoButton(
                            label: "Check for Updates",
                            variant: .secondary,
                            size: .sm,
                            isDisabled: updateService.isCheckingForUpdates
                        ) {
                            updateService.checkForUpdates()
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingImportSheet) {
            BrowserImportSheet(preferredContainerID: preferredImportContainerID)
                .environmentObject(toastManager)
                .environment(\.locale, localizationManager.locale)
                .withTheme()
        }
        .onAppear {
            consumePendingImportRequestIfNeeded()
        }
        .onChange(of: navigationState.shouldPresentBrowserImportSheet) { _, shouldPresent in
            if shouldPresent {
                consumePendingImportRequestIfNeeded()
            }
        }
    }

    private var importDataSection: some View {
        SettingsCard(
            header: "Import Data",
            description: "Import bookmarks, history, Spaces, or saved passwords from other browsers."
        ) {
            SettingsRow(
                title: "Bookmarks & History",
                subtitle: "Import from Arc, Chrome, Safari, Firefox, or an HTML bookmarks file."
            ) {
                LinoButton(
                    label: "Import...",
                    variant: .secondary,
                    size: .sm,
                    leadingIcon: "square.and.arrow.down"
                ) {
                    preferredImportContainerID = nil
                    isShowingImportSheet = true
                }
            }

            SettingsRow(
                title: "Passwords",
                subtitle: "Import saved logins from Chrome, Safari, Bitwarden, or 1Password CSV."
            ) {
                HStack(spacing: 8) {
                    if containers.count > 1, let target = effectivePasswordImportContainer {
                        Menu {
                            ForEach(containers) { container in
                                Button {
                                    selectedPasswordImportContainerID = container.id
                                } label: {
                                    if container.id == target.id {
                                        Label("\(container.emoji) \(container.name)", systemImage: "checkmark")
                                    } else {
                                        Text("\(container.emoji) \(container.name)")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(target.emoji) \(target.name)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(theme.mutedForeground)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.8))
                            )
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }

                    LinoButton(
                        label: "Import CSV...",
                        variant: .secondary,
                        size: .sm,
                        leadingIcon: "key.horizontal"
                    ) {
                        importPasswordsCSV()
                    }
                }
            }
        }
    }

    private func consumePendingImportRequestIfNeeded() {
        guard navigationState.shouldPresentBrowserImportSheet else { return }
        preferredImportContainerID = navigationState.preferredImportContainerID
        navigationState.shouldPresentBrowserImportSheet = false
        navigationState.preferredImportContainerID = nil
        isShowingImportSheet = true
    }

    private func importPasswordsCSV() {
        PasswordCSVTransferHelper.importCSVWithToast(
            into: effectivePasswordImportContainer?.id,
            toastManager: toastManager
        )
    }

    private var heroSection: some View {
        SettingsCard {
            HStack(alignment: .center, spacing: 14) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme.foreground.opacity(0.75))

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Lino Browser")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text(getAppVersion())
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(theme.mutedForeground.opacity(0.7))
                }

                Spacer(minLength: 12)

                if defaultBrowserManager.isDefault {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                        Text(L10n.string("Default Browser"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.mutedBackground.opacity(0.6))
                    )
                } else {
                    LinoButton(label: "Set as Default", variant: .secondary, size: .sm) {
                        DefaultBrowserManager.requestSetAsDefault()
                    }
                }
            }
        }
        .onAppear {
            defaultBrowserManager.refreshAsync()
        }
    }

    private var memoryModeSelector: some View {
        HStack(spacing: 2) {
            ForEach(TabMemoryMode.allCases) { mode in
                let isSelected = settings.tabMemoryMode == mode
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        settings.tabMemoryMode = mode
                    }
                } label: {
                    Text(mode.displayName)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? theme.background : .clear)
                                .shadow(
                                    color: isSelected ? Color.black.opacity(0.08) : .clear,
                                    radius: 1.5,
                                    y: 0.5
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    isSelected ? theme.foreground.opacity(0.08) : .clear,
                                    lineWidth: 0.5
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.75))
        )
        .fixedSize()
    }

    private var alwaysActiveSitesSection: some View {
        let canAdd = SettingsStore.normalizedKeepAliveHost(from: newAlwaysActiveDomain) != nil

        return SettingsCard(
            header: "Always active sites",
            description: "Sites in this list will never be frozen or unloaded in the background."
        ) {
            HStack(spacing: 8) {
                LinoInput(
                    text: $newAlwaysActiveDomain,
                    placeholder: L10n.string("e.g. chatgpt.com or mail.google.com"),
                    size: .sm,
                    leadingIcon: "globe",
                    height: 30,
                    onSubmit: addAlwaysActiveDomain
                )

                LinoButton(
                    label: "Add",
                    variant: canAdd ? .default : .secondary,
                    size: .sm,
                    isDisabled: !canAdd,
                    height: 30,
                    action: addAlwaysActiveDomain
                )
            }

            if !settings.alwaysActiveDomains.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(settings.alwaysActiveDomains.enumerated()), id: \.element) { index, host in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.border.opacity(0.4))
                                .frame(height: 0.5)
                                .padding(.leading, 40)
                        }

                        HStack(spacing: 10) {
                            SiteFaviconView(host: host, size: 18, cornerRadius: 5)
                            Text(host)
                                .font(.system(size: 13))
                                .foregroundStyle(theme.foreground)
                                .lineLimit(1)
                            Spacer()
                            SettingsInlineIconButton(
                                systemName: "xmark",
                                helpText: "Remove"
                            ) {
                                settings.removeAlwaysActiveDomain(host)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.mutedBackground.opacity(0.35))
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func addAlwaysActiveDomain() {
        if settings.addAlwaysActiveDomain(newAlwaysActiveDomain) != nil {
            newAlwaysActiveDomain = ""
        }
    }

    private func getAppVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L10n.string("Unknown")
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? L10n.string("Unknown")
        return "\(version) (\(build))"
    }
}
