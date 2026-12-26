import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ExtensionsHubSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var dialogManager: DialogManager
    @EnvironmentObject private var toastManager: ToastManager
    @AppStorage(SettingsContentView.selectedExtensionsSubtabDefaultsKey)
    private var subtabRawValue: String = ExtensionsSettingsSubtab.extensions.rawValue
    @Query(sort: \TabContainer.createdAt, order: .forward) private var rawContainers: [TabContainer]
    @ObservedObject private var settings = SettingsStore.shared
    @State private var selectedSpaceID: UUID?

    private var containers: [TabContainer] {
        settings.sortedContainers(rawContainers)
    }

    private var selectedSubtab: ExtensionsSettingsSubtab {
        ExtensionsSettingsSubtab(rawValue: subtabRawValue) ?? .extensions
    }

    private var activeSpace: TabContainer? {
        if let selectedSpaceID, let match = containers.first(where: { $0.id == selectedSpaceID }) {
            return match
        }
        return containers.first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left rail matching SpacesSettingsView
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(containers) { container in
                        let isSelected = selectedSubtab == .extensions && activeSpace?.id == container.id
                        ExtensionsRailItem(
                            emoji: container.emoji,
                            systemImage: nil,
                            title: container.name,
                            isSelected: isSelected
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                selectedSpaceID = container.id
                                subtabRawValue = ExtensionsSettingsSubtab.extensions.rawValue
                            }
                        }
                    }

                    Rectangle()
                        .fill(theme.foreground.opacity(0.07))
                        .frame(height: 1)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)

                    ExtensionsRailItem(
                        emoji: nil,
                        systemImage: "doc.text",
                        title: L10n.string("Userscripts"),
                        isSelected: selectedSubtab == .userscripts
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) {
                            subtabRawValue = ExtensionsSettingsSubtab.userscripts.rawValue
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 174)

            Rectangle()
                .fill(theme.foreground.opacity(0.07))
                .frame(width: 1)

            // Right detail pane
            Group {
                switch selectedSubtab {
                case .extensions:
                    WebExtensionsSpaceDetailView(container: activeSpace)
                case .userscripts:
                    UserscriptsSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onAppear {
            if selectedSpaceID == nil {
                selectedSpaceID = containers.first?.id
            }
        }
    }
}

private struct ExtensionsRailItem: View {
    let emoji: String?
    let systemImage: String?
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let emoji {
                    Text(emoji)
                        .font(.system(size: 14))
                        .frame(width: 16, height: 16)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                        .frame(width: 16, height: 16)
                }

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.invertedSolidWindowBackgroundColor.opacity(0.10)
                            : (isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.05) : Color.clear)
                    )
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Per-Space Extensions Detail Pane

private struct WebExtensionsSpaceDetailView: View {
    let container: TabContainer?

    @Environment(\.theme) private var theme
    @EnvironmentObject private var dialogManager: DialogManager
    @EnvironmentObject private var toastManager: ToastManager
    @ObservedObject private var store = WebExtensionStore.shared

    @State private var expandedShortcutsExtID: UUID?
    @State private var loadedCommands: [String: [WebExtensionCommandItem]] = [:]
    @State private var recordingTarget: RecordingShortcutTarget?

    private struct WebExtensionCommandItem: Identifiable, Equatable {
        let id: String
        let title: String
        let shortcut: WebExtensionCommandShortcut
    }

    private struct RecordingShortcutTarget: Equatable {
        let extensionID: UUID
        let commandID: String
    }

