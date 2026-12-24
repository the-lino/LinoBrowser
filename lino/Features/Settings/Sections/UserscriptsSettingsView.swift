import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct UserscriptsSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @ObservedObject private var store = UserscriptStore.shared
    @Query(sort: \TabContainer.createdAt) private var containers: [TabContainer]

    @State private var urlInput = ""
    @State private var isImporting = false
    @State private var importError: String?
    @State private var pendingDraft: UserscriptInstallDraft?
    @State private var inspectingScript: UserscriptRecord?
    @State private var scriptPendingDeletion: UserscriptRecord?

    private var persistentSpaces: [TabContainer] {
        containers.filter { !$0.isEphemeral }
    }

    var body: some View {
        SettingsSection {
            importCard
            installedScriptsCard
        }
        .sheet(item: $pendingDraft) { draft in
            UserscriptInstallConfirmSheet(
                draft: draft,
                onCancel: { pendingDraft = nil },
                onConfirm: {
                    do {
                        let installed = try store.commitInstall(draft)
                        pendingDraft = nil
                        toastManager.show(
                            L10n.format("Installed %@ (disabled by default)", installed.metadata.name),
                            icon: .system("checkmark.circle.fill")
                        )
                    } catch {
                        importError = error.localizedDescription
                        pendingDraft = nil
                    }
                }
            )
            .withTheme()
        }
        .sheet(item: $inspectingScript) { record in
            UserscriptSourceViewerSheet(
                record: record,
                source: store.sourceCode(for: record.id) ?? ""
            )
            .withTheme()
        }
        .alert(
            L10n.string("Delete Userscript?"),
            isPresented: Binding(
                get: { scriptPendingDeletion != nil },
                set: { if !$0 { scriptPendingDeletion = nil } }
            ),
            presenting: scriptPendingDeletion
        ) { record in
            Button(L10n.string("Cancel"), role: .cancel) {
                scriptPendingDeletion = nil
            }
            Button(L10n.string("Delete"), role: .destructive) {
                store.deleteScript(id: record.id)
                scriptPendingDeletion = nil
            }
        } message: { record in
            Text(L10n.format("Deleting \"%@\" will also erase all stored data for this script across every Space.", record.metadata.name))
        }
    }

    // MARK: - Import Card

    private var importCard: some View {
        SettingsCard(
            header: "Install Userscript",
            description: "Import a local .user.js file or fetch one from an http/https URL. Newly installed scripts start disabled in all Spaces."
        ) {
            HStack(spacing: 8) {
                TextField(LocalizedStringKey("https://example.com/script.user.js"), text: $urlInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.foreground)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.mutedBackground.opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(theme.foreground.opacity(0.09), lineWidth: 1)
                    )
                    .onSubmit {
                        importFromURL()
                    }

                Button {
                    importFromURL()
                } label: {
                    HStack(spacing: 6) {
                        if isImporting {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        }
                        Text(L10n.string("Import URL"))
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.accent)
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isImporting || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    pickLocalUserscriptFile()
                } label: {
                    Text(L10n.string("Import File..."))
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.mutedBackground.opacity(0.85))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(theme.foreground.opacity(0.1), lineWidth: 1)
                        )
                        .foregroundStyle(theme.foreground)
                }
                .buttonStyle(.plain)
                .disabled(isImporting)
            }

            if let importError {
                Text(importError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Installed Scripts Card

    private var installedScriptsCard: some View {
        SettingsCard(
            header: "Installed Userscripts",
            description: "Enable or disable each script independently per Space. Script storage never leaks across Spaces, and userscripts never run in Private windows.",
            showDivider: false
        ) {
            if store.scripts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string("No userscripts installed yet."))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.foreground.opacity(0.8))
                    Text(L10n.string("Import a .user.js file or URL above to get started."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.scripts) { record in
                        scriptRow(record)
                    }
                }
            }
        }
    }

    private func scriptRow(_ record: UserscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(record.metadata.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.foreground)

                        Text("v\(record.metadata.version)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.mutedForeground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(theme.foreground.opacity(0.07)))

                        Text(record.metadata.runAt.rawValue)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(theme.mutedForeground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(theme.foreground.opacity(0.06)))
                    }

                    if let description = record.metadata.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(2)
                    }

                    HStack(spacing: 8) {
                        Label(record.metadata.matchDomainsSummary, systemImage: "globe")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(1)

                        if !record.metadata.requires.isEmpty {
                            Text("· \(record.metadata.requires.count) @require")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.mutedForeground)
                        }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    SettingsInlineIconButton(
                        systemName: "doc.text.magnifyingglass",
                        helpText: "View Source"
                    ) {
                        inspectingScript = record
                    }

                    SettingsInlineIconButton(
                        systemName: "trash",
                        helpText: "Delete Userscript",
                        tint: theme.destructive
                    ) {
                        scriptPendingDeletion = record
                    }
                }
            }

            if !persistentSpaces.isEmpty {
                Rectangle()
                    .fill(theme.foreground.opacity(0.06))
                    .frame(height: 1)

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string("Enabled Spaces"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)

                    FlowLayoutSpaces(spaces: persistentSpaces) { space in
                        let isOn = record.isEnabled(in: space.id)
                        Button {
                            store.setEnabled(!isOn, scriptID: record.id, spaceID: space.id)
                        } label: {
                            HStack(spacing: 5) {
                                Text(space.emoji)
                                    .font(.system(size: 11.5))
                                Text(space.name)
                                    .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                                    .lineLimit(1)
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(isOn ? theme.accent : theme.mutedForeground.opacity(0.6))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isOn ? theme.accent.opacity(0.14) : theme.foreground.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(isOn ? theme.accent.opacity(0.35) : theme.foreground.opacity(0.08), lineWidth: 1)
                            )
                            .foregroundStyle(isOn ? theme.foreground : theme.mutedForeground)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.42))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.foreground.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func pickLocalUserscriptFile() {
        importError = nil
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType.javaScript, UTType.plainText]
        panel.prompt = L10n.string("Review Script")
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                pendingDraft = try await store.prepareInstall(fromFile: fileURL)
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func importFromURL() {
        importError = nil
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            importError = UserscriptStoreError.invalidURL.localizedDescription
            return
        }

        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let draft = try await store.prepareInstall(fromURL: url)
                pendingDraft = draft
                urlInput = ""
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

// MARK: - Wrap Helper for Space Chips

private struct FlowLayoutSpaces<ItemContent: View>: View {
    let spaces: [TabContainer]
    @ViewBuilder let content: (TabContainer) -> ItemContent

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 110, maximum: 220), spacing: 8, alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(spaces) { space in
                content(space)
            }
        }
    }
}

