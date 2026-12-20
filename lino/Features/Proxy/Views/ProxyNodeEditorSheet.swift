import SwiftUI

/// Unified, human-friendly editor for SOCKS5, HTTP/HTTPS, and all supported proxy protocols + custom sing-box JSON.
/// Edits a local draft only; cancelling never modifies active Spaces or saved nodes.
struct ProxyNodeEditorSheet: View {
    enum ProtocolChoice: Hashable {
        case socks5
        case http
        case https
        case vless
        case vmess
        case trojan
        case shadowsocks
        case hysteria2
        case anytls
        case tuic
        case mieru
        case customJSON

        var proxyProtocol: ProxyProtocol {
            switch self {
            case .socks5: return .socks5
            case .http, .https: return .http
            case .vless: return .vless
            case .vmess: return .vmess
            case .trojan: return .trojan
            case .shadowsocks: return .shadowsocks
            case .hysteria2: return .hysteria2
            case .anytls: return .anytls
            case .tuic: return .tuic
            case .mieru: return .mieru
            case .customJSON: return .customSingBoxJSON
            }
        }

        var defaultTLS: Bool {
            switch self {
            case .https, .trojan, .hysteria2, .anytls, .tuic:
                return true
            default:
                return false
            }
        }

        var defaultPort: String {
            String(proxyProtocol.defaultPort(tlsEnabled: defaultTLS))
        }

        var label: String {
            switch self {
            case .socks5: return "SOCKS5"
            case .http: return "HTTP"
            case .https: return "HTTPS"
            case .vless: return "VLESS"
            case .vmess: return "VMess"
            case .trojan: return "Trojan"
            case .shadowsocks: return "Shadowsocks"
            case .hysteria2: return "Hysteria2"
            case .anytls: return "AnyTLS"
            case .tuic: return "TUIC"
            case .mieru: return "Mieru"
            case .customJSON: return L10n.string("Custom JSON")
            }
        }

        var isQuickPill: Bool {
            self == .socks5 || self == .http || self == .https
        }

        static let extendedProtocols: [ProtocolChoice] = [
            .vless, .vmess, .trojan, .shadowsocks, .hysteria2, .anytls, .tuic, .mieru, .customJSON
        ]

        init(node: ProxyNode) {
            switch node.protocolType {
            case .socks5: self = .socks5
            case .http: self = node.tlsEnabled ? .https : .http
            case .vless: self = .vless
            case .vmess: self = .vmess
            case .trojan: self = .trojan
            case .shadowsocks: self = .shadowsocks
            case .hysteria2: self = .hysteria2
            case .anytls: self = .anytls
            case .tuic: self = .tuic
            case .mieru: self = .mieru
            case .customSingBoxJSON: self = .customJSON
            }
        }
    }

    let existingNode: ProxyNode?
    let primaryButtonLabel: String?
    var onDismiss: (() -> Void)?
    let onSave: (ProxyNode) -> Void

    private let nodeID: UUID
    @State private var choice: ProtocolChoice
    @State private var name = ""
    @State private var server = ""
    @State private var port = "1080"
    @State private var username = ""
    @State private var password = ""
    @State private var uuid = ""
    @State private var method = "aes-256-gcm"
    @State private var flow = ""
    @State private var network = "tcp"
    @State private var tlsEnabled = false
    @State private var serverName = ""
    @State private var allowInsecure = false
    @State private var alpnText = ""
    @State private var fingerprint = ""
    @State private var realityPublicKey = ""
    @State private var realityShortId = ""
    @State private var wsPath = ""
    @State private var wsHost = ""
    @State private var grpcServiceName = ""
    @State private var portsRange = ""
    @State private var hopInterval = ""
    @State private var upMbps = ""
    @State private var downMbps = ""
    @State private var obfsType = ""
    @State private var obfsPassword = ""
    @State private var mieruTransport = "TCP"
    @State private var mieruMultiplexing = "MULTIPLEXING_LOW"
    @State private var socksVersion = "5"
    @State private var udpOverTCP = false
    @State private var httpPath = ""
    @State private var congestionControl = "bbr"
    @State private var udpRelayMode = "native"
    @State private var plugin = ""
    @State private var pluginOpts = ""
    @State private var rawOutboundJSON = ""