    private var isSupportedOS: Bool {
        if #available(macOS 15.4, *) {
            return true
        }
        return false
    }

    private var spaceExtensions: [WebExtensionRecord] {
        guard let spaceID = container?.id else { return [] }
        _ = store.versionToken
        return store.extensions(for: spaceID)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !isSupportedOS {
                    SettingsCard(
                        header: "macOS 15.4 Required",
                        description: "Web Extensions require macOS 15.4 or later."
                    ) {
                        Text(L10n.string("Upgrade macOS to 15.4+ to load Chrome, Firefox, and Safari WebExtensions in Lino."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.mutedForeground)
                    }
                }

                if let container {
                    SettingsCard(showDivider: false) {
                        HStack(alignment: .center, spacing: 12) {
                            Text(L10n.string("Installed Extensions"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(theme.foreground)

                            Spacer()

                            LinoButton(
                                label: "Add Extension",
                                variant: .secondary,
                                size: .sm,
                                isDisabled: !isSupportedOS,
                                leadingIcon: "plus",
                                height: 30
                            ) {
                                presentAddExtensionDialog(for: container)
                            }
                        }
                        .frame(height: 30)

                        if spaceExtensions.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "puzzlepiece.extension")
                                    .font(.system(size: 26, weight: .regular))
                                    .foregroundStyle(theme.foreground.opacity(0.32))

                                VStack(spacing: 4) {
                                    Text(L10n.string("No extensions installed yet."))
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(theme.foreground)
                                    Text(L10n.string("Add extensions from a store link, installed browser, or local file."))
                                        .font(.system(size: 12))
                                        .foregroundStyle(theme.mutedForeground)
                                        .multilineTextAlignment(.center)
                                }

                                LinoButton(
                                    label: "Add Extension",
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: !isSupportedOS,
                                    leadingIcon: "plus",
                                    height: 30
                                ) {
                                    presentAddExtensionDialog(for: container)
                                }
                                .padding(.top, 2)
                            }
                            .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(spaceExtensions.enumerated()), id: \.element.id) { index, ext in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(theme.border.opacity(0.4))
                                            .frame(height: 0.5)
                                            .padding(.leading, 56)
                                    }
                                    extensionRow(for: ext)
                                }
                            }
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.35))
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.top, 4)
                        }
                    }
                } else {
                    Text(L10n.string("No spaces found"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 200)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onChange(of: container?.id) { _, _ in
            expandedShortcutsExtID = nil
            if #available(macOS 15.4, *) {
                stopRecording()
            }
        }
    }

    // MARK: - Dialog Flows

    private func presentAddExtensionDialog(for space: TabContainer) {
        dialogManager.show { id in
            AddExtensionModal(
                spaceID: space.id,
                spaceName: space.name,
                onCandidateReady: { candidate in
                    dialogManager.dismiss(id: id)
                    presentConfirmInstallDialog(candidate: candidate)
                },
                onPickFromBrowser: {
                    dialogManager.dismiss(id: id)
                    presentInstalledBrowserDialog(for: space)
                },
                onPickLocalFile: {
                    dialogManager.dismiss(id: id)
                    openExtensionPicker(for: space)
                },
                onDismiss: { dialogManager.dismiss(id: id) }
            )
        }
    }

    private func presentInstalledBrowserDialog(for space: TabContainer) {
        dialogManager.show { id in
            InstalledBrowserExtensionsModal(
                onSelect: { discovered in
                    dialogManager.dismiss(id: id)
                    prepareLocalCandidate(from: discovered.sourceURL, for: space)
                },
                onDismiss: { dialogManager.dismiss(id: id) }
            )
        }
    }

    private func presentConfirmInstallDialog(candidate: WebExtensionInstallCandidate) {
        dialogManager.show { id in
            ConfirmExtensionInstallModal(
                candidate: candidate,
                onInstall: { allowPrivate in
                    dialogManager.dismiss(id: id)
                    do {
                        let record = try store.commitInstall(
                            candidate: candidate,
                            allowInPrivateBrowsing: allowPrivate
                        )
                        toastManager.show(L10n.format("Installed %@ (disabled)", record.name))
                    } catch {
                        toastManager.show(error.localizedDescription)
                    }
                },
                onCancel: {
                    store.discardCandidate(candidate)
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func openExtensionPicker(for space: TabContainer) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = L10n.string("Select a Chrome (.crx), Firefox (.xpi), Safari (.appex / .app), .zip package, or unpacked WebExtension folder")
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        prepareLocalCandidate(from: selectedURL, for: space)
    }

    private func prepareLocalCandidate(from selectedURL: URL, for space: TabContainer) {
        do {
            let candidate = try store.prepareInstallCandidate(from: selectedURL, spaceID: space.id)
            presentConfirmInstallDialog(candidate: candidate)
        } catch {
            toastManager.show(error.localizedDescription)
        }
    }

    // MARK: - Extension Row & Shortcuts

    @ViewBuilder
    private func extensionRow(for ext: WebExtensionRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ExtensionListRowView(
                ext: ext,
                hasPopup: store.hasPopup(for: ext),
                hasOptionsPage: store.hasOptionsPage(for: ext),
                onToggleEnabled: { enabled in
                    store.setEnabled(enabled, for: ext.id, in: ext.spaceID)
                    if !enabled && expandedShortcutsExtID == ext.id {
                        expandedShortcutsExtID = nil
                    }
                },
                onTogglePrivate: { allow in
                    store.setAllowInPrivateBrowsing(allow, for: ext.id, in: ext.spaceID)
                },
                onOpenPopup: {
                    if #available(macOS 15.4, *) {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openPopup(for: ext)
                        }
                    }
                },
                onOpenOptions: {
                    if #available(macOS 15.4, *) {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openOptionsPage(for: ext)
                        }
                    }
                },
                onToggleShortcuts: {
                    if #available(macOS 15.4, *) {
                        toggleShortcutsPanel(for: ext)
                    }
                },
                onDelete: {
                    dialogManager.confirm(
                        title: L10n.format("Delete \"%@\"?", ext.name),
                        message: L10n.format("This removes \"%@\" from this Space.", ext.name),
                        confirmLabel: L10n.string("Delete"),
                        variant: .destructive
                    ) {
                        store.deleteExtension(ext.id, in: ext.spaceID)
                        toastManager.show(L10n.format("Deleted %@", ext.name))
                    }
                }
            )

            if ext.isEnabled, expandedShortcutsExtID == ext.id, #available(macOS 15.4, *) {
                shortcutsEditorPanel(for: ext)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
    }

    @available(macOS 15.4, *)
    @ViewBuilder
    private func shortcutsEditorPanel(for ext: WebExtensionRecord) -> some View {
        let items = loadedCommands[ext.id.uuidString] ?? []
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                Text(L10n.string("This extension declares no keyboard shortcuts."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
            } else {
                ForEach(items) { cmd in
                    let isRecording = recordingTarget == RecordingShortcutTarget(extensionID: ext.id, commandID: cmd.id)
                    HStack(spacing: 8) {
                        Text(cmd.title)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.foreground)
                            .lineLimit(1)
                        Spacer()

                        Button {
                            if isRecording {
                                stopRecording()
                            } else {
                                recordingTarget = RecordingShortcutTarget(extensionID: ext.id, commandID: cmd.id)
                                WebExtensionManager.shared.isRecordingShortcut = true
                            }
                        } label: {
                            Text(isRecording ? L10n.string("Press shortcut...") : cmd.shortcut.displayString)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(isRecording ? .white : theme.foreground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isRecording ? theme.accent : theme.mutedBackground.opacity(0.65))
                                )
                        }
                        .buttonStyle(.plain)

                        if cmd.shortcut.activationKey != nil {
                            Button {
                                WebExtensionManager.shared.updateCommandShortcut(
                                    for: ext,
                                    commandID: cmd.id,
                                    activationKey: nil,
                                    modifierFlags: []
                                )
                                reloadCommands(for: ext)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.mutedForeground)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("Clear Shortcut"))
                        }
                    }
                    .background {
                        if isRecording {
                            KeyCaptureView(onKeyDownResult: { event in
                                handleRecordedKey(event, for: ext, commandID: cmd.id)
                            })
                            .frame(width: 0, height: 0)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(theme.background.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @available(macOS 15.4, *)
    private func toggleShortcutsPanel(for ext: WebExtensionRecord) {
        if expandedShortcutsExtID == ext.id {
            stopRecording()
            expandedShortcutsExtID = nil
        } else {
            stopRecording()
            expandedShortcutsExtID = ext.id
            reloadCommands(for: ext)
        }
    }

    @available(macOS 15.4, *)
    private func reloadCommands(for ext: WebExtensionRecord) {
        Task { @MainActor in
            let cmds = await WebExtensionManager.shared.commands(for: ext)
            loadedCommands[ext.id.uuidString] = cmds.map {
                WebExtensionCommandItem(id: $0.id, title: $0.title, shortcut: $0.shortcut)
            }
        }
    }

    @available(macOS 15.4, *)
    private func stopRecording() {
        recordingTarget = nil
        WebExtensionManager.shared.isRecordingShortcut = false
    }

    @available(macOS 15.4, *)
    private func handleRecordedKey(_ event: NSEvent, for ext: WebExtensionRecord, commandID: String) -> NSEvent? {
        if event.keyCode == 53 {
            stopRecording()
            return nil
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !mods.isEmpty,
              let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
              chars.count == 1
        else {
            return nil
        }
        WebExtensionManager.shared.updateCommandShortcut(
            for: ext,
            commandID: commandID,
            activationKey: chars.lowercased(),
            modifierFlags: mods
        )
        stopRecording()
        reloadCommands(for: ext)
        return nil
    }
}

// MARK: - Lino-Native Add Extension Modal

private struct AddExtensionModal: View {
    let spaceID: UUID
    let spaceName: String
    let onCandidateReady: (WebExtensionInstallCandidate) -> Void
    let onPickFromBrowser: () -> Void
    let onPickLocalFile: () -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @State private var urlInput = ""
    @State private var isImporting = false
    @State private var errorMessage: String?

    private var trimmedURL: String {
        urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        LinoDialogCard(width: 440, height: 368) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 38, alignment: .leading)

                Text(L10n.string("Add Extension"))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.format("Install a browser extension for %@", spaceName))
                        .font(.system(size: 13))
                        .foregroundStyle(theme.mutedForeground)

                    LinoInput(
                        text: $urlInput,
                        placeholder: L10n.string("Chrome / Firefox store link or extension ID"),
                        size: .md,
                        isDisabled: isImporting,
                        leadingIcon: "link",
                        onSubmit: importFromURL
                    )

                    if let errorMessage, !errorMessage.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                            Text(errorMessage)
                                .font(.system(size: 11))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(theme.destructive)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                            Text(L10n.string("Extensions are isolated per Space and start disabled after installation."))
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(theme.mutedForeground)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        ModalOptionRow(
                            icon: "square.and.arrow.down.on.square",
                            title: "From Installed Browsers",
                            trailingHint: "Chrome · Firefox · Safari",
                            isDisabled: isImporting,
                            action: onPickFromBrowser
                        )

                        ModalOptionRow(
                            icon: "folder",
                            title: "Import Local File",
                            trailingHint: ".crx · .xpi · .appex",
                            isDisabled: isImporting,
                            action: onPickLocalFile
                        )
                    }
                    .padding(.top, 10)
                }

                Spacer(minLength: 0)

                HStack {
                    LinoButton(
                        label: "Cancel",
                        variant: .secondary,
                        isDisabled: isImporting,
                        keyboardShortcut: "esc",
                        action: onDismiss
                    )
                    Spacer()
                    LinoButton(
                        label: "Install",
                        variant: .default,
                        isDisabled: trimmedURL.isEmpty || isImporting,
                        isLoading: isImporting,
                        keyboardShortcut: "return",
                        action: importFromURL
                    )
                }
            }
        }
    }

    private func importFromURL() {
        guard !trimmedURL.isEmpty, !isImporting else { return }
        errorMessage = nil
        isImporting = true
        let input = trimmedURL

        Task {
            do {
                let candidate = try await WebExtensionStore.shared.prepareInstallCandidate(
                    fromRemoteInput: input,
                    spaceID: spaceID
                )
                await MainActor.run {
                    isImporting = false
                    onCandidateReady(candidate)
                }
            } catch {
                await MainActor.run {
                    isImporting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct ModalOptionRow: View {
    let icon: String
    let title: String
    let trailingHint: String
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(isHovered ? theme.foreground : theme.mutedForeground)
                    .frame(width: 16)

                Text(LocalizedStringKey(title))
                    .font(.system(size: 13))
                    .foregroundStyle(theme.foreground)

                Spacer(minLength: 8)

                Text(trailingHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground.opacity(0.65))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(theme.mutedBackground.opacity(isHovered ? 0.85 : 0.6))
            .cornerRadius(8)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(theme.border, lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Lino-Native Install Confirmation Modal

private struct ConfirmExtensionInstallModal: View {
    let candidate: WebExtensionInstallCandidate
    let onInstall: (Bool) -> Void
    let onCancel: () -> Void

    @Environment(\.theme) private var theme
    @State private var allowInPrivate = false

    var body: some View {
        LinoDialogCard(width: 460) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 36, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Confirm Extension Installation"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text(L10n.string("Only install extensions from sources you trust. Newly installed extensions start disabled."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    detailLine(L10n.string("Name"), "\(candidate.name) (v\(candidate.version))")
                    detailLine(L10n.string("Format"), "\(candidate.sourceKind.displayName) · MV\(Int(candidate.manifestVersion))")
                    detailLine(L10n.string("Source"), candidate.sourceDisplay)
                    if !candidate.permissions.isEmpty {
                        detailLine(L10n.string("Permissions"), candidate.permissions.joined(separator: ", "))
                    }
                    if !candidate.hostPatterns.isEmpty {
                        detailLine(L10n.string("Hosts"), candidate.hostPatterns.prefix(4).joined(separator: ", "))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.mutedBackground.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Toggle(L10n.string("Allow in Private Browsing"), isOn: $allowInPrivate)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(theme.accent)

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: onCancel)
                    Spacer()
                    LinoButton(label: "Install", variant: .default, keyboardShortcut: "return") {
                        onInstall(allowInPrivate)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(label):")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 72, alignment: .trailing)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(theme.foreground)
                .textSelection(.enabled)
                .lineLimit(3)
        }
    }
}

// MARK: - Lino-Native Installed Browser Extensions Picker Modal

private struct InstalledBrowserExtensionsModal: View {
    let onSelect: (DiscoveredBrowserExtension) -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @State private var items: [DiscoveredBrowserExtension] = []
    @State private var isLoading = true
    @State private var filterKind: WebExtensionSourceKind? = nil

    private var filteredItems: [DiscoveredBrowserExtension] {
        guard let filterKind else { return items }
        return items.filter { $0.sourceKind == filterKind }
    }

    private var availableKinds: [WebExtensionSourceKind] {
        let order: [WebExtensionSourceKind] = [.chrome, .firefox, .safari]
        return order.filter { kind in items.contains(where: { $0.sourceKind == kind }) }
    }

    var body: some View {
        LinoDialogCard(width: 500) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("Import from Installed Browsers"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(L10n.string("Select an extension already installed in Chrome, Firefox, or Safari on this Mac."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                }

                if availableKinds.count > 1 {
                    HStack(spacing: 6) {
                        filterChip(label: L10n.string("All"), selected: filterKind == nil) {
                            filterKind = nil
                        }
                        ForEach(availableKinds, id: \.self) { kind in
                            filterChip(label: kind.displayName, selected: filterKind == kind) {
                                filterKind = kind
                            }
                        }
                    }
                }

                Group {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.string("Scanning Chrome, Firefox, and Safari extensions..."))
                                .font(.system(size: 12))
                                .foregroundStyle(theme.mutedForeground)
                        }
                        .frame(maxWidth: .infinity, minHeight: 170)
                    } else if filteredItems.isEmpty {
                        Text(L10n.string("No installed Chrome, Firefox, or Safari extensions were found on this Mac."))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                            .frame(maxWidth: .infinity, minHeight: 170)
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(theme.border.opacity(0.4))
                                            .frame(height: 0.5)
                                            .padding(.leading, 12)
                                    }
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(item.name)
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundStyle(theme.foreground)
                                                    .lineLimit(1)
                                                Text(item.browserName)
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundStyle(theme.mutedForeground)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                            .fill(theme.mutedBackground.opacity(0.7))
                                                    )
                                                Text("v\(item.version)")
                                                    .font(.system(size: 11))
                                                    .monospacedDigit()
                                                    .foregroundStyle(theme.mutedForeground)
                                            }
                                            if let desc = item.descriptionText, !desc.isEmpty {
                                                Text(desc)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(theme.mutedForeground)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        LinoButton(
                                            label: "Import",
                                            variant: .secondary,
                                            size: .sm,
                                            height: 26
                                        ) {
                                            onSelect(item)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                }
                            }
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.4))
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .frame(minHeight: 180, maxHeight: 290)
                    }
                }

                HStack {
                    LinoButton(label: "Close", variant: .secondary, keyboardShortcut: "esc", action: onDismiss)
                    Spacer()
                }
            }
        }
        .task {
            let discovered = await Task.detached(priority: .userInitiated) {
                WebExtensionStore.discoverInstalledBrowserExtensions()
            }.value
            items = discovered
            isLoading = false
        }
    }

    private func filterChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : theme.foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? theme.accent : theme.mutedBackground.opacity(0.55))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Clean Extension List Row

