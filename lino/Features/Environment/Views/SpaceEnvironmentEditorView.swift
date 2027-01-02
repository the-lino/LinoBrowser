import SwiftUI

/// Standalone per-Space proxy binding row, usable independently of fingerprint isolation.
struct SpaceProxyPickerRow: View {
    @Binding var settings: SpaceEnvironmentSettings
    var showsManageButton: Bool = true

    @ObservedObject private var store = SettingsStore.shared
    @EnvironmentObject private var dialogManager: DialogManager

    @State private var isTestingConnection = false
    @State private var connectionResult: ProxyConnectionTestResult?
    @State private var connectionError: ProxyDiagnosticError?
    @State private var connectionTestTask: Task<Void, Never>?

    @Environment(\.theme) private var theme

    private var proxyStatusSubtitle: String? {
        connectionError?.shortSummary
    }

    private var connectionHelpText: String {
        if let result = connectionResult {
            return "\(result.exitIP) (\(result.countryCode ?? "?"))"
                + (result.timezone.map { " · \($0)" } ?? "")
                + " · \(String(result.latencyMs)) ms"
        }
        if let error = connectionError {
            return error.shortSummary
        }
        return "Test Connection"
    }

    private var connectionButtonTint: Color? {
        if connectionResult != nil {
            return .green
        }
        if connectionError != nil {
            return theme.destructive
        }
        return nil
    }

    private var allSubscriptionNodes: [ProxyNode] {
        let customIDs = Set(store.customProxyNodes.map(\.id))
        return store.proxySubscriptions.flatMap(\.nodes).filter { !customIDs.contains($0.id) }
    }

    private var chainProfiles: [SavedProxyProfile] {
        store.savedProxies.filter { $0.preHop != nil }
    }

