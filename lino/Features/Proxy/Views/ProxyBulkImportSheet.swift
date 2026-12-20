import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bulk import sheet supporting multi-line share links, `host:port:user:pass`, Base64 bundles, Clash YAML, sing-box JSON, and local files.
struct ProxyBulkImportSheet: View {
    var onDismiss: (() -> Void)?
    let onImport: ([ProxyNode]) -> Void

    @State private var rawInput = ""
    @State private var defaultManualKind: ManualProxyConfiguration.Kind = .socks5
    @State private var fileError: String?
    @FocusState private var isEditorFocused: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private var isDark: Bool {
        theme.colorScheme == .dark
    }

    private var parseResult: ProxyBulkParseResult {
        ProxySubscriptionParser.parseBulkText(rawInput, defaultManualKind: defaultManualKind)
    }

    var body: some View {
        LinoDialogCard(width: 490, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                inputEditorSection
                optionsBar

                if !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    previewSummaryBanner
                }

                if let fileError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                        Text(fileError)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(theme.destructive)
                }

                footerSection
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Import Proxy Nodes")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.foreground)

            // swiftlint:disable:next line_length
            Text("Paste one or more lines: socks5://, http(s)://, host:port:user:pass, vless://, ss://, Base64, Clash YAML, or sing-box JSON.")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.mutedForeground)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inputEditorSection: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $rawInput)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .focused($isEditorFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .frame(height: 192)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.mutedBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            isEditorFocused ? theme.foreground.opacity(0.28) : theme.border,
                            lineWidth: isEditorFocused ? 1 : 0.5
                        )
                )
                .animation(.easeOut(duration: 0.14), value: isEditorFocused)

            if rawInput.isEmpty {
                Text(
                    verbatim:
                        "socks5://user:pass@1.2.3.4:1080#US-Residential\n"
                        + "1.2.3.4:8080:user:pass\n"
                        + "http://proxy.example.com:8080"
                )
                .font(.system(size: 12, design: .monospaced))
                .lineSpacing(4)
                .foregroundStyle(theme.placeholder)
                .padding(.horizontal, 15)
                .padding(.vertical, 10)
                .allowsHitTesting(false)
            } else {
                HStack {
                    Spacer()
                    Button {
                        rawInput = ""
                        fileError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.mutedForeground.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help(L10n.string("Clear"))
                }
            }
        }
    }

    private var optionsBar: some View {
        HStack(spacing: 10) {
            Text("Plain host:port lines as:")
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedForeground)

            HStack(spacing: 2) {
                kindSegment(.socks5, title: "SOCKS5")
                kindSegment(.http, title: "HTTP")
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(theme.border.opacity(0.6), lineWidth: 0.5)
            )
            .fixedSize(horizontal: true, vertical: false)

            Spacer()

            LinoButton(
                label: "Choose File...",
                variant: .secondary,
                size: .sm,
                leadingIcon: "doc.badge.plus",
                action: pickLocalFile
            )
        }
    }

    private func kindSegment(_ kind: ManualProxyConfiguration.Kind, title: String) -> some View {
        let isSelected = defaultManualKind == kind
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                defaultManualKind = kind
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : theme.foreground.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(isSelected ? theme.accent : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var footerSection: some View {
        let canImport = !parseResult.nodes.isEmpty
        return HStack {
            LinoButton(
                label: "Cancel",
                variant: .secondary,
                keyboardShortcut: "esc",
                action: { close() }
            )
            .keyboardShortcut(.cancelAction)

            Spacer()

            LinoButton(
                label: canImport
                    ? L10n.format("Import %lld Nodes", parseResult.nodes.count)
                    : L10n.string("Import"),
                isDisabled: !canImport,
                keyboardShortcut: "return",
                action: {
                    onImport(parseResult.nodes)
                    close()
                }
            )
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
    }

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    @ViewBuilder
    private var previewSummaryBanner: some View {
        let count = parseResult.nodes.count
        let skipped = parseResult.skippedLines.count
        let tint: Color = count > 0 ? .green : theme.destructive

        HStack(spacing: 8) {
            Image(systemName: count > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(tint)

            if count > 0 {
                Text(
                    skipped > 0
                        ? L10n.format("Detected %lld valid nodes (%lld unrecognized lines skipped)", count, skipped)
                        : L10n.format("Detected %lld valid nodes ready to import", count)
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.foreground)
            } else {
                Text("No supported proxy nodes detected in the input.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.destructive)
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(0.08))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.25), lineWidth: 0.5)
        )
    }

    private func pickLocalFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.yaml, .json, .plainText]
        panel.message = L10n.string("Select a Clash YAML, sing-box JSON, or proxy list file")
        if panel.runModal() == .OK, let url = panel.url {
            do {
                rawInput = try String(contentsOf: url, encoding: .utf8)
                fileError = nil
            } catch {
                fileError = error.localizedDescription
            }
        }
    }
}
