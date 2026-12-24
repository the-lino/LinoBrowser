import AppKit
import SwiftUI

struct URLBarMenuButton: View {
    let tab: Tab
    let foregroundColor: Color
    let onShare: (NSView, NSRect) -> Void

    @State private var pageZoom: CGFloat = 1.0
    @State private var isMenuHovering = false
    @State private var isZoomHovering = false
    @State private var isPopoverPresented = false
    @State private var menuSourceView: NSView?

    private var zoomPercent: Int {
        Int((pageZoom * 100.0).rounded())
    }

    private var isCustomZoom: Bool {
        zoomPercent != 100
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 10
        } else {
            return 6
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if isCustomZoom {
                Button {
                    isPopoverPresented.toggle()
                } label: {
                    Text("\(zoomPercent)%")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(isZoomHovering || isPopoverPresented ? foregroundColor : foregroundColor.opacity(0.85))
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(foregroundColor.opacity(isZoomHovering || isPopoverPresented ? 0.14 : 0.08))
                        )
                }
                .buttonStyle(PlainButtonStyle())
                .help(L10n.format("Page Zoom (%lld%%)", zoomPercent))
                .onHover { isZoomHovering = $0 }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            Button {
                isPopoverPresented.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isMenuHovering || isPopoverPresented ? foregroundColor : foregroundColor.opacity(0.7))
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(isMenuHovering || isPopoverPresented ? foregroundColor.opacity(0.1) : Color.clear)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .onHover { isMenuHovering = $0 }
            .background(
                MenuSourceView { nsView in
                    menuSourceView = nsView
                }
            )
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                URLBarPageMenuPopover(
                    tab: tab,
                    onShare: {
                        isPopoverPresented = false
                        guard let sourceView = menuSourceView else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            onShare(sourceView, sourceView.bounds)
                        }
                    },
                    onClose: {
                        isPopoverPresented = false
                    }
                )
                .environment(\.locale, LocalizationManager.shared.locale)
                .withTheme()
            }
        }
        .animation(.easeOut(duration: 0.15), value: isCustomZoom)
        .onAppear {
            pageZoom = tab.pageZoom
        }
        .onChange(of: tab.id) { _, _ in
            pageZoom = tab.pageZoom
        }
        .onReceive(tab.$pageZoom.removeDuplicates()) { zoom in
            pageZoom = zoom
        }
    }
}

// MARK: - Unified Page Menu Popover

private enum PageMenuDestination {
    case root
    case proxy
    case quickAddProxy
    case userscripts
    case passwords
    case addPassword
}

private struct URLBarPageMenuPopover: View {
    @ObservedObject var tab: Tab
    let onShare: () -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var passwordManager = PasswordManagerService.shared
    @ObservedObject private var proxyRuntimeStore = ProxyRuntimeStatusStore.shared
    @ObservedObject private var userscriptStore = UserscriptStore.shared
    @State private var didToggleUserscriptInMenu = false

    @State private var destination: PageMenuDestination = .root
    @State private var isNavigatingForward = true
    @State private var draftUsername = ""
    @State private var draftPassword = ""
    @State private var revealDraftPassword = false
    @State private var saveErrorMessage: String?
    @State private var statusMessage: String?
    @State private var copiedEntryID: String?

    // Proxy popover state
    @State private var proxySearchQuery = ""
    @State private var isTestingProxy = false
    @State private var proxyTestResult: ProxyConnectionTestResult?
    @State private var proxyTestError: ProxyDiagnosticError?
    @State private var proxyTestTask: Task<Void, Never>?

    // Quick add proxy state
    @State private var quickProxyScheme: ManualProxyConfiguration.Kind = .socks5
    @State private var quickProxyUseTLS = false
    @State private var quickProxyInput = ""
    @State private var quickProxyUsername = ""
    @State private var quickProxyPassword = ""
    @State private var quickProxyName = ""
    @State private var quickProxyError: String?

    private var hasValidWebOrigin: Bool {
        PasswordManagerService.normalizedOrigin(from: tab.url) != nil
    }