    var body: some View {
        SettingsRow(
            title: L10n.string("Proxy"),
            subtitle: proxyStatusSubtitle,
            isLocalized: false
        ) {
            HStack(spacing: 6) {
                Picker("", selection: proxyModeSelection) {
                    Text("System Proxy").tag(ProxyModeTag.system)
                    Text("Direct (Bypass System Proxy)").tag(ProxyModeTag.directNormal)
                    Text("Direct (Bypass System & TUN)").tag(ProxyModeTag.directBypass)

                    if !store.customProxyNodes.isEmpty {
                        Divider()
                        ForEach(store.customProxyNodes) { node in
                            Text("\(node.protocolBadge): \(node.name)")
                                .tag(ProxyModeTag.customNode(node.id))
                        }
                    }

                    if !chainProfiles.isEmpty {
                        Divider()
                        ForEach(chainProfiles) { profile in
                            Text(L10n.format("Chain: %@", profile.name))
                                .tag(ProxyModeTag.saved(profile.id))
                        }
                    }

                    if !allSubscriptionNodes.isEmpty {
                        Divider()
                        ForEach(allSubscriptionNodes) { node in
                            Text("\(node.protocolBadge): \(node.name)")
                                .tag(ProxyModeTag.node(node.id))
                        }
                    }

                    if case .node(let inlineNode) = settings.proxyBinding,
                       !allSubscriptionNodes.contains(where: { $0.id == inlineNode.id })
                    {
                        Divider()
                        Text("\(inlineNode.protocolBadge): \(inlineNode.name)")
                            .tag(ProxyModeTag.node(inlineNode.id))
                    }

                    Divider()
                    Text("New SOCKS5 Proxy...").tag(ProxyModeTag.createNew(.socks5))
                    Text("New HTTP / HTTPS Proxy...").tag(ProxyModeTag.createNew(.http))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .truncationMode(.tail)
                .layoutPriority(-1)

                if canEditSelectedNode {
                    SettingsInlineIconButton(
                        systemName: "pencil",
                        helpText: "Edit Proxy Node",
                        size: 28
                    ) {
                        openEditorForSelectedNode()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }

                if let result = connectionResult, !isTestingConnection {
                    let prefix = result.countryCode.map { "\($0) · " } ?? ""
                    Text("\(prefix)\(result.latencyMs) ms")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(result.latencyMs < 400 ? .green : .orange)
                        .help(connectionHelpText)
                        .fixedSize()
                        .layoutPriority(1)
                }

                if isTestingConnection {
                    ProgressView()
                        .scaleEffect(0.55)
                        .frame(width: 28, height: 28)
                        .background(
                            ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.mutedBackground.opacity(0.8))
                        )
                        .clipShape(ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous))
                        .fixedSize()
                        .layoutPriority(1)
                } else {
                    SettingsInlineIconButton(
                        systemName: "antenna.radiowaves.left.and.right",
                        helpText: connectionHelpText,
                        tint: connectionButtonTint,
                        size: 28
                    ) {
                        runConnectionTest()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }

                if showsManageButton {
                    LinoButton(label: "Manage...", variant: .secondary, size: .sm, height: 28) {
                        openProxiesSettings()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }
            }
        }
        .onChange(of: settings.proxyBinding) { _, _ in
            connectionTestTask?.cancel()
            isTestingConnection = false
            if settings.resolvedProxyTimezone != nil || settings.resolvedProxyCountryCode != nil {
                var next = settings
                next.resolvedProxyTimezone = nil
                next.resolvedProxyCountryCode = nil
                settings = next
            }
            connectionResult = nil
            connectionError = nil
            if settings.isIsolationEnabled {
                runConnectionTest()
            }
        }
        .onDisappear {
            connectionTestTask?.cancel()
            connectionTestTask = nil
            isTestingConnection = false
        }
    }

    private var canEditSelectedNode: Bool {
        switch settings.proxyBinding {
        case .customNode(let id):
            return store.customProxyNodes.contains { $0.id == id }
        case .node(let node):
            return !allSubscriptionNodes.contains { $0.id == node.id }
        default:
            return false
        }
    }

    private func openEditorForSelectedNode() {
        switch settings.proxyBinding {
        case .customNode(let id):
            if let node = store.customProxyNodes.first(where: { $0.id == id }) {
                dialogManager.show { dlgID in
                    ProxyNodeEditorSheet(
                        node: node,
                        onDismiss: { dialogManager.dismiss(id: dlgID) }
                    ) { updated in
                        if let idx = store.customProxyNodes.firstIndex(where: { $0.id == updated.id }) {
                            store.customProxyNodes[idx] = updated
                        }
                    }
                }
            }
        case .node(let node):
            dialogManager.show { dlgID in
                ProxyNodeEditorSheet(
                    node: node,
                    onDismiss: { dialogManager.dismiss(id: dlgID) }
                ) { updated in
                    settings.proxyBinding = .node(updated)
                }
            }
        default:
            break
        }
    }

    private enum ProxyModeTag: Hashable {
        case system
        case directNormal
        case directBypass
        case customNode(UUID)
        case saved(UUID)
        case node(UUID)
        case createNew(ProxyNodeEditorSheet.ProtocolChoice)
    }

    private var proxyModeSelection: Binding<ProxyModeTag> {
        Binding(
            get: {
                switch settings.proxyBinding {
                case .system:
                    return .system
                case .direct(let bypass):
                    return bypass ? .directBypass : .directNormal
                case .customNode(let id):
                    return store.customProxyNodes.contains(where: { $0.id == id }) ? .customNode(id) : .system
                case .savedProxy(let id):
                    return chainProfiles.contains(where: { $0.id == id }) ? .saved(id) : .system
                case .node(let node):
                    return .node(node.id)
                }
            },
            set: { tag in
                if case .createNew(let choice) = tag {
                    dialogManager.show { dlgID in
                        ProxyNodeEditorSheet(
                            initialChoice: choice,
                            primaryButtonLabel: L10n.string("Save & Use"),
                            onDismiss: { dialogManager.dismiss(id: dlgID) }
                        ) { node in
                            store.customProxyNodes.append(node)
                            settings.proxyBinding = .customNode(node.id)
                        }
                    }
                    return
                }
                connectionResult = nil
                connectionError = nil
                var next = settings
                next.resolvedProxyTimezone = nil
                next.resolvedProxyCountryCode = nil
                switch tag {
                case .system:
                    next.proxyBinding = .system
                case .directNormal:
                    next.proxyBinding = .direct(bypassSystemProxy: false)
                case .directBypass:
                    next.proxyBinding = .direct(bypassSystemProxy: true)
                case .customNode(let id):
                    next.proxyBinding = .customNode(id)
                case .saved(let id):
                    next.proxyBinding = .savedProxy(id)
                case .node(let id):
                    if let matched = allSubscriptionNodes.first(where: { $0.id == id }) {
                        next.proxyBinding = .node(matched)
                    } else if case .node(let inlineNode) = settings.proxyBinding, inlineNode.id == id {
                        next.proxyBinding = .node(inlineNode)
                    }
                case .createNew:
                    break
                }
                settings = next
            }
        )
    }

    private func runConnectionTest() {
        connectionTestTask?.cancel()
        isTestingConnection = true
        connectionResult = nil
        connectionError = nil
        let binding = settings.proxyBinding
        let customNodes = store.customProxyNodes
        let saved = store.savedProxies

        connectionTestTask = Task {
            let result = await SingBoxManager.shared.testConnectionDetailed(
                for: binding,
                customNodes: customNodes,
                savedProxies: saved
            )
            await MainActor.run {
                guard !Task.isCancelled, settings.proxyBinding == binding else { return }
                isTestingConnection = false
                switch result {
                case .success(let info):
                    connectionResult = info
                    connectionError = nil
                    var next = settings
                    next.resolvedProxyTimezone = info.timezone
                    next.resolvedProxyCountryCode = info.countryCode
                    settings = next
                case .failure(let diag):
                    connectionResult = nil
                    connectionError = diag
                }
            }
        }
    }
}

struct SpaceEnvironmentEditorView: View {
    @Binding var settings: SpaceEnvironmentSettings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRow(title: "Mac Hardware") {
                Picker("", selection: $settings.devicePresetId) {
                    ForEach(MacDevicePreset.allPresets) { preset in
                        Text(preset.displayName).tag(preset.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsRow(title: "Timezone") {
                Picker("", selection: timezoneSelection) {
                    Text("Follow Proxy").tag(TimezoneSelectionTag.followProxy)
                    Text("System Default").tag(TimezoneSelectionTag.system)
                    Divider()
                    Text("America/New_York").tag(TimezoneSelectionTag.custom("America/New_York"))
                    Text("America/Los_Angeles").tag(TimezoneSelectionTag.custom("America/Los_Angeles"))
                    Text("Europe/London").tag(TimezoneSelectionTag.custom("Europe/London"))
                    Text("Europe/Berlin").tag(TimezoneSelectionTag.custom("Europe/Berlin"))
                    Text("Asia/Tokyo").tag(TimezoneSelectionTag.custom("Asia/Tokyo"))
                    Text("Asia/Singapore").tag(TimezoneSelectionTag.custom("Asia/Singapore"))
                    Text("Asia/Hong_Kong").tag(TimezoneSelectionTag.custom("Asia/Hong_Kong"))
                    Text("Asia/Shanghai").tag(TimezoneSelectionTag.custom("Asia/Shanghai"))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsRow(title: "Language") {
                Picker("", selection: languageSelection) {
                    Text("Match IP").tag(LanguageSelectionTag.followTimezone)
                    Text("System Default").tag(LanguageSelectionTag.system)
                    Divider()
                    Text("English (US)").tag(LanguageSelectionTag.custom(["en-US", "en"]))
                    Text("English (UK)").tag(LanguageSelectionTag.custom(["en-GB", "en-US", "en"]))
                    Text("Japanese (ja-JP)").tag(LanguageSelectionTag.custom(["ja-JP", "ja", "en-US"]))
                    Text("Korean (ko-KR)").tag(LanguageSelectionTag.custom(["ko-KR", "ko", "en-US"]))
                    Text("Chinese Simplified (zh-CN)").tag(LanguageSelectionTag.custom(["zh-CN", "zh", "en-US"]))
                    Text("Chinese Traditional (zh-TW)").tag(LanguageSelectionTag.custom(["zh-TW", "zh-HK", "zh"]))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsToggleRow(title: "Ephemeral space", isOn: $settings.isEphemeral)
            SettingsToggleRow(title: "Isolate system fonts", isOn: $settings.fontIsolationEnabled)
            SettingsToggleRow(title: "Prevent WebRTC IP leak", isOn: $settings.preventWebRTCLeak)
        }
    }

    private enum TimezoneSelectionTag: Hashable {
        case followProxy
        case system
        case custom(String)
    }

    private var timezoneSelection: Binding<TimezoneSelectionTag> {
        Binding(
            get: {
                switch settings.timezoneMode {
                case .followProxy: return .followProxy
                case .system: return .system
                case .custom(let tz): return .custom(tz)
                }
            },
            set: { tag in
                switch tag {
                case .followProxy: settings.timezoneMode = .followProxy
                case .system: settings.timezoneMode = .system
                case .custom(let tz): settings.timezoneMode = .custom(tz)
                }
            }
        )
    }

    private enum LanguageSelectionTag: Hashable {
        case followTimezone
        case system
        case custom([String])
    }

    private var languageSelection: Binding<LanguageSelectionTag> {
        Binding(
            get: {
                switch settings.languageMode {
                case .followTimezone: return .followTimezone
                case .system: return .system
                case .custom(let langs): return .custom(langs)
                }
            },
            set: { tag in
                switch tag {
                case .followTimezone: settings.languageMode = .followTimezone
                case .system: settings.languageMode = .system
                case .custom(let langs): settings.languageMode = .custom(langs)
                }
            }
        )
    }
}

struct IsolatedEnvironmentSection: View {
    @Binding var settings: SpaceEnvironmentSettings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SpaceProxyPickerRow(settings: $settings, showsManageButton: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme.mutedBackground.opacity(0.6))
                .cornerRadius(8)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(theme.border, lineWidth: 0.5)
                }
                .padding(.top, 10)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer.and.macbook")
                        .font(.system(size: 12))
                        .foregroundColor(theme.mutedForeground)
                    Text("Isolated Environment")
                        .font(.system(size: 13))
                        .foregroundColor(theme.foreground)
                    Spacer()
                    Toggle(
                        "",
                        isOn: $settings.isIsolationEnabled.animation(
                            .spring(response: 0.28, dampingFraction: 0.88)
                        )
                    )
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme.mutedBackground.opacity(0.6))
                .cornerRadius(8)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(theme.border, lineWidth: 0.5)
                }

                SpaceEnvironmentEditorView(settings: $settings)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 2)
                    .frame(height: settings.isIsolationEnabled ? 228 : 0, alignment: .top)
                    .opacity(settings.isIsolationEnabled ? 1 : 0)
                    .clipped()
                    .allowsHitTesting(settings.isIsolationEnabled)
                    .padding(.top, settings.isIsolationEnabled ? 8 : 0)
                    .padding(.bottom, settings.isIsolationEnabled ? 10 : 0)
            }
        }
    }
}
