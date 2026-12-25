import AppKit
import SwiftUI
import UniformTypeIdentifiers

// swiftlint:disable type_body_length
struct ProxiesSettingsView: View {
    private enum SectionTab: String, CaseIterable, Identifiable {
        case nodes
        case chains
        case bypass

        var id: String { rawValue }

        var title: String {
            switch self {
            case .nodes: return L10n.string("Nodes")
            case .chains: return L10n.string("Chains")
            case .bypass: return L10n.string("Bypass")
            }
        }

        var symbol: String {
            switch self {
            case .nodes: return "server.rack"
            case .chains: return "link"
            case .bypass: return "arrow.triangle.branch"
            }
        }
    }

    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @EnvironmentObject private var dialogManager: DialogManager

    @State private var activeTab: SectionTab = .nodes
    @State private var searchQuery = ""
    @State private var showAddMenu = false

    @State private var testingNodeIDs: Set<UUID> = []
    @State private var nodeErrors: [UUID: ProxyDiagnosticError] = [:]
    @State private var testingChainIDs: Set<UUID> = []
    @State private var chainResults: [UUID: ProxyConnectionTestResult] = [:]
    @State private var chainErrors: [UUID: ProxyDiagnosticError] = [:]

    @State private var refreshingSubIDs: Set<UUID> = []
    @State private var collapsedSubIDs: Set<UUID> = []
    @State private var renamingSubID: UUID?
    @State private var renamingSubDraft = ""
    @State private var testingSubID: UUID?
    @State private var batchTask: Task<Void, Never>?

    @State private var newBypassRuleInput = ""

    private static let relativeDateFormatter = RelativeDateTimeFormatter()

    private var customNodeIDs: Set<UUID> {
        Set(store.customProxyNodes.map(\.id))
    }

    private var filteredCustomNodes: [ProxyNode] {
        filterNodes(store.customProxyNodes)
    }

    private var totalNodeCount: Int {
        let ids = customNodeIDs
        return store.customProxyNodes.count
            + store.proxySubscriptions.reduce(0) { $0 + $1.nodes.lazy.filter { !ids.contains($0.id) }.count }
    }