private struct ExtensionListRowView: View {
    let ext: WebExtensionRecord
    let hasPopup: Bool
    let hasOptionsPage: Bool
    let onToggleEnabled: (Bool) -> Void
    let onTogglePrivate: (Bool) -> Void
    let onOpenPopup: () -> Void
    let onOpenOptions: () -> Void
    let onToggleShortcuts: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var isRowHovered = false
    @State private var isMenuPresented = false

    private var iconImage: NSImage? {
        WebExtensionStore.shared.iconImage(for: ext)
    }

    private var cleanDescription: String? {
        guard let desc = ext.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !desc.isEmpty,
              !desc.hasPrefix("__MSG_")
        else { return nil }
        return desc
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            extensionIcon

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ext.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)

                    Text("v\(ext.version)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedForeground.opacity(0.75))

                    if ext.isAllowedInPrivateBrowsing {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(theme.mutedForeground.opacity(0.75))
                            .help(L10n.string("Allowed in Private Browsing"))
                    }
                }

                if ext.isEnabled, #available(macOS 15.4, *) {
                    ExtensionLoadErrorBanner(extensionID: ext.id)
                }

                if let desc = cleanDescription {
                    Text(desc)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                SettingsInlineIconButton(
                    systemName: "ellipsis",
                    helpText: "More Actions"
                ) {
                    isMenuPresented.toggle()
                }
                .opacity(isRowHovered || isMenuPresented ? 1 : 0.55)
                .popover(isPresented: $isMenuPresented, arrowEdge: .bottom) {
                    ExtensionRowActionsPopover(
                        isEnabled: ext.isEnabled,
                        hasPopup: hasPopup,
                        hasOptionsPage: hasOptionsPage,
                        allowInPrivate: ext.isAllowedInPrivateBrowsing,
                        onOpenPopup: {
                            isMenuPresented = false
                            onOpenPopup()
                        },
                        onOpenOptions: {
                            isMenuPresented = false
                            onOpenOptions()
                        },
                        onToggleShortcuts: {
                            isMenuPresented = false
                            onToggleShortcuts()
                        },
                        onTogglePrivate: {
                            isMenuPresented = false
                            onTogglePrivate(!ext.isAllowedInPrivateBrowsing)
                        },
                        onDelete: {
                            isMenuPresented = false
                            onDelete()
                        }
                    )
                    .environment(\.locale, LocalizationManager.shared.locale)
                    .withTheme()
                }

                Toggle("", isOn: Binding(
                    get: { ext.isEnabled },
                    set: onToggleEnabled
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isRowHovered ? theme.foreground.opacity(0.03) : Color.clear)
        .contentShape(Rectangle())
        .onHover { isRowHovered = $0 }
    }

    @ViewBuilder
    private var extensionIcon: some View {
        if let iconImage {
            Image(nsImage: iconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(
                            theme.colorScheme == .dark
                                ? Color.white.opacity(0.10)
                                : Color.black.opacity(0.08),
                            lineWidth: 0.5
                        )
                )
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.accent)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.accent.opacity(theme.colorScheme == .dark ? 0.18 : 0.12))
                )
        }
    }
}

