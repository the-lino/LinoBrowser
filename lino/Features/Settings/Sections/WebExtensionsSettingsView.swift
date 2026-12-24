import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct WebExtensionsSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) private var containers: [TabContainer]
    @ObservedObject private var store = WebExtensionStore.shared

    @State private var selectedSpaceID: UUID?
    @State private var pendingCandidate: WebExtensionInstallCandidate?
    @State private var pendingAllowInPrivate = false
    @State private var pendingDeleteExtension: WebExtensionRecord?
    @State private var expandedShortcutsExtID: UUID?
    @State private var loadedCommands: [String: [WebExtensionCommandItem]] = [:]
    @State private var recordingTarget: RecordingShortcutTarget?
    @State private var errorMessage: String?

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

    private var activeSpace: TabContainer? {
        if let selectedSpaceID, let match = containers.first(where: { $0.id == selectedSpaceID }) {
            return match
        }
        return containers.first
    }

    private var spaceExtensions: [WebExtensionRecord] {
        guard let spaceID = activeSpace?.id else { return [] }
        _ = store.versionToken
        return store.extensions(for: spaceID)
    }

    var body: some View {
        SettingsSection {
            if !isSupportedOS {
                SettingsCard(
                    header: "macOS 15.4 Required",
                    description: "Safari Web Extensions via WKWebExtension require macOS 15.4 or later."
                ) {
                    Text("Upgrade macOS to 15.4+ to load Safari / WebExtensions in Lino.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                }
            }

            SettingsCard(
                header: "Workspace",
                description: "Load unpacked Safari / WebExtension folders (containing manifest.json) or .appex bundles per Space. Newly installed extensions start disabled."
            ) {
                if containers.isEmpty {
                    Text("No Spaces available.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                } else {
                    SettingsRow(title: "Space", subtitle: "Manage extensions for the selected Space.") {
                        Picker("", selection: spaceSelectionBinding) {
                            ForEach(containers) { container in
                                Text("\(container.emoji) \(container.name)")
                                    .tag(container.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                HStack(spacing: 10) {
                    LinoButton(
                        label: "Import Extension Folder / .appex...",
                        variant: .secondary,
                        size: .sm,
                        isDisabled: activeSpace == nil || !isSupportedOS,
                        leadingIcon: "puzzlepiece.extension"
                    ) {
                        openExtensionPicker()
                    }
                }

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }

            SettingsCard(
                header: "Installed Extensions",
                description: "Powered by WebKit WKWebExtension. Reload matching tabs after toggling an extension.",
                showDivider: false
            ) {
                if spaceExtensions.isEmpty {
                    Text("No extensions installed in this Space yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.vertical, 8)
                } else {
                    ForEach(spaceExtensions) { ext in
                        extensionRow(for: ext)
                    }
                }
            }
        }
        .onAppear {
            if selectedSpaceID == nil {
                selectedSpaceID = containers.first?.id
            }
        }
        .sheet(item: $pendingCandidate) { candidate in
            installConfirmationSheet(candidate: candidate)
        }
        .alert(
            "Delete Extension?",
            isPresented: Binding(
                get: { pendingDeleteExtension != nil },
                set: { if !$0 { pendingDeleteExtension = nil } }
            ),
            presenting: pendingDeleteExtension
        ) { ext in
            Button("Cancel", role: .cancel) {
                pendingDeleteExtension = nil
            }
            Button("Delete", role: .destructive) {
                store.deleteExtension(ext.id, in: ext.spaceID)
                toastManager.show("Deleted \(ext.name)")
                pendingDeleteExtension = nil
            }
        } message: { ext in
            Text("This removes \"\(ext.name)\" from this Space.")
        }
    }

    private var spaceSelectionBinding: Binding<UUID> {
        Binding(
            get: { activeSpace?.id ?? UUID() },
            set: { selectedSpaceID = $0 }
        )
    }

    @ViewBuilder
    private func extensionRow(for ext: WebExtensionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(ext.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Text("v\(ext.version) · MV\(Int(ext.manifestVersion))")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.mutedForeground)
                    }

                    if let desc = ext.descriptionText, !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(1)
                    } else if !ext.hostPatterns.isEmpty {
                        Text(ext.hostPatterns.prefix(3).joined(separator: ", "))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                if ext.isEnabled, #available(macOS 15.4, *) {
                    SettingsInlineIconButton(
                        systemName: "keyboard",
                        helpText: "Customize Shortcuts"
                    ) {
                        toggleShortcutsPanel(for: ext)
                    }

                    SettingsInlineIconButton(
                        systemName: "macwindow",
                        helpText: "Open Popup"
                    ) {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openPopup(for: ext)
                        }
                    }

                    SettingsInlineIconButton(
                        systemName: "slider.horizontal.3",
                        helpText: "Extension Options"
                    ) {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openOptionsPage(for: ext)
                        }
                    }
                }

                HStack(spacing: 4) {
                    Text("Private")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                    Toggle("", isOn: Binding(
                        get: { ext.isAllowedInPrivateBrowsing },
                        set: { allow in
                            store.setAllowInPrivateBrowsing(allow, for: ext.id, in: ext.spaceID)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(theme.accent)
                }
                .help("Allow this extension in Private Browsing")

                Toggle("", isOn: Binding(
                    get: { ext.isEnabled },
                    set: { enabled in
                        store.setEnabled(enabled, for: ext.id, in: ext.spaceID)
                        if !enabled && expandedShortcutsExtID == ext.id {
                            expandedShortcutsExtID = nil
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)

                SettingsInlineIconButton(
                    systemName: "trash",
                    helpText: "Delete Extension",
                    tint: .red
                ) {
                    pendingDeleteExtension = ext
                }
            }

            if ext.isEnabled, expandedShortcutsExtID == ext.id, #available(macOS 15.4, *) {
                shortcutsEditorPanel(for: ext)
            }
        }
        .padding(.vertical, 4)
    }

    @available(macOS 15.4, *)
    @ViewBuilder
    private func shortcutsEditorPanel(for ext: WebExtensionRecord) -> some View {
        let items = loadedCommands[ext.id.uuidString] ?? []
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                Text("This extension declares no keyboard shortcuts.")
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
                            Text(isRecording ? "Press shortcut..." : cmd.shortcut.displayString)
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
                            .help("Clear Shortcut")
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
        .background(theme.mutedBackground.opacity(0.28))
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
        // Escape cancels recording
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

    private func installConfirmationSheet(candidate: WebExtensionInstallCandidate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Confirm Extension Installation")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.foreground)

            VStack(alignment: .leading, spacing: 6) {
                detailLine("Name", "\(candidate.name) (v\(candidate.version))")
                detailLine("Manifest", "MV\(Int(candidate.manifestVersion))")
                detailLine("Source", candidate.sourceURL.path)
                if !candidate.permissions.isEmpty {
                    detailLine("Permissions", candidate.permissions.joined(separator: ", "))
                }
                if !candidate.hostPatterns.isEmpty {
                    detailLine("Hosts", candidate.hostPatterns.prefix(4).joined(separator: ", "))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.mutedBackground.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Toggle("Allow in Private Browsing", isOn: $pendingAllowInPrivate)
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)

            Text("Only install extensions from sources you trust. The extension will be installed disabled by default.")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedForeground)

            HStack {
                Spacer()
                Button("Cancel") {
                    pendingCandidate = nil
                }
                Button("Install (Disabled)") {
                    commitInstall(candidate)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(label):")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 78, alignment: .trailing)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(theme.foreground)
                .textSelection(.enabled)
                .lineLimit(3)
        }
    }

    private func openExtensionPicker() {
        guard let spaceID = activeSpace?.id else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Select an unpacked WebExtension folder (containing manifest.json) or Safari .appex bundle"
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            errorMessage = nil
            pendingAllowInPrivate = false
            pendingCandidate = try store.prepareInstallCandidate(from: selectedURL, spaceID: spaceID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitInstall(_ candidate: WebExtensionInstallCandidate) {
        let allowPrivate = pendingAllowInPrivate
        pendingCandidate = nil
        do {
            errorMessage = nil
            let record = try store.commitInstall(candidate: candidate, allowInPrivateBrowsing: allowPrivate)
            toastManager.show("Installed \(record.name) (disabled)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
