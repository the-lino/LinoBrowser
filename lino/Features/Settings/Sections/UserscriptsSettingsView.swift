import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct UserscriptsSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @ObservedObject private var store = UserscriptStore.shared

    @State private var urlInput = ""
    @State private var isImporting = false
    @State private var importError: String?
    @State private var pendingDraft: UserscriptInstallDraft?
    @State private var inspectingScript: UserscriptRecord?
    @State private var scriptPendingDeletion: UserscriptRecord?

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
                            L10n.format("Installed %@", installed.metadata.name),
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
            description: "Import a local .user.js file or fetch one from an http/https URL."
        ) {
            HStack(spacing: 8) {
                LinoButton(
                    label: "Import File...",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: isImporting,
                    leadingIcon: "folder",
                    height: 30,
                    action: pickLocalUserscriptFile
                )

                LinoInput(
                    text: $urlInput,
                    placeholder: "https://example.com/script.user.js",
                    size: .sm,
                    isDisabled: isImporting,
                    leadingIcon: "link",
                    height: 30,
                    onSubmit: importFromURL
                )

                LinoButton(
                    label: "Import URL",
                    variant: .default,
                    size: .sm,
                    isDisabled: isImporting || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    leadingIcon: isImporting ? nil : "arrow.down.circle",
                    height: 30,
                    action: importFromURL
                )

                if isImporting {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                }
            }

            if let importError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(importError)
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(theme.destructive)
            }
        }
    }

    // MARK: - Installed Scripts Card

    private var installedScriptsCard: some View {
        SettingsCard(
            header: "Installed Userscripts",
            showDivider: false
        ) {
            if store.scripts.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(theme.foreground.opacity(0.32))

                    VStack(spacing: 4) {
                        Text(L10n.string("No userscripts installed yet."))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        Text(L10n.string("Import a .user.js file or URL above to get started."))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                            .multilineTextAlignment(.center)
                    }

                    LinoButton(
                        label: "Import File...",
                        variant: .secondary,
                        size: .sm,
                        leadingIcon: "folder",
                        height: 30,
                        action: pickLocalUserscriptFile
                    )
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, minHeight: 168, alignment: .center)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.scripts.enumerated()), id: \.element.id) { index, record in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.border.opacity(0.4))
                                .frame(height: 0.5)
                                .padding(.leading, 14)
                        }
                        UserscriptRowView(
                            record: record,
                            onInspect: { inspectingScript = record },
                            onDelete: { scriptPendingDeletion = record }
                        )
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

// MARK: - Script Row

private struct UserscriptRowView: View {
    let record: UserscriptRecord
    let onInspect: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var secondaryLine: String {
        if let description = record.metadata.description, !description.isEmpty {
            return description
        }
        return record.metadata.matchDomainsSummary
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(record.metadata.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)

                    Text("v\(record.metadata.version)")
                        .font(.system(size: 11, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedForeground.opacity(0.75))
                }

                Text(secondaryLine)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                SettingsInlineIconButton(
                    systemName: "doc.text",
                    helpText: "View Source",
                    action: onInspect
                )

                UserscriptDeleteIconButton(
                    helpText: "Delete Userscript",
                    action: onDelete
                )
            }
            .opacity(isHovered ? 1 : 0.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isHovered ? theme.foreground.opacity(0.03) : Color.clear)
        .contentShape(Rectangle())
        .help(record.metadata.matchDomainsSummary)
        .onHover { isHovered = $0 }
    }
}

private struct UserscriptDeleteIconButton: View {
    let helpText: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(isHovered ? theme.destructive : theme.mutedForeground)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? theme.destructive.opacity(0.1) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(LocalizedStringKey(helpText))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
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
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.accent.opacity(0.12))
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("Confirm Userscript Installation"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text("\(draft.metadata.name) · v\(draft.metadata.version)")
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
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
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.border.opacity(0.5), lineWidth: 0.5)
            )

            if !draft.failedRequires.isEmpty {
                Text(L10n.format("Warning: %lld @require resource(s) failed to download and were skipped.", draft.failedRequires.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.accent)
                Text(L10n.string("Review the source code below before installing. Userscripts have no access to saved passwords or passkeys, and never run in Private windows."))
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
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.42))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.border.opacity(0.55), lineWidth: 0.5)
            )

            HStack(spacing: 8) {
                Spacer()
                LinoButton(label: "Cancel", variant: .secondary, size: .sm, height: 30, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                LinoButton(label: "Install", variant: .default, size: .sm, height: 30, action: onConfirm)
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
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.accent.opacity(0.12))
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
                .frame(width: 28, height: 28)

                Text("\(record.metadata.name) · v\(record.metadata.version)")
                    .font(.system(size: 14.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.foreground)
                Spacer()
                LinoButton(label: "Done", variant: .secondary, size: .sm, height: 28) {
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
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.42))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.border.opacity(0.55), lineWidth: 0.5)
            )
        }
        .padding(20)
        .frame(width: 620)
        .background(theme.background)
    }
}