    @State private var quickPasteText = ""
    @State private var revealPassword = false
    @State private var showAdvanced = false
    @State private var showMoreProtocols = false
    @State private var errorMessage: String?

    @State private var isTesting = false
    @State private var testResult: ProxyConnectionTestResult?
    @State private var testError: ProxyDiagnosticError?
    @State private var testTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private static let ssCiphers = [
        "aes-256-gcm", "aes-128-gcm", "chacha20-ietf-poly1305",
        "2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305"
    ]

    private static let vmessCiphers = ["auto", "aes-128-gcm", "chacha20-poly1305", "none", "zero"]
    private static let fingerprints = ["", "chrome", "firefox", "safari", "ios", "edge", "random"]

    init(
        initialChoice: ProtocolChoice = .socks5,
        node: ProxyNode? = nil,
        primaryButtonLabel: String? = nil,
        onDismiss: (() -> Void)? = nil,
        onSave: @escaping (ProxyNode) -> Void
    ) {
        self.existingNode = node
        self.primaryButtonLabel = primaryButtonLabel
        self.onDismiss = onDismiss
        self.onSave = onSave
        self.nodeID = node?.id ?? UUID()

        let resolvedChoice = node.map(ProtocolChoice.init(node:)) ?? initialChoice
        _choice = State(initialValue: resolvedChoice)

        if let node {
            _name = State(initialValue: node.name)
            _server = State(initialValue: node.server)
            _port = State(initialValue: String(node.port))
            _username = State(initialValue: node.username ?? "")
            _password = State(initialValue: node.password ?? "")
            _uuid = State(initialValue: node.uuid ?? "")
            _method = State(initialValue: node.method ?? (node.protocolType == .vmess ? "auto" : "aes-256-gcm"))
            _flow = State(initialValue: node.flow ?? "")
            _network = State(initialValue: node.network ?? "tcp")
            _tlsEnabled = State(initialValue: node.tlsEnabled)
            _serverName = State(initialValue: node.serverName ?? "")
            _allowInsecure = State(initialValue: node.allowInsecure)
            _alpnText = State(initialValue: node.alpn?.joined(separator: ",") ?? "")
            _fingerprint = State(initialValue: node.fingerprint ?? "")
            _realityPublicKey = State(initialValue: node.realityPublicKey ?? "")
            _realityShortId = State(initialValue: node.realityShortId ?? "")
            _wsPath = State(initialValue: node.wsPath ?? "")
            _wsHost = State(initialValue: node.wsHost ?? "")
            _grpcServiceName = State(initialValue: node.grpcServiceName ?? "")
            _portsRange = State(initialValue: node.portsRange ?? "")
            _hopInterval = State(initialValue: node.hopInterval.map(String.init) ?? "")
            _upMbps = State(initialValue: node.upMbps.map(String.init) ?? "")
            _downMbps = State(initialValue: node.downMbps.map(String.init) ?? "")
            _obfsType = State(initialValue: node.obfsType ?? "")
            _obfsPassword = State(initialValue: node.obfsPassword ?? "")
            _mieruTransport = State(initialValue: node.mieruTransport ?? "TCP")
            _mieruMultiplexing = State(initialValue: node.mieruMultiplexing ?? "MULTIPLEXING_LOW")
            _socksVersion = State(initialValue: node.socksVersion ?? "5")
            _udpOverTCP = State(initialValue: node.udpOverTCP ?? false)
            _httpPath = State(initialValue: node.httpPath ?? "")
            _congestionControl = State(initialValue: node.congestionControl ?? "bbr")
            _udpRelayMode = State(initialValue: node.udpRelayMode ?? "native")
            _plugin = State(initialValue: node.plugin ?? "")
            _pluginOpts = State(initialValue: node.pluginOpts ?? "")
            _rawOutboundJSON = State(initialValue: node.rawOutboundJSON ?? "")
        } else {
            _port = State(initialValue: resolvedChoice.defaultPort)
            _tlsEnabled = State(initialValue: resolvedChoice.defaultTLS)
            _method = State(initialValue: resolvedChoice == .vmess ? "auto" : "aes-256-gcm")
        }
    }

