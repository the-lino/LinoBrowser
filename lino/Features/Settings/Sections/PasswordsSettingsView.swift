import SwiftData
import SwiftUI

struct PasswordsSettingsView: View {
    @Environment(\.theme) private var theme
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) var containers: [TabContainer]

    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var passwordManager = PasswordManagerService.shared
    @ObservedObject private var passkeyAuthenticator = LinoPasskeyAuthenticator.shared
    private let providers = PasswordManagerProviderRegistry.shared

    private enum SavedCredentialsTab: String, CaseIterable {
        case passwords
        case passkeys
    }

    @State private var credentialsTab: SavedCredentialsTab = .passwords
    @State private var searchText = ""
    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var spaceFilter: PasswordSpaceFilter = .all
    @State private var selectedExternalSpaceID: UUID?
    @State private var hasInitializedSpaceFilter = false
    @State private var revealedPasswordIDs: [String: String] = [:]
    @State private var pendingDelete: SavedPasswordSummary?
    @State private var pendingDeletePasskey: StoredPasskeySummary?
    @State private var editorMode: PasswordEditorMode?
    @State private var transferStatusTitle: String?
    @State private var transferStatusMessage: String?

    private var selectedProvider: PasswordManagerProviderDescriptor {
        providers.descriptor(for: settings.passwordManagerProvider)
    }

    private var activeContainerIDForWrite: UUID? {
        spaceFilter.containerID ?? containers.first?.id
    }

    private var visibleEntries: [SavedPasswordSummary] {
        passwordManager.entries(for: spaceFilter.containerID)
    }

    private var filteredEntries: [SavedPasswordSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return visibleEntries }

        return visibleEntries.filter { entry in
            entry.host.localizedCaseInsensitiveContains(query)
                || entry.username.localizedCaseInsensitiveContains(query)
                || (entry.notes?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var suppressedHosts: [String] {
        settings.suppressedPasswordSavePromptHosts.sorted()
    }

    private var visiblePasskeys: [StoredPasskeySummary] {
        passkeyAuthenticator.passkeys(for: spaceFilter.containerID)
    }

    private var useBuiltInPasswordsBinding: Binding<Bool> {
        Binding(
            get: { settings.effectiveBuiltInPasswordsEnabled },
            set: { enabled in
                if enabled {
                    settings.passwordManagerProvider = .lino
                    settings.passwordsEnabled = true
                } else {
                    settings.passwordManagerProvider = .externalExtension
                }
            }
        )
    }

    private var useBuiltInPasskeysBinding: Binding<Bool> {
        Binding(
            get: { settings.effectivePasskeyInterceptionEnabled },
            set: { enabled in
                if settings.activePasswordProviderDescriptor.yieldsPasskeyByDefault {
                    if enabled {
                        settings.passkeyInterceptionEnabled = true
                        settings.allowBuiltInPasskeysWithExternalPasswordManager = true
                    } else {
                        settings.allowBuiltInPasskeysWithExternalPasswordManager = false
                    }
                } else {
                    settings.passkeyInterceptionEnabled = enabled
                }
            }
        )
    }

    var body: some View {
        SettingsSection {
            passwordsOverview
            ExternalPasswordManagersSettingsSection(
                containers: containers,
                selectedSpaceID: $selectedExternalSpaceID
            )
            if settings.effectiveBuiltInPasswordsEnabled, !suppressedHosts.isEmpty {
                suppressedHostsSection
            }
            vaultSection
        }
        .onAppear {
            if !hasInitializedSpaceFilter {
                hasInitializedSpaceFilter = true
                if let firstID = containers.first?.id {
                    spaceFilter = .space(firstID)
                    selectedExternalSpaceID = firstID
                }
            }
            if passwordManager.hasActiveUnlockSession {
                isUnlocked = true
                passwordManager.refresh()
            }
        }
        .onChange(of: containers.map(\.id)) { _, containerIDs in
            if case let .space(selectedID) = spaceFilter, !containerIDs.contains(selectedID) {
                spaceFilter = containerIDs.first.map(PasswordSpaceFilter.space) ?? .all
            }
            if let selectedExternalSpaceID, !containerIDs.contains(selectedExternalSpaceID) {
                self.selectedExternalSpaceID = containerIDs.first
            } else if selectedExternalSpaceID == nil {
                selectedExternalSpaceID = containerIDs.first
            }
        }
        .onDisappear {
            searchText = ""
            revealedPasswordIDs.removeAll()
        }
        .sheet(item: $editorMode) { mode in
            PasswordEditorSheet(
                mode: mode,
                containers: containers,
                onSaved: {
                    revealedPasswordIDs.removeAll()
                }
            )
            .environment(\.locale, LocalizationManager.shared.locale)
            .withTheme()
        }
        .alert(
            transferStatusTitle ?? "",
            isPresented: Binding(
                get: { transferStatusTitle != nil },
                set: { if !$0 { transferStatusTitle = nil; transferStatusMessage = nil } }
            )
        ) {
            Button(L10n.string("OK"), role: .cancel) {
                transferStatusTitle = nil
                transferStatusMessage = nil
            }
        } message: {
            if let transferStatusMessage {
                Text(transferStatusMessage)
            }
        }
        .alert("Delete saved password?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let pendingDelete {
                    do {
                        try passwordManager.delete(pendingDelete)
                    } catch {
                        transferStatusTitle = L10n.string("Delete Failed")
                        transferStatusMessage = error.localizedDescription
                    }
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            if let pendingDelete {
                Text(L10n.format(
                    "Remove the saved credential for %@ on %@?",
                    pendingDelete.displayUsername,
                    pendingDelete.host
                ))
            }
        }
        .alert(L10n.string("Delete saved passkey?"), isPresented: Binding(
            get: { pendingDeletePasskey != nil },
            set: { if !$0 { pendingDeletePasskey = nil } }
        )) {
            Button(L10n.string("Delete"), role: .destructive) {
                if let pendingDeletePasskey {
                    passkeyAuthenticator.deletePasskey(pendingDeletePasskey)
                }
                pendingDeletePasskey = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) {
                pendingDeletePasskey = nil
            }
        } message: {
            if let pendingDeletePasskey {
                Text(L10n.format(
                    "Remove the local passkey for %@ (%@)? You will no longer be able to sign in with it on this Mac.",
                    pendingDeletePasskey.rpID,
                    pendingDeletePasskey.displayAccount
                ))
            }
        }
    }

    private var passwordsOverview: some View {
        SettingsCard(header: "Lino Built-In") {
            SettingsToggleRow(
                title: "Use Lino built-in password manager",
                isOn: useBuiltInPasswordsBinding
            )

            if settings.effectiveBuiltInPasswordsEnabled {
                SettingsToggleRow(
                    title: "Autofill on login forms",
                    isOn: $settings.passwordAutofillEnabled
                )

                if settings.passwordAutofillEnabled {
                    SettingsToggleRow(
                        title: "Auto-submit after autofill",
                        isOn: $settings.passwordAutofillSubmitEnabled
                    )
                }

                SettingsToggleRow(
                    title: "Prompt to save passwords",
                    isOn: $settings.passwordSavePromptsEnabled
                )
            }

            SettingsToggleRow(
                title: "Built-in passkeys",
                isOn: useBuiltInPasskeysBinding
            )
        }
    }

    private var passkeysContent: some View {
        Group {
            if visiblePasskeys.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.badge.key")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(theme.foreground.opacity(0.28))

                    Text(L10n.string("No local passkeys saved in this Space yet."))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                }
                .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visiblePasskeys.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            SettingsListDivider(leadingInset: 30)
                        }
                        PasskeyListRow(item: item) {
                            pendingDeletePasskey = item
                        }
                    }
                }
            }
        }
    }

    private var credentialsTabControl: some View {
        HStack(spacing: 16) {
            credentialsTabButton(
                tab: .passwords,
                title: L10n.string("Passwords"),
                count: isUnlocked ? visibleEntries.count : nil
            )
            credentialsTabButton(
                tab: .passkeys,
                title: L10n.string("Passkeys"),
                count: visiblePasskeys.isEmpty ? nil : visiblePasskeys.count
            )
        }
    }

    private func credentialsTabButton(tab: SavedCredentialsTab, title: String, count: Int?) -> some View {
        let isSelected = credentialsTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                credentialsTab = tab
            }
        } label: {
            VStack(spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground.opacity(0.75))

                    if let count {
                        Text("\(count)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.mutedForeground.opacity(isSelected ? 0.85 : 0.6))
                    }
                }

                Capsule()
                    .fill(isSelected ? theme.foreground : Color.clear)
                    .frame(height: 1.5)
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var suppressedHostsSection: some View {
        SettingsCard(header: "Never Save Sites") {
            VStack(spacing: 0) {
                ForEach(Array(suppressedHosts.enumerated()), id: \.element) { index, host in
                    if index > 0 {
                        SettingsListDivider(leadingInset: 28)
                    }
                    SuppressedPasswordHostRow(host: host) {
                        settings.allowPasswordSavePrompts(for: host)
                    }
                }
            }
        }
    }

    private var vaultSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    credentialsTabControl

                    Spacer()

                    if !containers.isEmpty {
                        if credentialsTab == .passkeys {
                            if containers.count > 1 {
                                spaceFilterMenu(height: 28)
                            }
                        } else {
                            if !isUnlocked, containers.count > 1 {
                                spaceFilterMenu(height: 28)
                            }

                            if !isUnlocked {
                                LinoButton(
                                    label: "Import CSV",
                                    variant: .secondary,
                                    size: .sm,
                                    leadingIcon: "square.and.arrow.down",
                                    height: 28
                                ) {
                                    importCSV()
                                }
                            } else {
                                Menu {
                                    Button(L10n.string("Import from CSV...")) {
                                        importCSV()
                                    }
                                    Button(L10n.string("Export to CSV...")) {
                                        exportCSV()
                                    }
                                    .disabled(visibleEntries.isEmpty)
                                } label: {
                                    SettingsOverflowMenuLabel(size: 28)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help(L10n.string("Import / Export"))

                                LinoButton(
                                    label: "Add",
                                    variant: .secondary,
                                    size: .sm,
                                    leadingIcon: "plus",
                                    height: 28
                                ) {
                                    editorMode = .add(defaultContainerID: activeContainerIDForWrite)
                                }

                                LinoButton(
                                    label: "Lock",
                                    variant: .secondary,
                                    size: .sm,
                                    leadingIcon: "lock",
                                    height: 28
                                ) {
                                    lockVault()
                                }
                            }
                        }
                    }
                }

                if containers.isEmpty {
                    emptyState(message: L10n.string("Create a space to start storing passwords."))
                } else if credentialsTab == .passkeys {
                    passkeysContent
                } else if isUnlocked {
                    HStack(spacing: 8) {
                        LinoInput(
                            text: $searchText,
                            placeholder: "Search saved passwords",
                            size: .sm,
                            leadingIcon: "magnifyingglass",
                            height: 30
                        )

                        spaceFilterMenu()
                    }

                    if filteredEntries.isEmpty {
                        if searchText.isEmpty {
                            emptyVaultState
                        } else {
                            emptyState(message: L10n.string("No saved passwords match that search."))
                        }
                    } else {
                        passwordsTable
                    }
                } else {
                    lockedVaultState
                }
            }
        }
    }

    private var lockedVaultState: some View {
        VStack(spacing: 12) {
            Image(systemName: passwordManager.canUseBiometricAuthentication() ? "touchid" : "lock")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(theme.foreground.opacity(0.28))

            Text("Passwords Are Locked")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(theme.mutedForeground)

            LinoButton(
                label: isAuthenticating ? L10n.string("Unlocking...") : L10n.string("Unlock Passwords"),
                variant: .secondary,
                size: .sm,
                isDisabled: isAuthenticating
            ) {
                unlockVault()
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private func spaceFilterMenu(height: CGFloat = 30) -> some View {
        Menu {
            Button {
                spaceFilter = .all
            } label: {
                if spaceFilter == .all {
                    Label(L10n.string("All Spaces"), systemImage: "checkmark")
                } else {
                    Text(L10n.string("All Spaces"))
                }
            }

            Divider()

            ForEach(containers) { item in
                let filter = PasswordSpaceFilter.space(item.id)
                Button {
                    spaceFilter = filter
                } label: {
                    if spaceFilter == filter {
                        Label(containerLabel(for: item), systemImage: "checkmark")
                    } else {
                        Text(containerLabel(for: item))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentSpaceFilterLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)
            }
            .padding(.horizontal, 10)
            .frame(height: height)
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

    private var currentSpaceFilterLabel: String {
        switch spaceFilter {
        case .all:
            return L10n.string("All Spaces")
        case let .space(id):
            if let container = containers.first(where: { $0.id == id }) {
                return containerLabel(for: container)
            }
            return L10n.string("All Spaces")
        }
    }

    private var passwordsTable: some View {
        VStack(spacing: 0) {
            passwordTableHeader

            SettingsHairline()

            passwordTableRows
        }
    }

    private var passwordTableRows: some View {
        let entries = filteredEntries
        return LazyVStack(spacing: 0) {
            ForEach(entries, id: \.id) { entry in
                PasswordTableRowView(
                    entry: entry,
                    subtitle: siteSubtitle(for: entry),
                    revealedPassword: revealedPasswordIDs[entry.id],
                    onCopyUsername: { passwordManager.copyToPasteboard(entry.username) },
                    onToggleReveal: { toggleReveal(entry) },
                    onCopyPassword: { copyPassword(entry) },
                    onEdit: { editEntry(entry) },
                    onDelete: { pendingDelete = entry }
                )

                if entry.id != entries.last?.id {
                    SettingsListDivider(leadingInset: 30)
                }
            }
        }
    }

    private var passwordTableHeader: some View {
        HStack(spacing: 12) {
            tableHeaderCell(L10n.string("Site"), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            tableHeaderCell(L10n.string("Username"), alignment: .leading)
                .frame(width: 190, alignment: .leading)
            tableHeaderCell(L10n.string("Password"), alignment: .leading)
                .frame(width: 164, alignment: .leading)
            tableHeaderCell("", alignment: .trailing)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }

    private func siteSubtitle(for entry: SavedPasswordSummary) -> String? {
        if spaceFilter == .all,
           let containerID = entry.containerID,
           let container = containers.first(where: { $0.id == containerID })
        {
            return "\(container.emoji) \(container.name)"
        }
        if let origin = entry.origin,
           !origin.hasPrefix("https://") || origin.dropFirst(8).contains(":")
        {
            return origin
        }
        return nil
    }

    private func tableHeaderCell(_ title: String, alignment: Alignment) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private var emptyVaultState: some View {
        VStack(spacing: 10) {
            Text(L10n.string("No saved passwords yet."))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.mutedForeground)

            LinoButton(
                label: "Import from CSV...",
                variant: .secondary,
                size: .sm,
                leadingIcon: "square.and.arrow.down"
            ) {
                importCSV()
            }
            .padding(.top, 2)

            if let lastErrorMessage = passwordManager.lastErrorMessage {
                Text(lastErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
    }

    private func emptyState(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .foregroundStyle(.secondary)
            if let lastErrorMessage = passwordManager.lastErrorMessage {
                Text(lastErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private func unlockVault() {
        isAuthenticating = true
        Task {
            let authenticated = await passwordManager.authenticate(reason: L10n.string("Unlock your saved passwords in Lino"))
            await MainActor.run {
                isUnlocked = authenticated
                isAuthenticating = false
                if authenticated {
                    passwordManager.refresh()
                }
            }
        }
    }

    private func lockVault() {
        passwordManager.lockSession()
        isUnlocked = false
        isAuthenticating = false
        searchText = ""
        revealedPasswordIDs.removeAll()
    }

    private func toggleReveal(_ entry: SavedPasswordSummary) {
        if revealedPasswordIDs[entry.id] != nil {
            revealedPasswordIDs[entry.id] = nil
            return
        }

        if let password = try? passwordManager.revealPassword(for: entry) {
            revealedPasswordIDs[entry.id] = password
        }
    }

    private func copyPassword(_ entry: SavedPasswordSummary) {
        if let password = try? passwordManager.revealPassword(for: entry) {
            passwordManager.copySensitiveToPasteboard(password)
        }
    }

    private func editEntry(_ entry: SavedPasswordSummary) {
        let currentPassword = (try? passwordManager.revealPassword(for: entry)) ?? ""
        editorMode = .edit(entry: entry, initialPassword: currentPassword)
    }

    private func importCSV() {
        PasswordCSVTransferHelper.importCSV(into: activeContainerIDForWrite) { result in
            switch result {
            case let .success(summary):
                transferStatusTitle = L10n.string("Import Complete")
                transferStatusMessage = L10n.format(
                    "Added %lld, updated %lld, skipped %lld.",
                    summary.addedCount,
                    summary.updatedCount,
                    summary.skippedCount
                )
            case let .failure(error):
                transferStatusTitle = L10n.string("Import Failed")
                transferStatusMessage = error.localizedDescription
            }
        }
    }

    private func exportCSV() {
        PasswordCSVTransferHelper.exportCSV(for: spaceFilter.containerID) { result in
            switch result {
            case let .success(url):
                transferStatusTitle = L10n.string("Export Complete")
                transferStatusMessage = L10n.format("Saved passwords exported to %@.", url.lastPathComponent)
            case let .failure(error):
                transferStatusTitle = L10n.string("Export Failed")
                transferStatusMessage = error.localizedDescription
            }
        }
    }

    private func containerLabel(for container: TabContainer) -> String {
        "\(container.emoji) \(container.name)"
    }
}

private struct PasswordTableRowView: View {
    let entry: SavedPasswordSummary
    let subtitle: String?
    let revealedPassword: String?
    let onCopyUsername: () -> Void
    let onToggleReveal: () -> Void
    let onCopyPassword: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var isRevealed: Bool {
        revealedPassword != nil
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                SiteFaviconView(host: entry.host, size: 20, cornerRadius: 5)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.host)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Text(entry.displayUsername)
                    .font(.system(size: 12.5))
                    .foregroundStyle(entry.username.isEmpty ? theme.mutedForeground : theme.foreground.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 2)

                rowIconButton(help: L10n.string("Copy username"), action: onCopyUsername) {
                    LinoIcons(icon: .copy, size: .custom(13), color: .secondary)
                }
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
            }
            .frame(width: 190, alignment: .leading)

            HStack(spacing: 2) {
                Text(revealedPassword ?? "••••••••")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(isRevealed ? theme.foreground : theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                rowIconButton(
                    help: isRevealed ? L10n.string("Hide password") : L10n.string("Reveal password"),
                    action: onToggleReveal
                ) {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(theme.mutedForeground)
                }
                .opacity(isHovered || isRevealed ? 1 : 0)
                .allowsHitTesting(isHovered || isRevealed)

                rowIconButton(help: L10n.string("Copy password"), action: onCopyPassword) {
                    LinoIcons(icon: .copy, size: .custom(13), color: .secondary)
                }
                .opacity(isHovered || isRevealed ? 1 : 0)
                .allowsHitTesting(isHovered || isRevealed)
            }
            .frame(width: 164, alignment: .leading)

            HStack(spacing: 4) {
                rowIconButton(help: L10n.string("Edit Password"), action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(theme.mutedForeground)
                }

                rowIconButton(help: L10n.string("Delete saved password"), action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(theme.mutedForeground)
                }
            }
            .frame(width: 56, alignment: .trailing)
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
        }
        .frame(height: subtitle == nil ? 40 : 46)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? theme.foreground.opacity(0.035) : .clear)
                .padding(.horizontal, -8)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func rowIconButton<Label: View>(
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .frame(width: 24, height: 24)
                .background(
                    ConditionallyConcentricRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.mutedBackground.opacity(0.8))
                )
                .clipShape(ConditionallyConcentricRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(ConditionallyConcentricRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(SettingsTactileButtonStyle())
        .help(help)
    }
}

private struct PasskeyListRow: View {
    let item: StoredPasskeySummary
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            SiteFaviconView(host: item.rpID, size: 20, cornerRadius: 5)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.rpID)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)

                Text(item.displayAccount)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            SettingsInlineIconButton(
                systemName: "trash",
                helpText: "Delete passkey",
                action: onDelete
            )
            .opacity(isHovered ? 1 : 0.85)
        }
        .padding(.vertical, 9)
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

private struct SuppressedPasswordHostRow: View {
    let host: String
    let onAllow: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            SiteFaviconView(host: host, size: 18, cornerRadius: 4)
            Text(host)
                .font(.system(size: 13))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
            Spacer()
            SettingsInlineIconButton(
                systemName: "xmark",
                helpText: "Allow save prompts on this site",
                action: onAllow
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