    private var canAccessSitePasswords: Bool {
        settings.passwordsEnabled && !tab.isPrivate && hasValidWebOrigin
    }

    private var matchingEntries: [SavedPasswordSummary] {
        guard canAccessSitePasswords else { return [] }
        return passwordManager.matchingEntries(for: tab.url, containerID: tab.container.id)
    }

    private var hostLabel: String {
        PasswordManagerService.normalizedHost(from: tab.url) ?? tab.url.absoluteString
    }

    private var currentSpaceEnv: SpaceEnvironmentSettings {
        settings.environmentSettings(for: tab.container.id)
    }

    private var currentSpaceProxyBadge: String? {
        if case .failed = proxyRuntimeStore.status(for: tab.container.id) {
            return L10n.string("Error")
        }
        return currentSpaceEnv.proxyBinding.shortBadgeLabel(
            customNodes: settings.customProxyNodes,
            savedProxies: settings.savedProxies
        )
    }

    private var popoverWidth: CGFloat {
        switch destination {
        case .root, .passwords:
            return 268
        case .addPassword, .proxy, .quickAddProxy, .userscripts:
            return 288
        }
    }

    private var activeMatchingUserscriptCount: Int {
        guard !tab.isPrivate else { return 0 }
        return userscriptStore.enabledScripts(for: tab.container.id)
            .filter { UserscriptURLMatcher.matches(metadata: $0.metadata, url: tab.url) }
            .count
    }

    private var userscriptsBadge: String? {
        let count = activeMatchingUserscriptCount
        return count > 0 ? "\(count)" : nil
    }

