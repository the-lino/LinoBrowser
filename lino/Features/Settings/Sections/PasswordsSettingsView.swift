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
                Text(L10n.format("%@ is not yet integrated.", L10n.string(selectedProvider.title)))
                    .font(.caption)
                    .foregroundStyle(theme.mutedForeground)
            }
        }
    }

    private var passkeysSection: some View {
        SettingsCard(header: "Passkeys") {
            if visiblePasskeys.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "person.badge.key")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.foreground.opacity(0.35))

                    Text(L10n.string("No local passkeys saved in this Space yet."))
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visiblePasskeys.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.border.opacity(0.4))
                                .frame(height: 0.5)
                                .padding(.leading, 44)
                        }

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
                                helpText: "Delete passkey"
                            ) {
                                pendingDeletePasskey = item
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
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

    private var suppressedHostsSection: some View {
        SettingsCard(header: "Never Save Sites") {
            VStack(spacing: 0) {
                ForEach(Array(suppressedHosts.enumerated()), id: \.element) { index, host in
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
                            helpText: "Allow save prompts on this site"
                        ) {
                            settings.allowPasswordSavePrompts(for: host)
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

    private var vaultSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(selectedProvider.usesBuiltInVault ? L10n.string("Saved Credentials") : L10n.string(selectedProvider.title))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        if selectedProvider.usesBuiltInVault, isUnlocked {
                            Text("\(visibleEntries.count)")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(theme.mutedForeground)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(theme.foreground.opacity(0.06))
                                )
                        }
                    }

                    Spacer()

                    if selectedProvider.usesBuiltInVault, !containers.isEmpty {
                        if !isUnlocked, containers.count > 1 {
                            spaceFilterMenu(height: 28)
                        }

                        LinoButton(
                            label: "Import CSV",
                            variant: .secondary,
                            size: .sm,
                            leadingIcon: "square.and.arrow.down",
                            height: 28
                        ) {
                            importCSV()
                        }

                        if isUnlocked {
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
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.8))
                            )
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

                if !selectedProvider.usesBuiltInVault {
                    emptyState(message: L10n.format("%@ integration coming soon.", L10n.string(selectedProvider.title)))
                } else if containers.isEmpty {
                    emptyState(message: L10n.string("Create a space to start storing passwords."))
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

            Rectangle()
                .fill(theme.border.opacity(0.45))
                .frame(height: 0.5)

            passwordTableRows
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.35))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var passwordTableRows: some View {
        let entries = filteredEntries
        return LazyVStack(spacing: 0) {
            ForEach(entries, id: \.id) { entry in
                PasswordTableRowView(
                    entry: entry,
                    subtitle: siteSubtitle(for: entry),
                    revealedPassword: revealedPasswordIDs[entry.id],
                    horizontalInset: tableHorizontalInset,
                    onCopyUsername: { passwordManager.copyToPasteboard(entry.username) },
                    onToggleReveal: { toggleReveal(entry) },
                    onCopyPassword: { copyPassword(entry) },
                    onEdit: { editEntry(entry) },
                    onDelete: { pendingDelete = entry }
                )

                if entry.id != entries.last?.id {
                    Rectangle()
                        .fill(theme.border.opacity(0.35))
                        .frame(height: 0.5)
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
                .frame(width: 164, alignment: .leading)
            tableHeaderCell("", alignment: .trailing)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, tableHorizontalInset)
        .padding(.vertical, 7)
        .background(theme.mutedBackground.opacity(0.42))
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
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(theme.foreground)

            Text(L10n.string("Import saved logins from Chrome, Safari, Bitwarden, or 1Password CSV."))
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedForeground)
                .multilineTextAlignment(.center)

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
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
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
    let horizontalInset: CGFloat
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

            HStack(spacing: 2) {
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
            .frame(width: 52, alignment: .trailing)
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
        }
        .padding(.horizontal, horizontalInset)
        .frame(height: subtitle == nil ? 40 : 46)
        .background(isHovered ? theme.foreground.opacity(0.035) : Color.clear)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private func rowIconButton<Label: View>(
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