// MARK: - Install Confirmation Sheet

private struct UserscriptInstallConfirmSheet: View {
    let draft: UserscriptInstallDraft
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Confirm Userscript Installation"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text("\(draft.metadata.name) · v\(draft.metadata.version)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                metaRow(label: L10n.string("Matches"), value: draft.metadata.allMatchPatterns.isEmpty ? "—" : draft.metadata.allMatchPatterns.joined(separator: ", "))
                metaRow(label: L10n.string("Run At"), value: draft.metadata.runAt.rawValue)
                metaRow(label: L10n.string("Permissions (@grant)"), value: draft.metadata.grants.isEmpty ? "none" : draft.metadata.grants.joined(separator: ", "))
                if !draft.metadata.requires.isEmpty {
                    metaRow(
                        label: L10n.string("Dependencies (@require)"),
                        value: "\(draft.prefetchedRequires.count)/\(draft.metadata.requires.count) cached"
                    )
                }
                if let sourceURL = draft.sourceURL {
                    metaRow(label: L10n.string("Source URL"), value: sourceURL)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.mutedBackground.opacity(0.6)))

            if !draft.failedRequires.isEmpty {
                Text(L10n.format("Warning: %lld @require resource(s) failed to download and were skipped.", draft.failedRequires.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.accent)
                Text(L10n.string("Review the source code below before installing. Scripts are installed disabled by default and have no access to saved passwords or passkeys."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
            }

            ScrollView([.vertical, .horizontal]) {
                Text(draft.source)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.foreground.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 220, maxHeight: 320)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.mutedBackground.opacity(0.5)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.foreground.opacity(0.09), lineWidth: 1)
            )

            HStack {
                Spacer()
                Button(L10n.string("Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Install (Disabled)"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
        .background(theme.background)
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 145, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.foreground)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Read-only Source Viewer Sheet

private struct UserscriptSourceViewerSheet: View {
    let record: UserscriptRecord
    let source: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(record.metadata.name) · v\(record.metadata.version)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                Spacer()
                Button(L10n.string("Done")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            ScrollView([.vertical, .horizontal]) {
                Text(source)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.foreground.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 300, maxHeight: 460)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.mutedBackground.opacity(0.5)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.foreground.opacity(0.09), lineWidth: 1)
            )
        }
        .padding(20)
        .frame(width: 620)
        .background(theme.background)
    }
}