    private var pageTransition: AnyTransition {
        let insertionEdge: Edge = isNavigatingForward ? .trailing : .leading
        let removalEdge: Edge = isNavigatingForward ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: removalEdge).combined(with: .opacity)
        )
    }

    private func navigate(to next: PageMenuDestination, forward: Bool) {
        isNavigatingForward = forward
        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
            destination = next
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            switch destination {
            case .root:
                rootMenuContent
                    .transition(pageTransition)
            case .proxy:
                spaceProxyContent
                    .transition(pageTransition)
            case .quickAddProxy:
                quickAddProxyContent
                    .transition(pageTransition)
            case .userscripts:
                userscriptsContent
                    .transition(pageTransition)
            case .passwords:
                sitePasswordsContent
                    .transition(pageTransition)
            case .addPassword:
                addPasswordContent
                    .transition(pageTransition)
            }
        }
        .frame(width: popoverWidth)
        .clipped()
        .padding(8)
        .animation(.spring(response: 0.25, dampingFraction: 0.9), value: destination)
        .onDisappear {
            proxyTestTask?.cancel()
        }
    }

    // MARK: - Root Menu

    private var rootMenuContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            zoomRow
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

            subtleDivider

            if !tab.isPrivate {
                PopoverMenuRow(
                    icon: "network",
                    title: L10n.string("Proxy"),
                    badge: currentSpaceProxyBadge,
                    showsChevron: true
                ) {
                    proxySearchQuery = ""
                    navigate(to: .proxy, forward: true)
                }
            }

            if !tab.isPrivate, (!userscriptStore.scripts.isEmpty || !tab.userscriptMenuCommands.isEmpty) {
                PopoverMenuRow(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: L10n.string("Userscripts"),
                    badge: userscriptsBadge,
                    showsChevron: true
                ) {
                    didToggleUserscriptInMenu = false
                    navigate(to: .userscripts, forward: true)
                }
            }

            if canAccessSitePasswords {
                PopoverMenuRow(
                    icon: "key",
                    title: L10n.string("Passwords"),
                    badge: matchingEntries.isEmpty ? nil : "\(matchingEntries.count)",
                    showsChevron: true
                ) {
                    statusMessage = nil
                    navigate(to: .passwords, forward: true)
                }
            }

            PopoverMenuRow(
                icon: "square.and.arrow.up",
                title: L10n.string("Share link")
            ) {
                onShare()
            }

            subtleDivider

            PopoverMenuRow(
                icon: "arrow.up.left.and.arrow.down.right",
                title: L10n.string("Pinch zooms page"),
                isChecked: settings.pinchToZoomPageEnabled
            ) {
                settings.pinchToZoomPageEnabled.toggle()
            }
        }
    }

    // MARK: - Compact Segmented Zoom Control

    private var zoomRow: some View {
        let zoomPercent = Int((tab.pageZoom * 100.0).rounded())
        let isCustom = zoomPercent != 100

        return HStack(spacing: 8) {
            Text(L10n.string("Zoom"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.foreground)

            Spacer()

            HStack(spacing: 0) {
                ZoomSegmentButton(
                    isDisabled: tab.pageZoom <= BrowserPage.minimumPageZoom + 0.005,
                    help: L10n.string("Zoom Out")
                ) {
                    tab.zoomOut()
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 28, height: 26)

                Rectangle()
                    .fill(theme.foreground.opacity(0.08))
                    .frame(width: 1, height: 14)

                ZoomSegmentButton(
                    isDisabled: !isCustom,
                    help: L10n.string("Reset to 100%")
                ) {
                    tab.resetPageZoom()
                } label: {
                    Text("\(zoomPercent)%")
                        .font(.system(size: 11.5, weight: isCustom ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isCustom ? Color.accentColor : theme.foreground.opacity(0.85))
                }
                .frame(width: 48, height: 26)

                Rectangle()
                    .fill(theme.foreground.opacity(0.08))
                    .frame(width: 1, height: 14)

                ZoomSegmentButton(
                    isDisabled: tab.pageZoom >= BrowserPage.maximumPageZoom - 0.005,
                    help: L10n.string("Zoom In")
                ) {
                    tab.zoomIn()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 28, height: 26)
            }
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(theme.foreground.opacity(0.07), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    // MARK: - Userscripts Subview

    private var userscriptsContent: some View {
        let matchingScripts = userscriptStore.scripts.filter {
            UserscriptURLMatcher.matches(metadata: $0.metadata, url: tab.url)
        }
        let otherScripts = userscriptStore.scripts.filter {
            !UserscriptURLMatcher.matches(metadata: $0.metadata, url: tab.url)
        }

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    navigate(to: .root, forward: false)
                }

                Text(L10n.string("Userscripts"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Spacer()

                if didToggleUserscriptInMenu {
                    PopoverIconButton(systemName: "arrow.clockwise", tint: theme.accent, help: L10n.string("Reload page to apply")) {
                        tab.reload()
                        onClose()
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            if didToggleUserscriptInMenu {
                Text(L10n.string("Reload page for script changes to take effect."))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.mutedForeground)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
            }

            subtleDivider

            if !tab.userscriptMenuCommands.isEmpty {
                proxySectionLabel("Page Commands")
                ForEach(tab.userscriptMenuCommands) { command in
                    PopoverMenuRow(
                        icon: "bolt",
                        title: command.caption,
                        badge: command.scriptName.isEmpty ? nil : command.scriptName
                    ) {
                        tab.invokeUserscriptMenuCommand(command)
                        onClose()
                    }
                }
                subtleDivider
            }

            if !matchingScripts.isEmpty {
                proxySectionLabel("Matching This Page")
                ForEach(matchingScripts) { script in
                    let isOn = script.isEnabled(in: tab.container.id)
                    PopoverMenuRow(
                        icon: "chevron.left.forwardslash.chevron.right",
                        title: script.metadata.name,
                        badge: "v\(script.metadata.version)",
                        isChecked: isOn
                    ) {
                        userscriptStore.setEnabled(!isOn, scriptID: script.id, spaceID: tab.container.id)
                        didToggleUserscriptInMenu = true
                    }
                }
            }

            if !otherScripts.isEmpty {
                proxySectionLabel("Other Installed Scripts")
                ForEach(otherScripts) { script in
                    let isOn = script.isEnabled(in: tab.container.id)
                    PopoverMenuRow(
                        icon: "doc.text",
                        title: script.metadata.name,
                        isChecked: isOn
                    ) {
                        userscriptStore.setEnabled(!isOn, scriptID: script.id, spaceID: tab.container.id)
                        didToggleUserscriptInMenu = true
                    }
                }
            }

            if userscriptStore.scripts.isEmpty && tab.userscriptMenuCommands.isEmpty {
                Text(L10n.string("No userscripts installed."))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
            }

            subtleDivider

            PopoverMenuRow(
                icon: "slider.horizontal.3",
                title: L10n.string("Manage All Userscripts...")
            ) {
                onClose()
                openUserscriptsSettings()
            }
        }
    }

    // MARK: - Space Proxy Subview

    private var spaceProxyContent: some View {
        let binding = currentSpaceEnv.proxyBinding
        let customNodeIDs = Set(settings.customProxyNodes.map(\.id))
        let customNodes = filteredProxyList(settings.customProxyNodes)
        let chains = settings.savedProxies.filter { chain in
            chain.preHop != nil && (
                proxySearchQuery.isEmpty
                    || chain.name.localizedCaseInsensitiveContains(proxySearchQuery)
            )
        }
        let filteredSubGroups: [(ProxySubscription, [ProxyNode])] = settings.proxySubscriptions.compactMap { sub in
            let nodes = filteredProxyList(sub.nodes).filter { !customNodeIDs.contains($0.id) }
            return nodes.isEmpty ? nil : (sub, nodes)
        }
        let totalNodeCount = settings.customProxyNodes.count
            + settings.savedProxies.filter { $0.preHop != nil }.count
            + settings.proxySubscriptions.flatMap(\.nodes).filter { !customNodeIDs.contains($0.id) }.count

        let baseRowCount = proxySearchQuery.isEmpty ? 3 : 0
        let subRowCount = filteredSubGroups.reduce(0) { $0 + $1.1.count }
        let totalVisibleRows = baseRowCount + customNodes.count + chains.count + subRowCount
        let visibleSections = (customNodes.isEmpty ? 0 : 1) + (chains.isEmpty ? 0 : 1) + filteredSubGroups.count
        let estimatedListHeight = CGFloat(totalVisibleRows) * 32 + CGFloat(visibleSections) * 24

        let listRows = VStack(alignment: .leading, spacing: 2) {
            if proxySearchQuery.isEmpty {
                PopoverMenuRow(
                    icon: "laptopcomputer",
                    title: L10n.string("System Proxy"),
                    isChecked: binding == .system
                ) {
                    applySpaceProxy(.system)
                }

                PopoverMenuRow(
                    icon: "arrow.forward",
                    title: L10n.string("Direct"),
                    isChecked: binding == .direct(bypassSystemProxy: false)
                ) {
                    applySpaceProxy(.direct(bypassSystemProxy: false))
                }

                PopoverMenuRow(
                    icon: "wifi",
                    title: L10n.string("Direct (Bypass TUN)"),
                    isChecked: binding == .direct(bypassSystemProxy: true)
                ) {
                    applySpaceProxy(.direct(bypassSystemProxy: true))
                }
            }

            if !customNodes.isEmpty {
                proxySectionLabel("Manual Nodes")
                ForEach(customNodes) { node in
                    PopoverMenuRow(
                        icon: "server.rack",
                        title: node.name,
                        badge: node.lastLatencyMs.flatMap { $0 >= 0 ? "\($0)ms" : nil } ?? node.protocolBadge,
                        isChecked: binding == .customNode(node.id)
                    ) {
                        applySpaceProxy(.customNode(node.id))
                    }
                }
            }

            if !chains.isEmpty {
                proxySectionLabel("Chains")
                ForEach(chains) { chain in
                    PopoverMenuRow(
                        icon: "link",
                        title: chain.name,
                        isChecked: binding == .savedProxy(chain.id)
                    ) {
                        applySpaceProxy(.savedProxy(chain.id))
                    }
                }
            }

            ForEach(filteredSubGroups, id: \.0.id) { sub, nodes in
                proxySectionLabel(sub.name, isLocalized: false)
                ForEach(nodes) { node in
                    PopoverMenuRow(
                        icon: "globe",
                        title: node.name,
                        badge: node.lastLatencyMs.flatMap { $0 >= 0 ? "\($0)ms" : nil } ?? node.protocolBadge,
                        isChecked: {
                            if case .node(let bound) = binding { return bound.id == node.id }
                            return false
                        }()
                    ) {
                        applySpaceProxy(.node(node))
                    }
                }
            }
        }

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    navigate(to: .root, forward: false)
                }

                Text(tab.container.emoji)
                    .font(.system(size: 13))

                Text(tab.container.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                if isTestingProxy {
                    ProgressView()
                        .scaleEffect(0.5)
                        .frame(width: 24, height: 24)
                } else {
                    PopoverIconButton(
                        systemName: "antenna.radiowaves.left.and.right",
                        tint: proxyTestResult != nil ? .green : (proxyTestError != nil ? theme.destructive : nil),
                        help: L10n.string("Test Connection")
                    ) {
                        runSpaceProxyTest()
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            if let proxyTestResult {
                HStack(spacing: 6) {
                    Circle()
                        .fill(.green)
                        .frame(width: 6, height: 6)
                    Text(
                        "\(proxyTestResult.exitIP)"
                            + (proxyTestResult.countryCode.map { " (\($0))" } ?? "")
                            + " · \(proxyTestResult.latencyMs) ms"
                    )
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.foreground.opacity(0.85))
                    .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.green.opacity(0.08)))
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            } else if let err = proxyTestError ?? runtimeProxyError {
                HStack(alignment: .top, spacing: 6) {
                    Circle()
                        .fill(theme.destructive)
                        .frame(width: 6, height: 6)
                        .padding(.top, 4)
                    Text(err.shortSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.destructive)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.destructive.opacity(0.08)))
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            }

            subtleDivider

            if totalNodeCount > 6 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                    TextField(LocalizedStringKey("Filter nodes..."), text: $proxySearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.foreground)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.foreground.opacity(0.06)))
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }

            if estimatedListHeight > 264 {
                ScrollView(.vertical, showsIndicators: true) {
                    listRows
                }
                .frame(height: 264)
            } else {
                listRows
            }

            subtleDivider

            PopoverMenuRow(
                icon: "plus",
                title: L10n.string("Quick Add SOCKS5 / HTTP...")
            ) {
                quickProxyInput = ""
                quickProxyUsername = ""
                quickProxyPassword = ""
                quickProxyName = ""
                quickProxyError = nil
                navigate(to: .quickAddProxy, forward: true)
            }

            PopoverMenuRow(
                icon: "slider.horizontal.3",
                title: L10n.string("Manage All Proxies...")
            ) {
                onClose()
                openProxiesSettings()
            }
        }
    }

    private func proxySectionLabel(_ title: String, isLocalized: Bool = true) -> some View {
        Group {
            if isLocalized {
                Text(LocalizedStringKey(title))
            } else {
                Text(title)
            }
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(theme.mutedForeground)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private var runtimeProxyError: ProxyDiagnosticError? {
        if case .failed(let err) = proxyRuntimeStore.status(for: tab.container.id) {
            return err
        }
        return nil
    }

    private func filteredProxyList(_ nodes: [ProxyNode]) -> [ProxyNode] {
        let q = proxySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nodes }
        return nodes.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.server.localizedCaseInsensitiveContains(q)
                || $0.protocolBadge.localizedCaseInsensitiveContains(q)
        }
    }

    private func applySpaceProxy(_ binding: SpaceProxyBinding) {
        proxyTestTask?.cancel()
        isTestingProxy = false
        proxyTestResult = nil
        proxyTestError = nil

        var updated = settings.environmentSettings(for: tab.container.id)
        guard updated.proxyBinding != binding else { return }
        updated.proxyBinding = binding
        updated.resolvedProxyTimezone = nil
        updated.resolvedProxyCountryCode = nil
        settings.applyEnvironmentSettings(updated, for: tab.container.id)
    }

    private func runSpaceProxyTest() {
        proxyTestTask?.cancel()
        isTestingProxy = true
        proxyTestResult = nil
        proxyTestError = nil

        let binding = currentSpaceEnv.proxyBinding
        let customNodes = settings.customProxyNodes
        let saved = settings.savedProxies
        let spaceId = tab.container.id

        proxyTestTask = Task {
            let result = await SingBoxManager.shared.testConnectionDetailed(
                for: binding,
                customNodes: customNodes,
                savedProxies: saved
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                isTestingProxy = false
                switch result {
                case .success(let info):
                    proxyTestResult = info
                    proxyTestError = nil
                    ProxyRuntimeStatusStore.shared.update(
                        for: spaceId,
                        status: .connected(exitIP: info.exitIP, countryCode: info.countryCode, latencyMs: info.latencyMs)
                    )
                case .failure(let diag):
                    proxyTestResult = nil
                    proxyTestError = diag
                }
            }
        }
    }

    // MARK: - Inline Quick Add Proxy Subview

    private var quickAddProxyContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    navigate(to: .proxy, forward: false)
                }

                Image(systemName: "network")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.accent)

                Text(L10n.string("Quick Add Proxy"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Spacer()
            }

            Picker("", selection: quickProtocolBinding) {
                Text("SOCKS5").tag(0)
                Text("HTTP").tag(1)
                Text("HTTPS").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(spacing: 0) {
                quickProxyFieldRow(
                    icon: "globe",
                    placeholder: "host:port, host:port:user:pass, or link",
                    text: $quickProxyInput
                )
                quickProxyDivider
                quickProxyFieldRow(
                    icon: "tag",
                    placeholder: "Remark / Name (optional)",
                    text: $quickProxyName
                )
                quickProxyDivider
                quickProxyFieldRow(
                    icon: "person",
                    placeholder: "Username (optional)",
                    text: $quickProxyUsername
                )
                quickProxyDivider
                HStack(spacing: 8) {
                    Image(systemName: "key")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(width: 16, alignment: .center)
                    SecureField(LocalizedStringKey("Password (optional)"), text: $quickProxyPassword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.foreground)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        theme.colorScheme == .dark
                            ? Color(nsColor: .controlBackgroundColor).opacity(0.72)
                            : Color(nsColor: .textBackgroundColor).opacity(0.78)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.09), lineWidth: 0.5)
            )

            if let quickProxyError {
                Text(quickProxyError)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Cancel"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    navigate(to: .proxy, forward: false)
                }

                PopoverActionPillButton(
                    title: L10n.string("Save & Use"),
                    isPrimary: true,
                    isDisabled: quickProxyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    saveQuickProxy()
                }
            }
        }
        .padding(4)
    }

    private var quickProtocolBinding: Binding<Int> {
        Binding(
            get: {
                if quickProxyScheme == .socks5 { return 0 }
                return quickProxyUseTLS ? 2 : 1
            },
            set: { idx in
                if idx == 0 {
                    quickProxyScheme = .socks5
                    quickProxyUseTLS = false
                } else if idx == 1 {
                    quickProxyScheme = .http
                    quickProxyUseTLS = false
                } else {
                    quickProxyScheme = .http
                    quickProxyUseTLS = true
                }
            }
        )
    }

    private func quickProxyFieldRow(icon: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedForeground)
                .frame(width: 16, alignment: .center)
            TextField(LocalizedStringKey(placeholder), text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.foreground)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    private var quickProxyDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 34)
    }

    private func saveQuickProxy() {
        let raw = quickProxyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        do {
            var node: ProxyNode
            if let shareNode = ProxySubscriptionParser.parseShareLink(raw) {
                node = shareNode
            } else {
                var config = try ManualProxyConfiguration.parseFlexible(raw, defaultKind: quickProxyScheme)
                if !raw.contains("://") {
                    config.kind = quickProxyScheme
                    config.tlsEnabled = quickProxyScheme == .http && quickProxyUseTLS
                }
                if !quickProxyUsername.isEmpty { config.username = quickProxyUsername }
                if !quickProxyPassword.isEmpty { config.password = quickProxyPassword }
                if !quickProxyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    config.name = quickProxyName
                }
                node = try config.makeNode()
            }
            let trimmedName = quickProxyName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                node.name = trimmedName
            }
            settings.customProxyNodes.append(node)
            applySpaceProxy(.customNode(node.id))
            quickProxyError = nil
            navigate(to: .proxy, forward: false)
        } catch {
            quickProxyError = error.localizedDescription
        }
    }

    // MARK: - Site Passwords Subview

    private var sitePasswordsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    navigate(to: .root, forward: false)
                }

                SiteFaviconView(host: hostLabel, size: 16, cornerRadius: 4)

                Text(hostLabel)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            subtleDivider

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }

            if !matchingEntries.isEmpty {
                VStack(spacing: 2) {
                    ForEach(matchingEntries.prefix(5)) { entry in
                        SavedCredentialMenuRow(
                            entry: entry,
                            isCopied: copiedEntryID == entry.id,
                            onCopyUsername: {
                                passwordManager.copyToPasteboard(entry.username)
                                statusMessage = L10n.string("Username copied")
                            },
                            onCopyPassword: {
                                copyProtectedPassword(entry)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)

                subtleDivider
            }

            PopoverMenuRow(
                icon: "plus",
                title: L10n.string("Save Password for This Site...")
            ) {
                draftUsername = ""
                draftPassword = ""
                revealDraftPassword = false
                saveErrorMessage = nil
                navigate(to: .addPassword, forward: true)
            }

            PopoverMenuRow(
                icon: "key.viewfinder",
                title: L10n.string("Manage All Passwords...")
            ) {
                onClose()
                openPasswordsWindow()
            }
        }
    }

    // MARK: - Inline Manual Add Subview

    private var addPasswordContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    navigate(to: .passwords, forward: false)
                }

                SiteFaviconView(host: hostLabel, size: 18, cornerRadius: 5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                Text(hostLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()
            }

            PopoverCredentialFormCard(
                username: $draftUsername,
                password: $draftPassword,
                isPasswordRevealed: $revealDraftPassword,
                onGeneratePassword: {
                    draftPassword = passwordManager.generateStrongPassword()
                    revealDraftPassword = true
                }
            )

            if let saveErrorMessage {
                Text(saveErrorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
                    .padding(.horizontal, 2)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Cancel"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    navigate(to: .passwords, forward: false)
                }

                PopoverActionPillButton(
                    title: L10n.string("Save"),
                    isPrimary: true,
                    isDisabled: draftPassword.isEmpty
                ) {
                    saveManualCredential()
                }
            }
        }
        .padding(4)
    }

    private var subtleDivider: some View {
        Divider()
            .opacity(0.45)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func saveManualCredential() {
        do {
            try passwordManager.upsertCredential(
                for: tab.url,
                username: draftUsername,
                password: draftPassword,
                containerID: tab.container.id
            )
            saveErrorMessage = nil
            statusMessage = L10n.string("Password saved")
            navigate(to: .passwords, forward: false)
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func copyProtectedPassword(_ entry: SavedPasswordSummary) {
        Task {
            let authenticated = await passwordManager.authenticate(
                reason: L10n.format("Copy the saved password for %@ on %@", entry.displayUsername, entry.host)
            )
            guard authenticated else { return }
            await MainActor.run {
                if let password = try? passwordManager.revealPassword(for: entry) {
                    passwordManager.copySensitiveToPasteboard(password)
                    copiedEntryID = entry.id
                    statusMessage = L10n.string("Password copied (clears in 90s)")
                }
            }
        }
    }
}

// MARK: - Reusable Polished Popover Controls

struct PopoverCredentialFormCard: View {
    @Binding var username: String
    @Binding var password: String
    @Binding var isPasswordRevealed: Bool
    var onGeneratePassword: (() -> Void)?

    @Environment(\.theme) private var theme
    @State private var isEyeHovering = false
    @State private var isGenHovering = false

    private var cardFill: Color {
        theme.colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(0.72)
            : Color(nsColor: .textBackgroundColor).opacity(0.78)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "person")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(width: 16, alignment: .center)

                TextField(LocalizedStringKey("Username or email"), text: $username)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.foreground)
            }
            .padding(.horizontal, 11)
            .frame(height: 36)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.leading, 35)

            HStack(spacing: 8) {
                Image(systemName: "key")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(width: 16, alignment: .center)

                Group {
                    if isPasswordRevealed {
                        TextField(LocalizedStringKey("Password"), text: $password)
                    } else {
                        SecureField(LocalizedStringKey("Password"), text: $password)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.foreground)

                HStack(spacing: 2) {
                    Button {
                        isPasswordRevealed.toggle()
                    } label: {
                        Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(theme.mutedForeground.opacity(isEyeHovering ? 1 : 0.8))
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(isEyeHovering ? 0.07 : 0))
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isEyeHovering = $0 }
                    .help(isPasswordRevealed ? L10n.string("Hide password") : L10n.string("Reveal password"))

                    if let onGeneratePassword {
                        Button(action: onGeneratePassword) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundStyle(theme.mutedForeground.opacity(isGenHovering ? 1 : 0.8))
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(isGenHovering ? 0.07 : 0))
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { isGenHovering = $0 }
                        .help(L10n.string("Generate strong password"))
                    }
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 7)
            .frame(height: 36)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
    }
}