    var body: some View {
        LinoDialogCard(width: 470, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                protocolSelectorSection
                quickPasteSection

                ViewThatFits(in: .vertical) {
                    formContent
                    ScrollView {
                        formContent
                    }
                    .frame(maxHeight: 330)
                }

                if let testResult {
                    statusBanner(
                        icon: "checkmark.circle.fill",
                        tint: .green,
                        title: "\(testResult.exitIP)"
                            + (testResult.countryCode.map { " (\($0))" } ?? "")
                            + " · \(testResult.latencyMs) ms",
                        subtitle: testResult.timezone
                    )
                } else if let testError {
                    statusBanner(
                        icon: "exclamationmark.triangle.fill",
                        tint: theme.destructive,
                        title: testError.shortSummary,
                        subtitle: testError.recoverySuggestion
                    )
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }

                footerSection
            }
        }
        .onDisappear {
            testTask?.cancel()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.string(existingNode == nil ? "Add Proxy Node" : "Edit Proxy Node"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.foreground)

            Text("Fill in server details or paste a link (socks5://, http://, host:port:user:pass, vless://, etc.).")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.mutedForeground)
                .lineSpacing(2)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var protocolSelectorSection: some View {
        HStack(spacing: 2) {
            ForEach([ProtocolChoice.socks5, .http, .https], id: \.self) { item in
                protocolSegment(item)
            }

            moreProtocolSegment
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
    }

    private func protocolSegment(_ item: ProtocolChoice) -> some View {
        let isSelected = choice == item
        return Button {
            selectProtocol(item)
        } label: {
            Text(item.label)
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

    private var moreProtocolSegment: some View {
        let isExtendedSelected = !choice.isQuickPill
        return Button {
            showMoreProtocols.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(isExtendedSelected ? choice.label : L10n.string("More"))
                    .font(.system(size: 12, weight: isExtendedSelected ? .semibold : .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .opacity(0.8)
            }
            .foregroundStyle(isExtendedSelected ? .white : theme.foreground.opacity(0.85))
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isExtendedSelected ? theme.accent : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showMoreProtocols, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ProtocolChoice.extendedProtocols, id: \.self) { item in
                    Button {
                        selectProtocol(item)
                        showMoreProtocols = false
                    } label: {
                        HStack(spacing: 8) {
                            Text(item.label)
                                .font(.system(size: 12.5, weight: choice == item ? .semibold : .regular))
                                .foregroundStyle(theme.foreground)
                            Spacer(minLength: 16)
                            if choice == item {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(choice == item ? theme.foreground.opacity(0.07) : .clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .frame(width: 168)
            .withTheme()
        }
    }

    private var quickPasteSection: some View {
        HStack(alignment: .bottom, spacing: 8) {
            LinoInput(
                text: $quickPasteText,
                placeholder: quickPastePlaceholder,
                label: "Quick Parse Link or Text",
                size: .sm,
                onSubmit: parseQuickInput
            )
            LinoButton(
                label: "Parse",
                variant: .secondary,
                size: .sm,
                isDisabled: quickPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                action: parseQuickInput
            )
        }
    }

    private var quickPastePlaceholder: String {
        switch choice {
        case .socks5:
            return "socks5://user:pass@host:1080 or host:port:user:pass"
        case .http:
            return "http://user:pass@host:8080 or host:port:user:pass"
        case .https:
            return "https://user:pass@host:443"
        default:
            return "vless://, ss://, trojan://, hy2://, tuic:// or JSON..."
        }
    }

    private var formContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            coreFieldsSection
            if choice != .customJSON {
                advancedDisclosureSection
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var coreFieldsSection: some View {
        LinoInput(
            text: $name,
            placeholder: "Optional (defaults to host:port)",
            label: "Remark / Name",
            size: .sm
        )

        if choice == .customJSON {
            customJSONFields
        } else {
            HStack(alignment: .top, spacing: 10) {
                LinoInput(
                    text: $server,
                    placeholder: "proxy.example.com or 127.0.0.1",
                    label: "Server",
                    size: .sm
                )
                LinoInput(
                    text: $port,
                    placeholder: choice.defaultPort,
                    label: "Port",
                    size: .sm
                )
                .frame(width: 92)
            }

            switch choice {
            case .socks5, .http, .https:
                HStack(alignment: .top, spacing: 10) {
                    LinoInput(
                        text: $username,
                        placeholder: "Optional",
                        label: "Username",
                        size: .sm
                    )
                    passwordInput(label: "Password", placeholder: "Optional")
                }

            case .shadowsocks:
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Cipher")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Picker("", selection: $method) {
                            ForEach(Self.ssCiphers, id: \.self) { cipher in
                                Text(cipher).tag(cipher)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    passwordInput(label: "Password", placeholder: "Required")
                }

            case .trojan, .anytls, .hysteria2:
                passwordInput(label: "Password", placeholder: "Required")
                if choice == .hysteria2 {
                    HStack(alignment: .top, spacing: 10) {
                        LinoInput(text: $portsRange, placeholder: "e.g. 20000-30000", label: "Port Hopping (Optional)", size: .sm)
                        LinoInput(text: $upMbps, placeholder: "Mbps", label: "Up Mbps", size: .sm)
                            .frame(width: 82)
                        LinoInput(text: $downMbps, placeholder: "Mbps", label: "Down Mbps", size: .sm)
                            .frame(width: 82)
                    }
                }

            case .vless:
                LinoInput(text: $uuid, placeholder: "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx", label: "UUID", size: .sm)
                HStack(alignment: .top, spacing: 10) {
                    LinoInput(text: $flow, placeholder: "e.g. xtls-rprx-vision", label: "Flow (Optional)", size: .sm)
                    LinoInput(text: $serverName, placeholder: "e.g. example.com", label: "SNI", size: .sm)
                }

            case .vmess:
                LinoInput(text: $uuid, placeholder: "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx", label: "UUID", size: .sm)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Security")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Picker("", selection: $method) {
                            ForEach(Self.vmessCiphers, id: \.self) { cipher in
                                Text(cipher).tag(cipher)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    LinoInput(text: $serverName, placeholder: "Optional", label: "SNI", size: .sm)
                }

            case .tuic:
                LinoInput(text: $uuid, placeholder: "UUID", label: "UUID", size: .sm)
                passwordInput(label: "Password", placeholder: "Optional")

            case .mieru:
                HStack(alignment: .top, spacing: 10) {
                    LinoInput(text: $username, placeholder: "Username", label: "Username", size: .sm)
                    passwordInput(label: "Password", placeholder: "Password")
                }

            case .customJSON:
                EmptyView()
            }
        }
    }

    private var customJSONFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("sing-box Outbound JSON")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.foreground)
                Spacer()
                Button {
                    rawOutboundJSON = """
                    {
                      "type": "socks",
                      "server": "127.0.0.1",
                      "server_port": 1080,
                      "version": "5"
                    }
                    """
                } label: {
                    Text("Insert Template")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
                .buttonStyle(.plain)
            }

            TextEditor(text: $rawOutboundJSON)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 150)
                .background(theme.mutedBackground)
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(theme.border, lineWidth: 0.5)
                )

            if !rawOutboundJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                switch SingBoxConfigBuilder.validateCustomOutboundJSON(rawOutboundJSON) {
                case .success(let dict):
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(L10n.format("Valid JSON outbound (type: %@)", (dict["type"] as? String) ?? ""))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .font(.system(size: 11))
                case .failure(let err):
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.destructive)
                        Text(err.shortSummary)
                            .foregroundStyle(theme.destructive)
                    }
                    .font(.system(size: 11))
                }
            }
        }
    }

    private func passwordInput(label: String, placeholder: String) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            LinoInput(
                text: $password,
                placeholder: placeholder,
                label: label,
                size: .sm,
                isSecure: !revealPassword
            )
            SettingsInlineIconButton(
                systemName: revealPassword ? "eye.slash" : "eye",
                helpText: revealPassword ? "Hide password" : "Reveal password"
            ) {
                revealPassword.toggle()
            }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )
        }
    }

    private var advancedDisclosureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showAdvanced.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)
                    Text("Advanced Options")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                    Spacer()
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showAdvanced {
                VStack(alignment: .leading, spacing: 10) {
                    switch choice {
                    case .socks5:
                        SettingsRow(title: "SOCKS Version") {
                            Picker("", selection: $socksVersion) {
                                Text("SOCKS5").tag("5")
                                Text("SOCKS4a").tag("4a")
                                Text("SOCKS4").tag("4")
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                        }
                        SettingsToggleRow(
                            title: "UDP over TCP",
                            subtitle: "Tunnel UDP packets over TCP if supported by the proxy server.",
                            isOn: $udpOverTCP
                        )

                    case .http:
                        LinoInput(text: $httpPath, placeholder: "Optional", label: "HTTP Path", size: .sm)

                    case .https:
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $serverName, placeholder: "Defaults to server host", label: "TLS SNI", size: .sm)
                            LinoInput(text: $httpPath, placeholder: "Optional", label: "HTTP Path", size: .sm)
                        }
                        LinoInput(text: $alpnText, placeholder: "e.g. h2,http/1.1", label: "ALPN (Optional)", size: .sm)
                        SettingsToggleRow(
                            title: "Skip certificate verification",
                            subtitle: "Allow self-signed or mismatched TLS certificates.",
                            isOn: $allowInsecure
                        )

                    case .shadowsocks:
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $plugin, placeholder: "e.g. obfs-local", label: "Plugin", size: .sm)
                            LinoInput(text: $pluginOpts, placeholder: "e.g. obfs=http;obfs-host=...", label: "Plugin Options", size: .sm)
                        }

                    case .vless, .vmess, .trojan:
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Transport")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Picker("", selection: $network) {
                                    Text("TCP").tag("tcp")
                                    Text("WebSocket (ws)").tag("ws")
                                    Text("gRPC").tag("grpc")
                                    Text("HTTP / H2").tag("http")
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("uTLS Fingerprint")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Picker("", selection: $fingerprint) {
                                    ForEach(Self.fingerprints, id: \.self) { fp in
                                        Text(fp.isEmpty ? L10n.string("None") : fp).tag(fp)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }

                        if network == "ws" || network == "http" {
                            HStack(alignment: .top, spacing: 10) {
                                LinoInput(text: $wsPath, placeholder: "/ws", label: "Path", size: .sm)
                                LinoInput(text: $wsHost, placeholder: "cdn.example.com", label: "Host Header", size: .sm)
                            }
                        } else if network == "grpc" {
                            LinoInput(text: $grpcServiceName, placeholder: "Service name", label: "gRPC Service Name", size: .sm)
                        }

                        if choice == .vless {
                            HStack(alignment: .top, spacing: 10) {
                                LinoInput(text: $realityPublicKey, placeholder: "Optional", label: "Reality Public Key", size: .sm)
                                LinoInput(text: $realityShortId, placeholder: "Optional", label: "Reality Short ID", size: .sm)
                            }
                        }

                        if choice != .trojan {
                            SettingsToggleRow(title: "Enable TLS", isOn: $tlsEnabled)
                        }
                        if choice == .trojan {
                            LinoInput(text: $serverName, placeholder: "Optional", label: "TLS SNI", size: .sm)
                        }
                        LinoInput(text: $alpnText, placeholder: "e.g. h2,http/1.1", label: "ALPN (Optional)", size: .sm)
                        SettingsToggleRow(title: "Skip certificate verification", isOn: $allowInsecure)

                    case .hysteria2:
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $serverName, placeholder: "Optional", label: "TLS SNI", size: .sm)
                            LinoInput(text: $hopInterval, placeholder: "Seconds", label: "Hop Interval", size: .sm)
                                .frame(width: 96)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $obfsType, placeholder: "e.g. salamander", label: "Obfs Type", size: .sm)
                            LinoInput(text: $obfsPassword, placeholder: "Optional", label: "Obfs Password", size: .sm)
                        }
                        SettingsToggleRow(title: "Skip certificate verification", isOn: $allowInsecure)

                    case .anytls:
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $serverName, placeholder: "Optional", label: "TLS SNI", size: .sm)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("uTLS Fingerprint")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Picker("", selection: $fingerprint) {
                                    ForEach(Self.fingerprints, id: \.self) { fp in
                                        Text(fp.isEmpty ? L10n.string("None") : fp).tag(fp)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }
                        SettingsToggleRow(title: "Skip certificate verification", isOn: $allowInsecure)

                    case .tuic:
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Congestion Control")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Picker("", selection: $congestionControl) {
                                    Text("bbr").tag("bbr")
                                    Text("cubic").tag("cubic")
                                    Text("new_reno").tag("new_reno")
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("UDP Relay Mode")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Picker("", selection: $udpRelayMode) {
                                    Text("native").tag("native")
                                    Text("quic").tag("quic")
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }
                        LinoInput(text: $serverName, placeholder: "Optional", label: "TLS SNI", size: .sm)
                        SettingsToggleRow(title: "Skip certificate verification", isOn: $allowInsecure)

                    case .mieru:
                        HStack(alignment: .top, spacing: 10) {
                            LinoInput(text: $mieruTransport, placeholder: "TCP / UDP", label: "Transport", size: .sm)
                            LinoInput(text: $mieruMultiplexing, placeholder: "MULTIPLEXING_LOW", label: "Multiplexing", size: .sm)
                        }
                        LinoInput(text: $portsRange, placeholder: "e.g. 2000-2010", label: "Port Range (Optional)", size: .sm)

                    case .customJSON:
                        EmptyView()
                    }
                }
                .padding(10)
                .background(theme.mutedBackground.opacity(0.6))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )
            }
        }
    }

    private func statusBanner(icon: String, tint: Color, title: String, subtitle: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5))
                .foregroundStyle(tint)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.25), lineWidth: 0.5)
        )
    }

    private var footerSection: some View {
        HStack(spacing: 8) {
            LinoButton(
                label: "Cancel",
                variant: .secondary,
                keyboardShortcut: "esc",
                action: { close() }
            )
            .keyboardShortcut(.cancelAction)

            LinoButton(
                label: isTesting ? "Testing..." : "Test Connection",
                variant: .secondary,
                isDisabled: isTesting || !canSubmitDraft,
                isLoading: isTesting,
                leadingIcon: isTesting ? nil : "antenna.radiowaves.left.and.right",
                action: runDraftTest
            )

            Spacer()

            LinoButton(
                label: primaryButtonLabel ?? (existingNode == nil ? "Add Node" : "Save"),
                isDisabled: !canSubmitDraft,
                keyboardShortcut: "return",
                action: save
            )
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
    }

    // MARK: - Helpers

    private var canSubmitDraft: Bool {
        if !quickPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if choice == .customJSON {
            return !rawOutboundJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func selectProtocol(_ next: ProtocolChoice) {
        let oldDefaultPort = choice.defaultPort
        choice = next
        if port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || port == oldDefaultPort {
            port = next.defaultPort
        }
        tlsEnabled = next.defaultTLS
        if next == .vmess, !Self.vmessCiphers.contains(method) {
            method = "auto"
        } else if next == .shadowsocks, !Self.ssCiphers.contains(method) {
            method = "aes-256-gcm"
        }
        errorMessage = nil
        testResult = nil
        testError = nil
    }

    private func parseQuickInput() {
        let raw = quickPasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        let defaultManualKind: ManualProxyConfiguration.Kind = (choice == .http || choice == .https) ? .http : .socks5
        if let parsed = ProxySubscriptionParser.parseShareLink(raw) {
            applyParsedNode(parsed)
            quickPasteText = ""
            errorMessage = nil
            return
        }
        if let manual = try? ManualProxyConfiguration.parseFlexible(raw, defaultKind: defaultManualKind),
           let parsed = try? manual.makeNode()
        {
            applyParsedNode(parsed)
            quickPasteText = ""
            errorMessage = nil
            return
        }
        let jsonNodes = ProxySubscriptionParser.parseSingBoxJSON(raw)
        if let first = jsonNodes.first {
            applyParsedNode(first)
            quickPasteText = ""
            errorMessage = nil
            return
        }
        errorMessage = L10n.string("Could not recognize proxy format. Check link syntax or fill fields below.")
    }

    private func applyParsedNode(_ parsed: ProxyNode) {
        choice = ProtocolChoice(node: parsed)
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parsed.name != parsed.endpointSummary {
            name = parsed.name
        }
        server = parsed.server
        port = String(parsed.port)
        username = parsed.username ?? ""
        password = parsed.password ?? ""
        uuid = parsed.uuid ?? ""
        method = parsed.method ?? (parsed.protocolType == .vmess ? "auto" : "aes-256-gcm")
        flow = parsed.flow ?? ""
        network = parsed.network ?? "tcp"
        tlsEnabled = parsed.tlsEnabled
        serverName = parsed.serverName ?? ""
        allowInsecure = parsed.allowInsecure
        alpnText = parsed.alpn?.joined(separator: ",") ?? ""
        fingerprint = parsed.fingerprint ?? ""
        realityPublicKey = parsed.realityPublicKey ?? ""
        realityShortId = parsed.realityShortId ?? ""
        wsPath = parsed.wsPath ?? ""
        wsHost = parsed.wsHost ?? ""
        grpcServiceName = parsed.grpcServiceName ?? ""
        portsRange = parsed.portsRange ?? ""
        hopInterval = parsed.hopInterval.map(String.init) ?? ""
        upMbps = parsed.upMbps.map(String.init) ?? ""
        downMbps = parsed.downMbps.map(String.init) ?? ""
        obfsType = parsed.obfsType ?? ""
        obfsPassword = parsed.obfsPassword ?? ""
        mieruTransport = parsed.mieruTransport ?? "TCP"
        mieruMultiplexing = parsed.mieruMultiplexing ?? "MULTIPLEXING_LOW"
        socksVersion = parsed.socksVersion ?? "5"
        udpOverTCP = parsed.udpOverTCP ?? false
        httpPath = parsed.httpPath ?? ""
        congestionControl = parsed.congestionControl ?? "bbr"
        udpRelayMode = parsed.udpRelayMode ?? "native"
        plugin = parsed.plugin ?? ""
        pluginOpts = parsed.pluginOpts ?? ""
        rawOutboundJSON = parsed.rawOutboundJSON ?? ""
    }

    private func buildNode() throws -> ProxyNode {
        if !quickPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           rawOutboundJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            parseQuickInput()
            if errorMessage != nil {
                throw ManualProxyConfiguration.ValidationError.invalidLink
            }
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        if choice == .customJSON {
            switch SingBoxConfigBuilder.validateCustomOutboundJSON(rawOutboundJSON) {
            case .failure(let diag):
                throw diag
            case .success(let dict):
                let tag = (dict["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = !trimmedName.isEmpty ? trimmedName : ((tag?.isEmpty == false) ? tag! : L10n.string("Custom JSON"))
                return ProxyNode(
                    id: nodeID,
                    name: resolvedName,
                    protocolType: .customSingBoxJSON,
                    server: (dict["server"] as? String) ?? "",
                    port: (dict["server_port"] as? Int) ?? 0,
                    rawOutboundJSON: rawOutboundJSON.trimmingCharacters(in: .whitespacesAndNewlines),
                    lastLatencyMs: testResult?.latencyMs ?? existingNode?.lastLatencyMs,
                    lastExitIP: testResult?.exitIP ?? existingNode?.lastExitIP,
                    lastCountryCode: testResult?.countryCode ?? existingNode?.lastCountryCode
                )
            }
        }

        if choice == .socks5 || choice == .http || choice == .https {
            var manual = existingNode.map(ManualProxyConfiguration.init(node:))
                ?? ManualProxyConfiguration(kind: choice == .socks5 ? .socks5 : .http)
            manual.kind = choice == .socks5 ? .socks5 : .http
            manual.server = server
            manual.port = port
            manual.username = username
            manual.password = password
            manual.name = trimmedName
            manual.tlsEnabled = choice == .https
            manual.serverName = serverName
            manual.allowInsecure = allowInsecure
            manual.udpOverTCP = udpOverTCP
            manual.socksVersion = socksVersion
            manual.httpPath = httpPath
            var node = try manual.makeNode(id: nodeID)
            let parsedALPN = parsedALPNList()
            if choice == .https {
                node.alpn = parsedALPN
            }
            if let testResult {
                node.lastLatencyMs = testResult.latencyMs
                node.lastExitIP = testResult.exitIP
                node.lastCountryCode = testResult.countryCode
            }
            return node
        }

        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedServer.isEmpty else { throw ManualProxyConfiguration.ValidationError.invalidServer }
        guard let portNum = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)), (1 ... 65535).contains(portNum) else {
            throw ManualProxyConfiguration.ValidationError.invalidPort
        }
        let defaultName = "\(trimmedServer.contains(":") ? "[\(trimmedServer)]" : trimmedServer):\(portNum)"
        let resolvedName = trimmedName.isEmpty ? defaultName : trimmedName

        var node = existingNode ?? ProxyNode(
            id: nodeID,
            name: resolvedName,
            protocolType: choice.proxyProtocol,
            server: trimmedServer,
            port: portNum
        )
        node.id = nodeID
        node.name = resolvedName
        node.protocolType = choice.proxyProtocol
        node.server = trimmedServer
        node.port = portNum
        node.username = nonEmpty(username)
        node.password = nonEmpty(password)
        node.uuid = nonEmpty(uuid)
        node.method = nonEmpty(method)
        node.flow = nonEmpty(flow)
        node.network = nonEmpty(network)
        node.tlsEnabled = choice.defaultTLS || tlsEnabled || !realityPublicKey.trimmingCharacters(in: .whitespaces).isEmpty
        node.serverName = nonEmpty(serverName)
        node.allowInsecure = allowInsecure
        node.alpn = parsedALPNList()
        node.fingerprint = nonEmpty(fingerprint)
        node.realityPublicKey = nonEmpty(realityPublicKey)
        node.realityShortId = nonEmpty(realityShortId)
        node.wsPath = nonEmpty(wsPath)
        node.wsHost = nonEmpty(wsHost)
        node.grpcServiceName = nonEmpty(grpcServiceName)
        node.portsRange = nonEmpty(portsRange)
        node.hopInterval = Int(hopInterval.trimmingCharacters(in: .whitespaces))
        node.upMbps = Int(upMbps.trimmingCharacters(in: .whitespaces))
        node.downMbps = Int(downMbps.trimmingCharacters(in: .whitespaces))
        node.obfsType = nonEmpty(obfsType)
        node.obfsPassword = nonEmpty(obfsPassword)
        node.mieruTransport = nonEmpty(mieruTransport)
        node.mieruMultiplexing = nonEmpty(mieruMultiplexing)
        node.congestionControl = nonEmpty(congestionControl)
        node.udpRelayMode = nonEmpty(udpRelayMode)
        node.plugin = nonEmpty(plugin)
        node.pluginOpts = nonEmpty(pluginOpts)
        if let testResult {
            node.lastLatencyMs = testResult.latencyMs
            node.lastExitIP = testResult.exitIP
            node.lastCountryCode = testResult.countryCode
        }
        return node
    }

    private func parsedALPNList() -> [String]? {
        let items = alpnText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return items.isEmpty ? nil : items
    }

    private func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func runDraftTest() {
        errorMessage = nil
        testResult = nil
        testError = nil
        do {
            let draftNode = try buildNode()
            testTask?.cancel()
            isTesting = true
            testTask = Task {
                let result = await SingBoxManager.shared.testNodeDetailed(draftNode)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    isTesting = false
                    switch result {
                    case .success(let info):
                        testResult = info
                        testError = nil
                    case .failure(let diag):
                        testResult = nil
                        testError = diag
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        do {
            let node = try buildNode()
            onSave(node)
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}
