import AppKit
import SwiftData
import SwiftUI

struct ExternalPasswordManagersSettingsSection: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var dialogManager: DialogManager

    let containers: [TabContainer]
    @Binding var selectedSpaceID: UUID?

    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var extensionStore = WebExtensionStore.shared

    @State private var installingPresetID: String?
    @State private var statusBanner: (title: String, message: String)?
    @State private var diagnostics: [(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)] = []

    private var activeSpace: TabContainer? {
        if let selectedSpaceID, let match = containers.first(where: { $0.id == selectedSpaceID }) {
            return match
        }
        return containers.first
    }

    private var installedPasswordExtensions: [WebExtensionRecord] {
        guard let spaceID = activeSpace?.id else { return [] }
        _ = extensionStore.versionToken
        return ExternalPasswordManagerCatalog.installedPasswordExtensions(in: spaceID, store: extensionStore)
    }

    private var hasEnabledExternalPasswordExtension: Bool {
        installedPasswordExtensions.contains { $0.isEnabled }
    }

    private var loadErrorsByID: [UUID: String] {
        if #available(macOS 15.4, *) {
            return WebExtensionManager.shared.loadErrorsByID
        }
        return [:]
    }

    private var extraInstalledExtensions: [WebExtensionRecord] {
        installedPasswordExtensions.filter { record in
            ExternalPasswordManagerCatalog.preset(
                matching: record,
                originalExtensionID: extensionStore.resolvedOriginalExtensionID(for: record)
            ) == nil
        }
    }

    private func installedRecord(for preset: ExternalPasswordManagerPreset) -> WebExtensionRecord? {
        installedPasswordExtensions.first { record in
            ExternalPasswordManagerCatalog.preset(
                matching: record,
                originalExtensionID: extensionStore.resolvedOriginalExtensionID(for: record)
            )?.id == preset.id
        }
    }

    private func diagnostic(for preset: ExternalPasswordManagerPreset) -> NativeMessagingHostDiagnostic? {
        diagnostics.first(where: { $0.preset.id == preset.id })?.diagnostic
    }

    var body: some View {
        SettingsCard(showDivider: true) {
            VStack(alignment: .leading, spacing: 12) {
                headerRow

                if #unavailable(macOS 15.4) {
                    Text(L10n.string("Web Extensions (WKWebExtension) require macOS 15.4 or later."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                } else {
                    if hasEnabledExternalPasswordExtension, settings.effectiveBuiltInPasswordsEnabled {
                        conflictHintBanner
                    }

                    unifiedManagersList
                }
            }
        }
        .onAppear {
            if selectedSpaceID == nil {
                selectedSpaceID = containers.first?.id
            }
            diagnostics = ExternalPasswordManagerCatalog.nativeMessagingDiagnostics()
        }
        .alert(
            statusBanner?.title ?? "",
            isPresented: Binding(
                get: { statusBanner != nil },
                set: { if !$0 { statusBanner = nil } }
            )
        ) {
            Button(L10n.string("OK"), role: .cancel) {
                statusBanner = nil
            }
        } message: {
            if let message = statusBanner?.message {
                Text(message)
            }
        }
    }

    // MARK: - Header & Contextual Banners

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L10n.string("Third-Party Password Managers"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.foreground)

            Spacer(minLength: 8)

            if containers.count > 1 {
                spacePickerMenu
            }

            if #available(macOS 15.4, *) {
                LinoButton(
                    label: "Import from Browser",
                    variant: .secondary,
                    size: .sm,
                    leadingIcon: "square.and.arrow.down",
                    height: 28
                ) {
                    scanAndOpenLocalImporter()
                }

                Menu {
                    Button(L10n.string("Desktop Bridge")) {
                        presentDesktopBridgeDialog()
                    }
                    Button(L10n.string("All Extensions")) {
                        openSettingsTab(.extensions)
                    }
                } label: {
                    SettingsOverflowMenuLabel(size: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private var conflictHintBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(theme.mutedForeground)

            Text(L10n.string("Lino's built-in autofill is still on and may overlap with your extension."))
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            LinoButton(label: "Turn Off Built-In", variant: .secondary, size: .sm, height: 26) {
                settings.passwordManagerProvider = .externalExtension
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(theme.accent.opacity(0.65))
                .frame(width: 2)
        }
    }

    // MARK: - Unified List

    private var unifiedManagersList: some View {
        VStack(spacing: 0) {
            ForEach(Array(ExternalPasswordManagerCatalog.presets.enumerated()), id: \.element.id) { index, preset in
                if index > 0 {
                    listDivider
                }
                let installed = installedRecord(for: preset)
                let bridgeReady: Bool = {
                    if case .ready = diagnostic(for: preset) { return true }
                    return false
                }()
                ExternalPasswordManagerRowView(
                    title: preset.name,
                    faviconHost: preset.faviconHost,
                    installedRecord: installed,
                    installedIcon: installed.flatMap { extensionStore.iconImage(for: $0) },
                    loadError: installed.flatMap { loadErrorsByID[$0.id] },
                    isDesktopConnected: installed != nil && bridgeReady,
                    isInstalling: installingPresetID == preset.id,
                    isInstallDisabled: installingPresetID != nil || activeSpace == nil,
                    canSyncToAllSpaces: containers.count > 1,
                    onInstall: { installPreset(preset) },
                    onToggleEnabled: { enabled in
                        guard let installed else { return }
                        extensionStore.setEnabled(enabled, for: installed.id, in: installed.spaceID)
                        if enabled {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                _ = WindowServicesHost.reattachWebExtensions(in: installed.spaceID)
                            }
                        }
                    },
                    onSyncToAllSpaces: {
                        guard let installed else { return }
                        syncExtensionToAllSpaces(installed)
                    },
                    onRemove: {
                        guard let installed else { return }
                        extensionStore.deleteExtension(installed.id, in: installed.spaceID)
                    }
                )
            }

            ForEach(extraInstalledExtensions) { record in
                listDivider
                ExternalPasswordManagerRowView(
                    title: record.name,
                    faviconHost: nil,
                    installedRecord: record,
                    installedIcon: extensionStore.iconImage(for: record),
                    loadError: loadErrorsByID[record.id],
                    isDesktopConnected: false,
                    isInstalling: false,
                    isInstallDisabled: false,
                    canSyncToAllSpaces: containers.count > 1,
                    onInstall: {},
                    onToggleEnabled: { enabled in
                        extensionStore.setEnabled(enabled, for: record.id, in: record.spaceID)
                        if enabled {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                _ = WindowServicesHost.reattachWebExtensions(in: record.spaceID)
                            }
                        }
                    },
                    onSyncToAllSpaces: { syncExtensionToAllSpaces(record) },
                    onRemove: {
                        extensionStore.deleteExtension(record.id, in: record.spaceID)
                    }
                )
            }
        }
    }

    private var listDivider: some View {
        SettingsListDivider(leadingInset: 42)
    }

    // MARK: - Helpers & Actions

    private var spacePickerMenu: some View {
        Menu {
            ForEach(containers) { item in
                Button {
                    selectedSpaceID = item.id
                } label: {
                    let label = item.emoji.isEmpty ? item.name : "\(item.emoji) \(item.name)"
                    if item.id == activeSpace?.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                let label: String = {
                    guard let space = activeSpace else { return L10n.string("Space") }
                    return space.emoji.isEmpty ? space.name : "\(space.emoji) \(space.name)"
                }()
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.8))
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func installPreset(_ preset: ExternalPasswordManagerPreset) {
        guard let spaceID = activeSpace?.id else { return }
        installingPresetID = preset.id
        Task {
            do {
                let candidate = try await extensionStore.prepareInstallCandidate(
                    fromRemoteInput: preset.firefoxInstallURL,
                    spaceID: spaceID
                )
                await MainActor.run {
                    installingPresetID = nil
                    presentConfirmInstallDialog(candidate: candidate)
                }
            } catch {
                await MainActor.run {
                    installingPresetID = nil
                    statusBanner = (L10n.string("Install Failed"), error.localizedDescription)
                }
            }
        }
    }

    private func scanAndOpenLocalImporter() {
        dialogManager.show { id in
            LocalPasswordExtensionImportDialog(
                onSelect: { item in
                    dialogManager.dismiss(id: id)
                    prepareLocalImport(item)
                },
                onClose: {
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func presentDesktopBridgeDialog() {
        let initialDiagnostics = ExternalPasswordManagerCatalog.nativeMessagingDiagnostics()
        diagnostics = initialDiagnostics
        dialogManager.show { id in
            DesktopBridgeDiagnosticsDialog(
                initialDiagnostics: initialDiagnostics,
                onDiagnosticsUpdated: { updated in
                    diagnostics = updated
                },
                onClose: {
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func presentConfirmInstallDialog(candidate: WebExtensionInstallCandidate) {
        dialogManager.show { id in
            ExternalExtensionInstallConfirmationDialog(
                candidate: candidate,
                onConfirm: { allowInPrivate in
                    dialogManager.dismiss(id: id)
                    commitPendingCandidate(candidate, allowInPrivateBrowsing: allowInPrivate)
                },
                onCancel: {
                    extensionStore.discardCandidate(candidate)
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func prepareLocalImport(_ item: DiscoveredBrowserExtension) {
        guard let spaceID = activeSpace?.id else { return }
        do {
            let candidate = try extensionStore.prepareInstallCandidate(from: item.sourceURL, spaceID: spaceID)
            presentConfirmInstallDialog(candidate: candidate)
        } catch {
            statusBanner = (L10n.string("Import Failed"), error.localizedDescription)
        }
    }

    private func commitPendingCandidate(
        _ candidate: WebExtensionInstallCandidate,
        allowInPrivateBrowsing: Bool
    ) {
        do {
            let record = try extensionStore.commitInstall(
                candidate: candidate,
                allowInPrivateBrowsing: allowInPrivateBrowsing,
                initiallyEnabled: true
            )
            ToastManager.shared.show(L10n.format("Installed and enabled %@.", record.name))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                diagnostics = ExternalPasswordManagerCatalog.nativeMessagingDiagnostics()
                _ = WindowServicesHost.reattachWebExtensions(in: record.spaceID)
            }
        } catch {
            extensionStore.discardCandidate(candidate)
            statusBanner = (L10n.string("Install Failed"), error.localizedDescription)
        }
    }

    private func syncExtensionToAllSpaces(_ record: WebExtensionRecord) {
        let targetIDs = containers.map(\.id)
        do {
            let copied = try extensionStore.syncExtension(record, toSpaceIDs: targetIDs, enableInTargets: true)
            if copied == 0 {
                ToastManager.shared.show(L10n.string("Already installed in all Spaces."))
            } else {
                ToastManager.shared.show(L10n.format("Installed %@ into %d additional Space(s).", record.name, copied))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                for spaceID in targetIDs {
                    _ = WindowServicesHost.reattachWebExtensions(in: spaceID)
                }
            }
        } catch {
            statusBanner = (L10n.string("Sync Failed"), error.localizedDescription)
        }
    }
}

// MARK: - Row & Footer Primitives (Matching Lino ExtensionListRowView)

private struct ExternalPasswordManagerRowView: View {
    @Environment(\.theme) private var theme

    let title: String
    let faviconHost: String?
    let installedRecord: WebExtensionRecord?
    let installedIcon: NSImage?
    let loadError: String?
    let isDesktopConnected: Bool
    let isInstalling: Bool
    let isInstallDisabled: Bool
    let canSyncToAllSpaces: Bool
    let onInstall: () -> Void
    let onToggleEnabled: (Bool) -> Void
    let onSyncToAllSpaces: () -> Void
    let onRemove: () -> Void

    @State private var isRowHovered = false

    var body: some View {
        HStack(spacing: 12) {
            iconView

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)

                    if let installedRecord {
                        Text("v\(installedRecord.version)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(theme.mutedForeground.opacity(0.75))
                    }

                    if isDesktopConnected {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text(L10n.string("Desktop Connected"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.mutedForeground)
                        }
                    }
                }

                if let loadError {
                    Text(loadError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.destructive)
                        .lineLimit(2)
                } else if installedRecord?.resolvedSourceKind == .safari {
                    Text(L10n.string("Safari .appex bundle may not work reliably here. Reinstall via Install for best compatibility."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if let installedRecord {
                HStack(spacing: 8) {
                    Menu {
                        if canSyncToAllSpaces {
                            Button(L10n.string("Sync to All Spaces"), action: onSyncToAllSpaces)
                        }
                        Button(L10n.string("Remove Extension"), role: .destructive, action: onRemove)
                    } label: {
                        SettingsOverflowMenuLabel()
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .opacity(isRowHovered ? 1 : 0.85)

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { installedRecord.isEnabled },
                            set: onToggleEnabled
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(theme.accent)
                }
            } else {
                LinoButton(
                    label: isInstalling ? L10n.string("Downloading...") : L10n.string("Install"),
                    variant: .secondary,
                    size: .sm,
                    isDisabled: isInstallDisabled,
                    height: 28,
                    action: onInstall
                )
            }
        }
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isRowHovered ? theme.foreground.opacity(0.03) : Color.clear)
                .padding(.horizontal, -8)
        )
        .contentShape(Rectangle())
        .onHover { isRowHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isRowHovered)
    }

    @ViewBuilder
    private var iconView: some View {
        if let faviconHost {
            SiteFaviconView(host: faviconHost, size: 28, cornerRadius: 7)
                .frame(width: 30, height: 30)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(theme.foreground.opacity(0.08), lineWidth: 0.5)
                )
        } else if let installedIcon {
            Image(nsImage: installedIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(theme.foreground.opacity(0.08), lineWidth: 0.5)
                )
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.foreground.opacity(0.05))
                )
        }
    }
}

// MARK: - Dialogs (Matching LinoDialogCard)

private struct DesktopBridgeDiagnosticsDialog: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared

    @State private var diagnostics: [(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)]
    let onDiagnosticsUpdated: ([(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)]) -> Void
    let onClose: () -> Void

    init(
        initialDiagnostics: [(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)],
        onDiagnosticsUpdated: @escaping ([(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)]) -> Void,
        onClose: @escaping () -> Void
    ) {
        _diagnostics = State(initialValue: initialDiagnostics)
        self.onDiagnosticsUpdated = onDiagnosticsUpdated
        self.onClose = onClose
    }

    var body: some View {
        LinoDialogCard(width: 480) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Image(systemName: "link")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(height: 36, alignment: .leading)

                    Spacer()

                    SettingsInlineIconButton(
                        systemName: "arrow.clockwise",
                        helpText: "Refresh Native Messaging host status"
                    ) {
                        let refreshed = ExternalPasswordManagerCatalog.nativeMessagingDiagnostics()
                        diagnostics = refreshed
                        onDiagnosticsUpdated(refreshed)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Desktop App Bridge"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text(L10n.string("Connects extensions to desktop apps."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                }

                VStack(spacing: 0) {
                    ForEach(Array(diagnostics.enumerated()), id: \.element.preset.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.border.opacity(0.4))
                                .frame(height: 0.5)
                                .padding(.leading, 12)
                        }
                        HStack(spacing: 10) {
                            Circle()
                                .fill(statusColor(item.diagnostic))
                                .frame(width: 8, height: 8)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.preset.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)

                                Text(detailText(for: item.preset, diagnostic: item.diagnostic))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.mutedForeground)
                                    .lineLimit(2)
                            }

                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.mutedBackground.opacity(0.45))
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if !settings.trustedNativeMessagingHosts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("Trusted Native Hosts"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.mutedForeground)

                        VStack(spacing: 0) {
                            ForEach(Array(settings.trustedNativeMessagingHosts.enumerated()), id: \.element.id) { index, host in
                                if index > 0 {
                                    Rectangle()
                                        .fill(theme.border.opacity(0.4))
                                        .frame(height: 0.5)
                                        .padding(.leading, 12)
                                }
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(host.extensionName) → \(host.hostName)")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(theme.foreground)
                                            .lineLimit(1)

                                        Text(host.canonicalBinaryPath)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.mutedForeground)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    SettingsInlineIconButton(
                                        systemName: "xmark",
                                        helpText: "Revoke native host permission"
                                    ) {
                                        settings.revokeTrustedNativeMessagingHost(host)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.mutedBackground.opacity(0.45))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                HStack {
                    Spacer()
                    LinoButton(label: "Done", variant: .secondary, keyboardShortcut: "esc", action: onClose)
                }
                .padding(.top, 2)
            }
        }
    }

    private func statusColor(_ diagnostic: NativeMessagingHostDiagnostic) -> Color {
        switch diagnostic {
        case .ready: return .green
        case .binaryMissing: return .orange
        case .notInstalled: return theme.foreground.opacity(0.25)
        }
    }

    private func detailText(
        for preset: ExternalPasswordManagerPreset,
        diagnostic: NativeMessagingHostDiagnostic
    ) -> String {
        switch diagnostic {
        case .ready(_, let binaryPath, let sourceLabel):
            return L10n.format("Connected via %@ (%@)", sourceLabel, binaryPath)
        case .binaryMissing(_, let expectedBinary, let sourceLabel):
            return L10n.format("Manifest found in %@, but executable is missing: %@", sourceLabel, expectedBinary)
        case .notInstalled:
            return preset.nativeMessagingSetupHint.map { L10n.string($0) }
                ?? L10n.string("Not detected on this Mac.")
        }
    }
}

private struct ExternalExtensionInstallConfirmationDialog: View {
    @Environment(\.theme) private var theme

    let candidate: WebExtensionInstallCandidate
    let onConfirm: (Bool) -> Void
    let onCancel: () -> Void

    @State private var allowInPrivateBrowsing = false

    var body: some View {
        LinoDialogCard(width: 420) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 36, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.format("Install \"%@\"?", candidate.name))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text("v\(candidate.version) · \(candidate.sourceKind.displayName)")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                }

                HStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.mutedForeground)

                    Text(L10n.string("Allow in Private Browsing"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.foreground)

                    Spacer()

                    Toggle("", isOn: $allowInPrivateBrowsing)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(theme.accent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(theme.mutedBackground.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: onCancel)
                    Spacer()
                    LinoButton(label: "Install & Enable", variant: .default, keyboardShortcut: "return") {
                        onConfirm(allowInPrivateBrowsing)
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

private struct LocalPasswordExtensionImportDialog: View {
    @Environment(\.theme) private var theme

    let onSelect: (DiscoveredBrowserExtension) -> Void
    let onClose: () -> Void

    @State private var extensions: [DiscoveredBrowserExtension] = []
    @State private var isScanning = true

    var body: some View {
        LinoDialogCard(width: 480) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 36, alignment: .leading)

                Text(L10n.string("Import Password Manager Extension"))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                if isScanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("Scanning Chrome, Firefox, and Safari extensions..."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                } else if extensions.isEmpty {
                    Text(L10n.string("No password manager extensions were found in Chrome, Firefox, or Safari on this Mac."))
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(maxWidth: .infinity, minHeight: 100, alignment: .center)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(extensions.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Rectangle()
                                        .fill(theme.border.opacity(0.4))
                                        .frame(height: 0.5)
                                        .padding(.leading, 12)
                                }
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(theme.foreground)
                                        Text("\(item.browserName) · v\(item.version)")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(theme.mutedForeground)
                                    }
                                    Spacer()
                                    LinoButton(label: "Import", variant: .secondary, size: .sm, height: 26) {
                                        onSelect(item)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.mutedBackground.opacity(0.45))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .frame(maxHeight: 240)
                }

                HStack {
                    Spacer()
                    LinoButton(label: "Close", variant: .secondary, keyboardShortcut: "esc", action: onClose)
                }
                .padding(.top, 2)
            }
        }
        .task {
            let discovered = await Task.detached(priority: .userInitiated) {
                let all = WebExtensionStore.discoverInstalledBrowserExtensions()
                return ExternalPasswordManagerCatalog.matchingLocalBrowserExtensions(from: all)
            }.value
            extensions = discovered
            isScanning = false
        }
    }
}