struct PopoverActionPillButton: View {
    let title: String
    let isPrimary: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    private var backgroundFill: Color {
        if isPrimary {
            if isDisabled {
                return Color.accentColor.opacity(0.36)
            }
            return isHovering ? Color.accentColor.opacity(0.88) : Color.accentColor
        } else {
            return Color.primary.opacity(isHovering ? 0.11 : 0.07)
        }
    }

    private var labelColor: Color {
        if isPrimary {
            return isDisabled ? Color.white.opacity(0.88) : Color.white
        }
        return theme.foreground.opacity(0.85)
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(labelColor)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(backgroundFill)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
    }
}

private struct PopoverMenuRow: View {
    let icon: String
    let title: String
    var badge: String?
    var showsChevron: Bool = false
    var isChecked: Bool = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.foreground.opacity(0.75))
                    .frame(width: 16, alignment: .center)

                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(theme.foreground.opacity(0.08))
                        )
                }

                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                } else if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground.opacity(0.7))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(isHovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SavedCredentialMenuRow: View {
    let entry: SavedPasswordSummary
    let isCopied: Bool
    let onCopyUsername: () -> Void
    let onCopyPassword: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(entry.displayUsername)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(entry.username.isEmpty ? theme.mutedForeground : theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            PopoverIconButton(systemName: "person", help: L10n.string("Copy username"), action: onCopyUsername)
                .opacity(isHovering ? 1 : 0.65)

            PopoverIconButton(
                systemName: isCopied ? "checkmark" : "key.fill",
                tint: isCopied ? .green : nil,
                help: L10n.string("Copy password"),
                action: onCopyPassword
            )
            .opacity(isHovering || isCopied ? 1 : 0.75)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.foreground.opacity(isHovering ? 0.07 : 0))
        )
        .onHover { isHovering = $0 }
    }
}

private struct ZoomSegmentButton<Label: View>: View {
    let isDisabled: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(theme.foreground.opacity(isDisabled ? 0.3 : 0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isHovering && !isDisabled ? theme.foreground.opacity(0.08) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
        .onHover { isHovering = $0 }
    }
}

private struct PopoverIconButton: View {
    let systemName: String
    var tint: Color?
    let help: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint ?? theme.foreground.opacity(isHovering ? 0.95 : 0.65))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.foreground.opacity(isHovering ? 0.08 : 0))
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovering = $0 }
    }
}

private struct MenuSourceView: NSViewRepresentable {
    let onViewCreated: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        DispatchQueue.main.async {
            onViewCreated(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