private struct ExtensionRowActionsPopover: View {
    let isEnabled: Bool
    let hasPopup: Bool
    let hasOptionsPage: Bool
    let allowInPrivate: Bool
    let onOpenPopup: () -> Void
    let onOpenOptions: () -> Void
    let onToggleShortcuts: () -> Void
    let onTogglePrivate: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var hoveredID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isEnabled {
                if hasPopup {
                    actionRow(id: "popup", title: "Open Popup", icon: "macwindow", action: onOpenPopup)
                }
                if hasOptionsPage {
                    actionRow(id: "options", title: "Extension Options", icon: "slider.horizontal.3", action: onOpenOptions)
                }
                actionRow(id: "shortcuts", title: "Customize Shortcuts", icon: "keyboard", action: onToggleShortcuts)

                divider
            }

            actionRow(
                id: "private",
                title: "Allow in Private Browsing",
                icon: "eye.slash",
                trailingCheck: allowInPrivate,
                action: onTogglePrivate
            )

            divider

            actionRow(
                id: "delete",
                title: "Delete Extension",
                icon: "trash",
                isDestructive: true,
                action: onDelete
            )
        }
        .padding(6)
        .frame(minWidth: 204)
    }

    private var divider: some View {
        Rectangle()
            .fill(theme.foreground.opacity(0.08))
            .frame(height: 1)
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func actionRow(
        id: String,
        title: String,
        icon: String,
        trailingCheck: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredID == id
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(
                        isDestructive
                            ? theme.destructive
                            : (isHovered ? theme.foreground : theme.mutedForeground)
                    )
                    .frame(width: 16)

                Text(LocalizedStringKey(title))
                    .font(.system(size: 12.5))
                    .foregroundStyle(isDestructive ? theme.destructive : theme.foreground)

                Spacer(minLength: 10)

                if trailingCheck {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isHovered
                            ? (isDestructive
                                ? theme.destructive.opacity(0.10)
                                : theme.invertedSolidWindowBackgroundColor.opacity(0.08))
                            : .clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredID = $0 ? id : (hoveredID == id ? nil : hoveredID) }
    }
}

@available(macOS 15.4, *)
private struct ExtensionLoadErrorBanner: View {
    let extensionID: UUID
    @Environment(\.theme) private var theme
    @ObservedObject private var manager = WebExtensionManager.shared

    var body: some View {
        if let loadError = manager.loadErrorsByID[extensionID], !loadError.isEmpty {
            Text(loadError)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.destructive)
                .lineLimit(2)
        }
    }
}
