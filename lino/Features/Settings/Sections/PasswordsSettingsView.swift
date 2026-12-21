import SwiftData
import SwiftUI

struct PasswordsSettingsView: View {
    @Environment(\.theme) private var theme
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) var containers: [TabContainer]

    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var passwordManager = PasswordManagerService.shared
    @ObservedObject private var passkeyAuthenticator = LinoPasskeyAuthenticator.shared
    private let providers = PasswordManagerProviderRegistry.shared

    @State private var searchText = ""
    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var spaceFilter: PasswordSpaceFilter = .all
    @State private var hasInitializedSpaceFilter = false
    @State private var revealedPasswordIDs: [String: String] = [:]
    @State private var hoveredEntryID: String?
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

    var body: some View {
        SettingsSection {
            passwordsOverview
            passkeysSection
            if !suppressedHosts.isEmpty {
                suppressedHostsSection
            }
            vaultSection
        }
        .onAppear {
            if !hasInitializedSpaceFilter {
                hasInitializedSpaceFilter = true
                if let firstID = containers.first?.id {
                    spaceFilter = .space(firstID)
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
                Text("Remove the saved credential for \(pendingDelete.displayUsername) on \(pendingDelete.host)?")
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
        SettingsCard {
            SettingsRow(
                title: L10n.string("Password manager"),
                subtitle: L10n.string(selectedProvider.summary),
                isLocalized: false
            ) {
                Picker("", selection: $settings.passwordManagerProvider) {
                    ForEach(providers.providers) { provider in
                        Text(L10n.string(provider.title)).tag(provider.kind)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsToggleRow(
                title: "Enable password manager",
                isOn: $settings.passwordsEnabled
            )

            SettingsToggleRow(
                title: "Enable built-in passkeys (Touch ID & Phone QR)",
                isOn: $settings.passkeyInterceptionEnabled
            )

            if settings.passwordsEnabled {
                SettingsToggleRow(
                    title: "Autofill on login forms",
                    isOn: $settings.passwordAutofillEnabled
                )

                if settings.passwordAutofillEnabled, selectedProvider.usesBuiltInOverlay {
                    SettingsToggleRow(
                        title: "Auto-submit after autofill",
                        isOn: $settings.passwordAutofillSubmitEnabled
                    )
                }

                if selectedProvider.usesBuiltInVault {
                    SettingsToggleRow(
                        title: "Prompt to save passwords",
                        isOn: $settings.passwordSavePromptsEnabled
                    )
                }
            }

            if !selectedProvider.isAvailable {
                Text("\(L10n.string(selectedProvider.title)) is not yet integrated.")
                    .font(.caption)
                    .foregroundStyle(theme.mutedForeground)
            }
        }
    }

    private var passkeysSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("Passkeys (This Mac)"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        Text(L10n.string("Local Touch ID passkeys stored in Apple Silicon Secure Enclave. Phone QR passkeys stay on your iPhone or Android device."))
                            .font(.caption)
                            .foregroundStyle(theme.mutedForeground)
                    }
                    Spacer()
                }

                if visiblePasskeys.isEmpty {
                    Text(L10n.string("No local passkeys saved in this Space yet."))
                        .font(.caption)
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(visiblePasskeys) { item in
                            HStack(spacing: 10) {
                                SiteFaviconView(host: item.rpID, size: 18, cornerRadius: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.rpID)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(theme.foreground)
                                        if item.effectiveStorageKind == .secureEnclave {
                                            Text(L10n.string("Secure Enclave"))
                                                .font(.system(size: 10, weight: .medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(Color.accentColor.opacity(0.12))
                                                .foregroundStyle(Color.accentColor)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(item.displayAccount)
                                        .font(.caption)
                                        .foregroundStyle(theme.mutedForeground)
                                }
                                Spacer()
                                Button {
                                    pendingDeletePasskey = item
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L10n.string("Delete passkey"))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)

                            if item.id != visiblePasskeys.last?.id {
                                Divider()
                            }
                        }
                    }
                    .background(Color(.controlBackgroundColor).opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color(.separatorColor).opacity(0.45), lineWidth: 1)
                    }
                }
            }
        }
    }

    private var suppressedHostsSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("Never Save Sites"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(L10n.string("Lino will not prompt to save passwords on these sites."))
                        .font(.caption)
                        .foregroundStyle(theme.mutedForeground)
                }

                VStack(spacing: 0) {
                    ForEach(suppressedHosts, id: \.self) { host in
                        HStack {
                            SiteFaviconView(host: host, size: 16, cornerRadius: 4)
                            Text(host)
                                .font(.subheadline)
                            Spacer()
                            Button {
                                settings.allowPasswordSavePrompts(for: host)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("Allow save prompts on this site"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)

                        if host != suppressedHosts.last {
                            Divider()
                        }
                    }
                }
                .background(Color(.controlBackgroundColor).opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.separatorColor).opacity(0.45), lineWidth: 1)
                }
            }
        }
    }

    private var vaultSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedProvider.usesBuiltInVault ? L10n.string("Saved Credentials") : L10n.string(selectedProvider.title))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        if selectedProvider.usesBuiltInVault, isUnlocked {
                            Text(visibleEntries.count == 1 ? L10n.string("1 item") : L10n.format("%lld items", visibleEntries.count))
                                .font(.caption)
                                .foregroundStyle(theme.mutedForeground)
                        }
                    }

                    Spacer()

                    if selectedProvider.usesBuiltInVault, isUnlocked {
                        LinoButton(label: "Add", variant: .secondary, size: .sm) {
                            editorMode = .add(defaultContainerID: activeContainerIDForWrite)
                        }

                        Menu {
                            Button(L10n.string("Import from CSV...")) {
                                importCSV()
                            }
                            Button(L10n.string("Export to CSV...")) {
                                exportCSV()
                            }
                            .disabled(visibleEntries.isEmpty)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.foreground)
                                .frame(width: 28, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(theme.mutedBackground.opacity(0.8))
                                )
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(L10n.string("Import / Export"))

                        LinoButton(label: "Lock", variant: .secondary, size: .sm) {
                            lockVault()
                        }
                    }
                }

                if !selectedProvider.usesBuiltInVault {
                    emptyState(message: L10n.format("%@ integration coming soon.", L10n.string(selectedProvider.title)))
                } else if containers.isEmpty {
                    emptyState(message: L10n.string("Create a space to start storing passwords."))
                } else if isUnlocked {
                    HStack(spacing: 10) {
                        LinoInput(
                            text: $searchText,
                            placeholder: "Search saved passwords",
                            size: .sm,
                            leadingIcon: "magnifyingglass"
                        )

                        Picker("", selection: $spaceFilter) {
                            Text(L10n.string("All Spaces")).tag(PasswordSpaceFilter.all)
                            Divider()
                            ForEach(containers) { item in
                                Text(containerLabel(for: item)).tag(PasswordSpaceFilter.space(item.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }

                    if filteredEntries.isEmpty {
                        emptyState(message: searchText
                            .isEmpty ? L10n.string("No saved passwords yet.") : L10n.string("No saved passwords match that search."))
                    } else {
                        passwordsTable
                    }
                } else {
                    lockedVaultState
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var lockedVaultState: some View {
        VStack(spacing: 12) {
            Image(systemName: passwordManager.canUseBiometricAuthentication() ? "touchid" : "lock")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(theme.foreground.opacity(0.32))

            VStack(spacing: 4) {
                Text("Passwords Are Locked")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Text("Authenticate to view saved passwords.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
            }

            LinoButton(
                label: isAuthenticating ? L10n.string("Unlocking...") : L10n.string("Unlock Passwords"),
                variant: .secondary,
                size: .sm,
                isDisabled: isAuthenticating
            ) {
                unlockVault()
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
    }

    private var passwordsTable: some View {
        VStack(spacing: 0) {
            passwordTableHeader

            Divider()
                .overlay(Color(.separatorColor).opacity(0.45))

            if filteredEntries.count > 8 {
                ScrollView(.vertical) {
                    passwordTableRows
                }
                .frame(maxHeight: 420)
            } else {
                passwordTableRows
            }
        }
        .background(Color(.controlBackgroundColor).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(.separatorColor).opacity(0.45), lineWidth: 1)
        }
    }

    private var passwordTableRows: some View {
        LazyVStack(spacing: 0) {
            ForEach(filteredEntries, id: \.id) { entry in
                passwordTableRow(entry)

                if entry.id != filteredEntries.last?.id {
                    Divider()
                        .overlay(Color(.separatorColor).opacity(0.35))
                        .padding(.leading, 44)
                }
            }
        }
    }

    private var tableHorizontalInset: CGFloat {
        14
    }

    private var passwordTableHeader: some View {
        HStack(spacing: 12) {
            tableHeaderCell(L10n.string("Site"), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            tableHeaderCell(L10n.string("Username"), alignment: .leading)
                .frame(width: 190, alignment: .leading)
            tableHeaderCell(L10n.string("Password"), alignment: .leading)
                .frame(width: 170, alignment: .leading)
            tableHeaderCell("", alignment: .trailing)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, tableHorizontalInset)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.025))
    }

    private func passwordTableRow(_ entry: SavedPasswordSummary) -> some View {
        let isHovered = hoveredEntryID == entry.id

        return HStack(spacing: 12) {
            HStack(spacing: 10) {
                SiteFaviconView(host: entry.host, size: 22, cornerRadius: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.host)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)
                    if let subtitle = siteSubtitle(for: entry) {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Text(entry.displayUsername)
                    .font(.system(size: 12.5))
                    .foregroundStyle(entry.username.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                copyActionButton(help: L10n.string("Copy username")) {
                    passwordManager.copyToPasteboard(entry.username)
                }
                .opacity(isHovered ? 1 : 0.65)
            }
            .frame(width: 190, alignment: .leading)

            HStack(spacing: 4) {
                Text(revealedPasswordIDs[entry.id] ?? "••••••••")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                Button {
                    toggleReveal(entry)
                } label: {
                    Image(systemName: revealedPasswordIDs[entry.id] == nil ? "eye" : "eye.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(revealedPasswordIDs[entry.id] == nil ? L10n.string("Reveal password") : L10n.string("Hide password"))
                .opacity(isHovered || revealedPasswordIDs[entry.id] != nil ? 1 : 0.65)

                copyActionButton(help: L10n.string("Copy password")) {
                    copyPassword(entry)
                }
                .opacity(isHovered ? 1 : 0.65)
            }
            .frame(width: 170, alignment: .leading)

            HStack(spacing: 4) {
                Button {
                    editEntry(entry)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("Edit Password"))

                Button(role: .destructive) {
                    pendingDelete = entry
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("Delete saved password"))
            }
            .frame(width: 56, alignment: .trailing)
            .opacity(isHovered ? 1 : 0.55)
        }
        .padding(.horizontal, tableHorizontalInset)
        .padding(.vertical, 10)
        .background(isHovered ? Color.primary.opacity(0.035) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredEntryID = hovering ? entry.id : (hoveredEntryID == entry.id ? nil : hoveredEntryID)
        }
    }

    private func siteSubtitle(for entry: SavedPasswordSummary) -> String? {
        if spaceFilter == .all,
           let containerID = entry.containerID,
           let container = containers.first(where: { $0.id == containerID })
        {
            return "\(container.emoji) \(container.name)"
        }
        return entry.origin
    }

    private func tableHeaderCell(_ title: String, alignment: Alignment) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func copyActionButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LinoIcons(
                icon: .copy,
                size: .custom(13),
                color: .secondary
            )
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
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
