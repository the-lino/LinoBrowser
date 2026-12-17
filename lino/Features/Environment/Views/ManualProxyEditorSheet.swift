import SwiftUI

/// Edits a draft only. Cancelling never changes the space's active proxy.
struct ManualProxyEditorSheet: View {
    let onSave: (ProxyNode) -> Void
    private let nodeID: UUID

    @State private var configuration: ManualProxyConfiguration
    @State private var proxyLink = ""
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    init(kind: ManualProxyConfiguration.Kind, node: ProxyNode?, onSave: @escaping (ProxyNode) -> Void) {
        self.onSave = onSave
        nodeID = node?.id ?? UUID()
        _configuration = State(initialValue: node.map(ManualProxyConfiguration.init(node:)) ?? ManualProxyConfiguration(kind: kind))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string(configuration.kind == .socks5 ? "SOCKS5 Proxy" : "HTTP Proxy"))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text("Enter the server details or import a proxy link. Leave credentials empty if authentication is not required.")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    LinoInput(
                        text: $proxyLink,
                        placeholder: configuration.kind == .socks5 ? "socks5://user:password@host:1080" : "http://user:password@host:8080",
                        label: "Proxy Link",
                        size: .sm,
                        isSecure: true,
                        onSubmit: importLink
                    )
                    LinoButton(
                        label: "Import Link",
                        variant: .outline,
                        size: .sm,
                        isDisabled: proxyLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        action: importLink
                    )
                }

                Rectangle()
                    .fill(theme.border.opacity(0.45))
                    .frame(height: 1)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        LinoInput(
                            text: $configuration.server,
                            placeholder: "proxy.example.com or 127.0.0.1",
                            label: "Proxy Server",
                            size: .sm
                        )
                        LinoInput(
                            text: $configuration.port,
                            placeholder: configuration.kind.defaultPort,
                            label: "Port",
                            size: .sm
                        )
                        .frame(width: 90)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        LinoInput(
                            text: $configuration.username,
                            placeholder: "Optional",
                            label: "Username",
                            size: .sm
                        )
                        LinoInput(
                            text: $configuration.password,
                            placeholder: "Optional",
                            label: "Password",
                            size: .sm,
                            isSecure: true,
                            onSubmit: save
                        )
                    }

                    if configuration.kind == .http {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.mutedForeground)
                            Text("Use TLS (HTTPS)")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(theme.foreground)
                            Spacer()
                            Toggle("", isOn: $configuration.tlsEnabled)
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(theme.mutedBackground.opacity(0.6))
                        .cornerRadius(8)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(theme.border, lineWidth: 0.5)
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(errorMessage)
                }

                Rectangle()
                    .fill(theme.border.opacity(0.45))
                    .frame(height: 1)

                HStack {
                    LinoButton(
                        label: "Cancel",
                        variant: .secondary,
                        size: .sm,
                        keyboardShortcut: "esc",
                        action: { dismiss() }
                    )
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    LinoButton(
                        label: configuration.kind == .socks5 ? "Use SOCKS5" : "Use HTTP",
                        size: .sm,
                        isDisabled: configuration.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && proxyLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        keyboardShortcut: "return",
                        action: save
                    )
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(theme.popoverMutedBackground)
            .cornerRadius(11)
            .overlay {
                ConditionallyConcentricRectangle(cornerRadius: 11)
                    .stroke(theme.border, lineWidth: 0.5)
            }
        }
        .padding(3)
        .frame(width: 460)
        .background(theme.popoverBackground)
        .onChange(of: configuration) { _, _ in
            errorMessage = nil
        }
        .onChange(of: proxyLink) { _, _ in
            errorMessage = nil
        }
    }

    private func importLink() {
        do {
            configuration = try ManualProxyConfiguration.parse(link: proxyLink)
            // Do not keep a second copy of the credential-bearing URL in the form.
            proxyLink = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        do {
            let draft = proxyLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? configuration
                : try ManualProxyConfiguration.parse(link: proxyLink)
            let node = try draft.makeNode(id: nodeID)
            onSave(node)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