    private var chainProfiles: [SavedProxyProfile] {
        store.savedProxies.filter { $0.preHop != nil }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left section switcher
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(SectionTab.allCases) { tab in
                        ProxySectionSidebarItem(
                            symbol: tab.symbol,
                            title: tab.title,
                            isSelected: activeTab == tab
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                activeTab = tab
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 174)

            Rectangle()
                .fill(theme.foreground.opacity(0.07))
                .frame(width: 1)

            // Right details
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if activeTab != .bypass {
                        topNavigationBar
                    }

                    switch activeTab {
                    case .nodes:
                        unifiedNodesTabContent
                    case .chains:
                        chainsTabContent
                    case .bypass:
                        bypassTabContent
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onChange(of: activeTab) { _, _ in
            searchQuery = ""
        }
        .onDisappear {
            batchTask?.cancel()
        }
    }

    // MARK: - Dialog Presentation

    private func presentNewNode(_ choice: ProxyNodeEditorSheet.ProtocolChoice) {
        dialogManager.show { id in
            ProxyNodeEditorSheet(
                initialChoice: choice,
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { node in
                store.customProxyNodes.append(node)
                toastManager.show(L10n.string("Proxy node added"), icon: .system("network"))
            }
        }
    }

    private func presentEditNode(_ node: ProxyNode) {
        dialogManager.show { id in
            ProxyNodeEditorSheet(
                node: node,
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { updated in
                if let idx = store.customProxyNodes.firstIndex(where: { $0.id == updated.id }) {
                    store.customProxyNodes[idx] = updated
                    toastManager.show(L10n.string("Proxy node updated"), icon: .system("checkmark.circle"))
                }
            }
        }
    }

    private func presentBulkImport() {
        dialogManager.show { id in
            ProxyBulkImportSheet(
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { nodes in
                store.customProxyNodes.append(contentsOf: nodes)
                toastManager.show(
                    L10n.format("Imported %lld proxy nodes", nodes.count),
                    icon: .system("tray.and.arrow.down")
                )
            }
        }
    }

    private func presentAddSubscription() {
        dialogManager.show { id in
            AddSubscriptionSheet(
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { sub in
                store.proxySubscriptions.append(sub)
                toastManager.show(
                    L10n.format("Added subscription (%lld nodes)", sub.nodes.count),
                    icon: .system("arrow.triangle.2.circlepath")
                )
            }
        }
    }

    private func presentNewChain() {
        dialogManager.show { id in
            ProxyChainEditorSheet(
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { chain in
                store.savedProxies.append(chain)
                toastManager.show(L10n.string("Proxy chain created"), icon: .system("link"))
            }
        }
    }

    private func presentEditChain(_ chain: SavedProxyProfile) {
        dialogManager.show { id in
            ProxyChainEditorSheet(
                profile: chain,
                onDismiss: { dialogManager.dismiss(id: id) }
            ) { updated in
                if let idx = store.savedProxies.firstIndex(where: { $0.id == updated.id }) {
                    store.savedProxies[idx] = updated
                    toastManager.show(L10n.string("Proxy chain updated"), icon: .system("checkmark.circle"))
                }
            }
        }
    }

    // MARK: - Top Bar

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            Text(activeTab.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.foreground)

            Spacer()

            switch activeTab {
            case .nodes:
                if totalNodeCount > 5 {
                    LinoInput(
                        text: $searchQuery,
                        placeholder: "Filter nodes...",
                        size: .sm,
                        leadingIcon: "magnifyingglass",
                        height: 30
                    )
                    .frame(width: 190)
                }

                addNodeActionButton
            case .chains:
                LinoButton(
                    label: "New Chain",
                    size: .sm,
                    isDisabled: totalNodeCount == 0,
                    leadingIcon: "plus",
                    height: 30,
                    action: { presentNewChain() }
                )
            case .bypass:
                EmptyView()
            }
        }
    }

    private var addNodeActionButton: some View {
        LinoButton(
            label: "Add",
            size: .sm,
            leadingIcon: "plus",
            trailingIcon: "chevron.down",
            height: 30
        ) {
            showAddMenu.toggle()
        }
        .popover(isPresented: $showAddMenu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                addMenuOption(
                    icon: "plus.circle",
                    title: L10n.string("New Node"),
                    subtitle: L10n.string("SOCKS5, HTTP/HTTPS, VLESS, etc.")
                ) {
                    showAddMenu = false
                    presentNewNode(.socks5)
                }

                addMenuOption(
                    icon: "square.and.arrow.down",
                    title: L10n.string("Bulk Import"),
                    subtitle: L10n.string("Paste links, host:port:user:pass, YAML, or JSON")
                ) {
                    showAddMenu = false
                    presentBulkImport()
                }

                addMenuOption(
                    icon: "link.badge.plus",
                    title: L10n.string("Add Subscription"),
                    subtitle: L10n.string("Remote subscription URL or local file")
                ) {
                    showAddMenu = false
                    presentAddSubscription()
                }
            }
            .padding(6)
            .frame(width: 248)
            .withTheme()
        }
    }

    private func addMenuOption(
        icon: String,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        ProxyMenuOptionRow(icon: icon, title: title, subtitle: subtitle, action: action)
    }

    // MARK: - Tab 1: Unified Nodes (Manual + Subscriptions)

    @ViewBuilder
    private var unifiedNodesTabContent: some View {
        if store.customProxyNodes.isEmpty && store.proxySubscriptions.isEmpty {
            emptyStateCard(
                icon: "network",
                title: L10n.string("No proxy nodes yet"),
                subtitle: L10n.string("Add a SOCKS5 / HTTP proxy, paste links in bulk, or import a subscription.")
            ) {
                HStack(spacing: 8) {
                    LinoButton(label: "Add SOCKS5", variant: .secondary, size: .sm) {
                        presentNewNode(.socks5)
                    }
                    LinoButton(label: "Add HTTP / HTTPS", variant: .secondary, size: .sm) {
                        presentNewNode(.http)
                    }
                    LinoButton(label: "Add Subscription", variant: .outline, size: .sm) {
                        presentAddSubscription()
                    }
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                if !store.customProxyNodes.isEmpty {
                    manualNodesGroupCard
                }

                ForEach(store.proxySubscriptions) { sub in
                    subscriptionGroupCard(sub)
                }
            }
        }
    }

    private var manualNodesGroupCard: some View {
        let visibleNodes = filteredCustomNodes

        return VStack(alignment: .leading, spacing: 6) {
            if !store.proxySubscriptions.isEmpty {
                Text("Manual Nodes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)
                    .padding(.horizontal, 4)
            }

            if visibleNodes.isEmpty {
                Text("No nodes match your filter.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .padding(.vertical, 8)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(visibleNodes.enumerated()), id: \.element.id) { index, node in
                        if index > 0 {
                            tableDivider
                                .padding(.leading, 12)
                        }
                        customNodeRow(node)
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

    private func customNodeRow(_ node: ProxyNode) -> some View {
        let isTesting = testingNodeIDs.contains(node.id)
        let diagError = nodeErrors[node.id]

        return HStack(spacing: 10) {
            protocolBadge(node.protocolBadge)

            Text(node.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
                .help(node.endpointSummary)

            Spacer(minLength: 8)

            nodeMetricBadge(node: node, isTesting: isTesting, error: diagError)

            SettingsInlineIconButton(
                systemName: "antenna.radiowaves.left.and.right",
                helpText: "Test Connection",
                isDisabled: isTesting
            ) {
                testSingleCustomNode(node)
            }

            rowOverflowMenu {
                Button {
                    presentEditNode(node)
                } label: {
                    Label(L10n.string("Edit Node"), systemImage: "pencil")
                }

                Button {
                    copyNodeLink(node)
                } label: {
                    Label(L10n.string("Copy Share Link"), systemImage: "doc.on.doc")
                }

                Button {
                    var copy = node
                    copy.id = UUID()
                    copy.name = "\(node.name) Copy"
                    copy.lastLatencyMs = nil
                    copy.lastExitIP = nil
                    copy.lastCountryCode = nil
                    store.customProxyNodes.append(copy)
                    toastManager.show(L10n.string("Node duplicated"), icon: .system("plus.square.on.square"))
                } label: {
                    Label(L10n.string("Duplicate Node"), systemImage: "plus.square.on.square")
                }

                Divider()

                Button(role: .destructive) {
                    store.customProxyNodes.removeAll { $0.id == node.id }
                    nodeErrors.removeValue(forKey: node.id)
                } label: {
                    Label(L10n.string("Delete Node"), systemImage: "trash")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func subscriptionGroupCard(_ sub: ProxySubscription) -> some View {
        let isCollapsed = collapsedSubIDs.contains(sub.id)
        let isRefreshing = refreshingSubIDs.contains(sub.id)
        let isBatchTestingThis = testingSubID == sub.id
        let ids = customNodeIDs
        let visibleNodes = filterNodes(sub.nodes).filter { !ids.contains($0.id) }

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        if isCollapsed {
                            collapsedSubIDs.remove(sub.id)
                        } else {
                            collapsedSubIDs.insert(sub.id)
                        }
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if renamingSubID == sub.id {
                    TextField("", text: $renamingSubDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .frame(width: 180)
                        .onSubmit { commitRenameSubscription(sub.id) }

                    LinoButton(label: "Save", size: .sm) {
                        commitRenameSubscription(sub.id)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(sub.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)

                        Text("\(sub.nodes.count)")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.mutedForeground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(theme.foreground.opacity(0.06))
                            )

                        if !isCollapsed, let updated = sub.lastUpdated {
                            Text(L10n.format("Updated %@", Self.formattedRelativeDate(updated)))
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.mutedForeground.opacity(0.8))
                        }
                    }
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                if isBatchTestingThis {
                    LinoButton(label: "Stop", variant: .secondary, size: .sm) {
                        batchTask?.cancel()
                        testingSubID = nil
                    }
                }

                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else if sub.sourceURL != "manual" {
                    SettingsInlineIconButton(
                        systemName: "arrow.clockwise",
                        helpText: "Refresh Subscription"
                    ) {
                        refreshSubscription(sub)
                    }
                }

                rowOverflowMenu {
                    if !isBatchTestingThis, !sub.nodes.isEmpty {
                        Button {
                            runSubscriptionLatencyTest(sub)
                        } label: {
                            Label(L10n.string("Test All Nodes in Subscription"), systemImage: "speedometer")
                        }
                    }

                    Button {
                        renamingSubID = sub.id
                        renamingSubDraft = sub.name
                    } label: {
                        Label(L10n.string("Rename Subscription"), systemImage: "pencil")
                    }

                    Divider()

                    Button(role: .destructive) {
                        store.proxySubscriptions.removeAll { $0.id == sub.id }
                    } label: {
                        Label(L10n.string("Remove Subscription"), systemImage: "trash")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if !isCollapsed {
                tableDivider

                if visibleNodes.isEmpty {
                    Text("No nodes match your filter.")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visibleNodes.enumerated()), id: \.element.id) { index, node in
                            if index > 0 {
                                tableDivider
                                    .padding(.leading, 12)
                            }
                            SubscriptionNodeRow(
                                node: node,
                                isTesting: testingNodeIDs.contains(node.id),
                                error: nodeErrors[node.id],
                                onTest: { testSingleSubscriptionNode(node, subscriptionId: sub.id) },
                                onCopyLink: { copyNodeLink(node) },
                                onSaveCopy: {
                                    var copy = node
                                    copy.id = UUID()
                                    store.customProxyNodes.append(copy)
                                    toastManager.show(L10n.string("Saved copy to Custom Nodes"), icon: .system("checkmark.circle"))
                                }
                            )
                            .equatable()
                        }
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.35))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private static func formattedRelativeDate(_ date: Date) -> String {
        Self.relativeDateFormatter.locale = LocalizationManager.shared.locale
        return Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    // MARK: - Tab 2: Chains

    @ViewBuilder
    private var chainsTabContent: some View {
        if chainProfiles.isEmpty {
            emptyStateCard(
                icon: "link",
                title: L10n.string("No proxy chains yet"),
                subtitle: L10n.string("Chain two nodes: traffic goes through an Entry relay, then exits from a Landing node.")
            ) {
                LinoButton(
                    label: "New Chain",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: totalNodeCount == 0
                ) {
                    presentNewChain()
                }
            }
        } else {
            VStack(spacing: 6) {
                ForEach(chainProfiles) { chain in
                    chainRow(chain)
                }
            }
        }
    }

    private func chainRow(_ chain: SavedProxyProfile) -> some View {
        let isTesting = testingChainIDs.contains(chain.id)
        let entryLabel = resolvedPreHopLabel(chain.preHop)

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(chain.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.foreground)

                HStack(spacing: 6) {
                    Text(entryLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(theme.foreground.opacity(0.06)))

                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)

                    Text("\(chain.primaryNode.protocolBadge) · \(chain.primaryNode.name)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.foreground.opacity(0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(theme.accent.opacity(0.12)))
                }
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isTesting {
                ProgressView()
                    .scaleEffect(0.55)
                    .frame(width: 20, height: 20)
            } else if let result = chainResults[chain.id] {
                Text("\(result.countryCode ?? "OK") · \(result.latencyMs) ms")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(result.latencyMs < 400 ? .green : .orange)
                    .help(result.exitIP)
            } else if let err = chainErrors[chain.id] {
                Text("Failed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.destructive)
                    .help(err.shortSummary)
            }

            SettingsInlineIconButton(
                systemName: "antenna.radiowaves.left.and.right",
                helpText: "Test Chain",
                isDisabled: isTesting
            ) {
                testChain(chain)
            }

            rowOverflowMenu {
                Button {
                    presentEditChain(chain)
                } label: {
                    Label(L10n.string("Edit Chain"), systemImage: "pencil")
                }

                Divider()

                Button(role: .destructive) {
                    store.savedProxies.removeAll { $0.id == chain.id }
                } label: {
                    Label(L10n.string("Delete Chain"), systemImage: "trash")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.45))
        )
    }

    // MARK: - Tab 3: Bypass

    private var bypassTabContent: some View {
        let canAddRule = !newBypassRuleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 20) {
            SettingsCard(header: "Custom Bypass Domains & IP CIDRs") {
                HStack(spacing: 8) {
                    LinoInput(
                        text: $newBypassRuleInput,
                        placeholder: "e.g. *.internal.company, 192.168.50.0/24",
                        size: .sm,
                        leadingIcon: "globe",
                        height: 30,
                        onSubmit: addBypassRule
                    )

                    LinoButton(
                        label: "Add",
                        variant: canAddRule ? .default : .secondary,
                        size: .sm,
                        isDisabled: !canAddRule,
                        height: 30,
                        action: addBypassRule
                    )
                }

                if store.proxyBypassRules.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(theme.foreground.opacity(0.28))

                        Text("No custom bypass rules added.")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else {
                    VStack(spacing: 6) {
                        ForEach(store.proxyBypassRules, id: \.self) { rule in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(theme.accent.opacity(0.55))
                                    .frame(width: 5, height: 5)

                                Text(rule)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(theme.foreground)
                                Spacer()
                                SettingsInlineIconButton(systemName: "xmark") {
                                    store.proxyBypassRules.removeAll { $0 == rule }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.45))
                            )
                        }
                    }
                }
            }

            SettingsCard(showDivider: false) {
                SettingsToggleRow(
                    title: "Bypass local & private networks",
                    subtitle: "localhost, 127.0.0.1, private LAN ranges, and *.local always connect directly.",
                    isOn: $store.proxyBypassLocalNetworks
                )
            }
        }
    }

    // MARK: - Visual Primitives

    private var tableDivider: some View {
        Divider()
            .overlay(Color(.separatorColor).opacity(0.35))
    }

    private func emptyStateCard<Actions: View>(
        icon: String,
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(theme.foreground.opacity(0.32))

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .multilineTextAlignment(.center)
            }

            actions()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private func rowOverflowMenu<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.string("More Actions"))
    }

    private func protocolBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .frame(minWidth: 44)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(theme.accent.opacity(0.09))
            )
    }

    @ViewBuilder
    private func nodeMetricBadge(node: ProxyNode, isTesting: Bool, error: ProxyDiagnosticError?) -> some View {
        if isTesting {
            ProgressView()
                .scaleEffect(0.55)
                .frame(width: 20, height: 20)
        } else if let error {
            Text("Failed")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.destructive)
                .help(error.shortSummary)
        } else if let ms = node.lastLatencyMs {
            if ms < 0 {
                Text("Failed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.destructive)
            } else {
                let prefix = node.lastCountryCode.map { "\($0) · " } ?? ""
                Text("\(prefix)\(String(ms)) ms")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(ms < 400 ? .green : .orange)
                    .help(node.lastExitIP ?? "\(String(ms)) ms")
            }
        }
    }

    private func resolvedPreHopLabel(_ ref: PreHopProxyReference?) -> String {
        switch ref {
        case .customNode(let id):
            if let node = store.customProxyNodes.first(where: { $0.id == id }) {
                return "\(node.protocolBadge) · \(node.name)"
            }
            return L10n.string("Deleted Node")
        case .subscriptionNode(let node):
            return "\(node.protocolBadge) · \(node.name)"
        case .savedProxy(let id):
            return store.savedProxies.first(where: { $0.id == id })?.name ?? L10n.string("Deleted Chain")
        case .customSingBoxJSON:
            return L10n.string("Custom JSON")
        case .none:
            return L10n.string("Direct")
        }
    }

    private func filterNodes(_ nodes: [ProxyNode]) -> [ProxyNode] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nodes }
        return nodes.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.server.localizedCaseInsensitiveContains(query)
                || $0.protocolBadge.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: - Actions

    private func copyNodeLink(_ node: ProxyNode) {
        let link = ProxyLinkSerializer.serialize(node)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        toastManager.show(L10n.string("Proxy link copied"), icon: .system("doc.on.doc"))
    }

    private func addBypassRule() {
        let cleaned = newBypassRuleInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        if !store.proxyBypassRules.contains(cleaned) {
            store.proxyBypassRules.append(cleaned)
        }
        newBypassRuleInput = ""
    }

    private func commitRenameSubscription(_ id: UUID) {
        let trimmed = renamingSubDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let idx = store.proxySubscriptions.firstIndex(where: { $0.id == id }) {
            store.proxySubscriptions[idx].name = trimmed
        }
        renamingSubID = nil
    }

    private func refreshSubscription(_ sub: ProxySubscription) {
        refreshingSubIDs.insert(sub.id)
        Task {
            do {
                let fetched = try await ProxySubscriptionParser.fetchAndParse(
                    urlString: sub.sourceURL,
                    isLocalFile: sub.isLocalFile
                )
                await MainActor.run {
                    refreshingSubIDs.remove(sub.id)
                    if let idx = store.proxySubscriptions.firstIndex(where: { $0.id == sub.id }) {
                        store.proxySubscriptions[idx].nodes = fetched
                        store.proxySubscriptions[idx].lastUpdated = Date()
                    }
                    toastManager.show(
                        L10n.format("Updated %@ (%lld nodes)", sub.name, fetched.count),
                        icon: .system("arrow.clockwise")
                    )
                }
            } catch {
                await MainActor.run {
                    refreshingSubIDs.remove(sub.id)
                    toastManager.show(error.localizedDescription, icon: .system("exclamationmark.triangle"))
                }
            }
        }
    }

    private func testSingleCustomNode(_ node: ProxyNode) {
        testingNodeIDs.insert(node.id)
        nodeErrors.removeValue(forKey: node.id)
        Task {
            let result = await SingBoxManager.shared.testNodeDetailed(node)
            await MainActor.run {
                testingNodeIDs.remove(node.id)
                switch result {
                case .success(let info):
                    if let idx = store.customProxyNodes.firstIndex(where: { $0.id == node.id }) {
                        var updated = store.customProxyNodes[idx]
                        updated.lastLatencyMs = info.latencyMs
                        updated.lastExitIP = info.exitIP.isEmpty ? nil : info.exitIP
                        updated.lastCountryCode = info.countryCode
                        store.customProxyNodes[idx] = updated
                    }
                case .failure(let diag):
                    nodeErrors[node.id] = diag
                    if let idx = store.customProxyNodes.firstIndex(where: { $0.id == node.id }) {
                        store.customProxyNodes[idx].lastLatencyMs = -1
                    }
                }
            }
        }
    }

    private func testSingleSubscriptionNode(_ node: ProxyNode, subscriptionId: UUID) {
        testingNodeIDs.insert(node.id)
        nodeErrors.removeValue(forKey: node.id)
        Task {
            let result = await SingBoxManager.shared.testNodeDetailed(node)
            await MainActor.run {
                testingNodeIDs.remove(node.id)
                switch result {
                case .success(let info):
                    if let sIdx = store.proxySubscriptions.firstIndex(where: { $0.id == subscriptionId }),
                       let nIdx = store.proxySubscriptions[sIdx].nodes.firstIndex(where: { $0.id == node.id })
                    {
                        var updated = store.proxySubscriptions[sIdx].nodes[nIdx]
                        updated.lastLatencyMs = info.latencyMs
                        updated.lastExitIP = info.exitIP.isEmpty ? nil : info.exitIP
                        updated.lastCountryCode = info.countryCode
                        store.proxySubscriptions[sIdx].nodes[nIdx] = updated
                    }
                case .failure(let diag):
                    nodeErrors[node.id] = diag
                    if let sIdx = store.proxySubscriptions.firstIndex(where: { $0.id == subscriptionId }),
                       let nIdx = store.proxySubscriptions[sIdx].nodes.firstIndex(where: { $0.id == node.id })
                    {
                        store.proxySubscriptions[sIdx].nodes[nIdx].lastLatencyMs = -1
                    }
                }
            }
        }
    }

    private func testChain(_ chain: SavedProxyProfile) {
        testingChainIDs.insert(chain.id)
        chainErrors.removeValue(forKey: chain.id)
        let customNodes = store.customProxyNodes
        let saved = store.savedProxies
        Task {
            let result = await SingBoxManager.shared.testConnectionDetailed(
                for: .savedProxy(chain.id),
                customNodes: customNodes,
                savedProxies: saved
            )
            await MainActor.run {
                testingChainIDs.remove(chain.id)
                switch result {
                case .success(let info):
                    chainResults[chain.id] = info
                case .failure(let diag):
                    chainErrors[chain.id] = diag
                }
            }
        }
    }

    private func runSubscriptionLatencyTest(_ sub: ProxySubscription) {
        batchTask?.cancel()
        testingSubID = sub.id
        let nodes = filterNodes(sub.nodes)
        let subId = sub.id

        batchTask = Task {
            // Single sing-box process + native Clash API `/proxies/{tag}/delay` (16 concurrent).
            await SingBoxManager.shared.testBatchLatencies(
                for: nodes,
                timeoutMs: 5000,
                maxConcurrency: 16
            ) { results in
                guard !results.isEmpty else { return }
                await MainActor.run {
                    guard let sIdx = store.proxySubscriptions.firstIndex(where: { $0.id == subId }) else { return }
                    var subNodes = store.proxySubscriptions[sIdx].nodes
                    for i in subNodes.indices {
                        if let ms = results[subNodes[i].id] {
                            subNodes[i].lastLatencyMs = ms
                        }
                    }
                    store.proxySubscriptions[sIdx].nodes = subNodes
                }
            }
            await MainActor.run {
                if testingSubID == subId {
                    testingSubID = nil
                }
            }
        }
    }
}

extension ProxyNodeEditorSheet.ProtocolChoice: Identifiable {
    var id: Self { self }
}

// MARK: - Menu Option Row

private struct ProxyMenuOptionRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 20, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.foreground)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? theme.foreground.opacity(0.07) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Add Subscription Sheet

private struct AddSubscriptionSheet: View {
    var onDismiss: (() -> Void)?
    let onAdd: (ProxySubscription) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    @State private var name = ""
    @State private var source = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        LinoDialogCard(width: 450, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add Proxy Subscription")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text("Enter a subscription URL or select a local config file.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                        .lineSpacing(2)
                }

                LinoInput(
                    text: $name,
                    placeholder: "Optional (e.g. Work Airport)",
                    label: "Subscription Name",
                    size: .sm
                )

                HStack(alignment: .bottom, spacing: 8) {
                    LinoInput(
                        text: $source,
                        placeholder: "https://example.com/subscribe?... or /path/to/config.yaml",
                        label: "Subscription URL or File Path",
                        size: .sm,
                        onSubmit: submit
                    )
                    LinoButton(
                        label: "Browse...",
                        variant: .secondary,
                        size: .sm,
                        action: browseFile
                    )
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    LinoButton(
                        label: "Cancel",
                        variant: .secondary,
                        keyboardShortcut: "esc",
                        action: { close() }
                    )
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    LinoButton(
                        label: isLoading ? "Fetching..." : "Add Subscription",
                        isDisabled: isLoading || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        isLoading: isLoading,
                        keyboardShortcut: "return",
                        action: submit
                    )
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 4)
            }
        }
    }

    private func browseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.yaml, .json, .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            source = url.path
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func submit() {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else { return }

        let isLocal = trimmedSource.hasPrefix("/") || trimmedSource.hasPrefix("file://")
        isLoading = true
        errorMessage = nil

        Task {
            do {
                let nodes = try await ProxySubscriptionParser.fetchAndParse(
                    urlString: trimmedSource,
                    isLocalFile: isLocal
                )
                await MainActor.run {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallbackName: String
                    if isLocal {
                        fallbackName = URL(fileURLWithPath: trimmedSource).deletingPathExtension().lastPathComponent
                    } else if let host = URL(string: trimmedSource)?.host, !host.isEmpty {
                        fallbackName = host
                    } else {
                        fallbackName = L10n.format("Subscription %lld", SettingsStore.shared.proxySubscriptions.count + 1)
                    }

                    let sub = ProxySubscription(
                        name: trimmedName.isEmpty ? fallbackName : trimmedName,
                        sourceURL: trimmedSource,
                        isLocalFile: isLocal,
                        lastUpdated: Date(),
                        nodes: nodes
                    )
                    onAdd(sub)
                    isLoading = false
                    close()
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isLoading = false
                }
            }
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

private struct SubscriptionNodeRow: View, Equatable {
    let node: ProxyNode
    let isTesting: Bool
    let error: ProxyDiagnosticError?
    let onTest: () -> Void
    let onCopyLink: () -> Void
    let onSaveCopy: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    static func == (lhs: SubscriptionNodeRow, rhs: SubscriptionNodeRow) -> Bool {
        lhs.node == rhs.node
            && lhs.isTesting == rhs.isTesting
            && lhs.error == rhs.error
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(node.protocolBadge)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .frame(minWidth: 44)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(theme.accent.opacity(0.09))
                )

            Text(node.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
                .help(node.endpointSummary)

            Spacer(minLength: 8)

            if isTesting {
                ProgressView()
                    .scaleEffect(0.55)
                    .frame(width: 20, height: 20)
            } else if let error {
                Text("Failed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.destructive)
                    .help(error.shortSummary)
            } else if let ms = node.lastLatencyMs {
                if ms < 0 {
                    Text("Failed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.destructive)
                } else {
                    let prefix = node.lastCountryCode.map { "\($0) · " } ?? ""
                    Text("\(prefix)\(String(ms)) ms")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(ms < 400 ? .green : .orange)
                        .help(node.lastExitIP ?? "\(String(ms)) ms")
                }
            }

            HStack(spacing: 2) {
                SettingsInlineIconButton(
                    systemName: "antenna.radiowaves.left.and.right",
                    helpText: "Test Node",
                    isDisabled: isTesting,
                    action: onTest
                )

                Menu {
                    Button(action: onCopyLink) {
                        Label(L10n.string("Copy Share Link"), systemImage: "doc.on.doc")
                    }

                    Button(action: onSaveCopy) {
                        Label(L10n.string("Save Copy to Custom Nodes"), systemImage: "square.and.arrow.down.on.square")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.string("More Actions"))
            }
            .opacity(isHovered || isTesting ? 1 : 0.45)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(isHovered ? theme.foreground.opacity(0.025) : Color.clear)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct ProxySectionSidebarItem: View {
    let symbol: String
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                    .frame(width: 16, height: 16)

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

// swiftlint:enable type_body_length
