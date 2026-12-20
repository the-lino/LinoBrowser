import SwiftUI

/// Visual two-hop proxy chain editor: Hop 1 (Entry / Pre-Hop) -> Hop 2 (Exit / Landing).
struct ProxyChainEditorSheet: View {
    fileprivate enum HopNodeSelection: Hashable {
        case none
        case customNode(UUID)
        case subscriptionNode(ProxyNode)
    }

    let existingProfile: SavedProxyProfile?
    var onDismiss: (() -> Void)?
    let onSave: (SavedProxyProfile) -> Void

    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    @State private var name: String
    @State private var entrySelection: HopNodeSelection
    @State private var exitSelection: HopNodeSelection
    @State private var errorMessage: String?

    @State private var isTesting = false
    @State private var testResult: ProxyConnectionTestResult?
    @State private var testError: ProxyDiagnosticError?
    @State private var testTask: Task<Void, Never>?
    @FocusState private var isNameFocused: Bool

    private let profileId: UUID

    init(
        profile: SavedProxyProfile? = nil,
        onDismiss: (() -> Void)? = nil,
        onSave: @escaping (SavedProxyProfile) -> Void
    ) {
        self.existingProfile = profile
        self.onDismiss = onDismiss
        self.onSave = onSave
        self.profileId = profile?.id ?? UUID()
        _name = State(initialValue: profile?.name ?? "")

        if let profile {
            let store = SettingsStore.shared
            switch profile.preHop {
            case .customNode(let id):
                _entrySelection = State(initialValue: .customNode(id))
            case .subscriptionNode(let node):
                if store.customProxyNodes.contains(where: { $0.id == node.id }) {
                    _entrySelection = State(initialValue: .customNode(node.id))
                } else {
                    _entrySelection = State(initialValue: .subscriptionNode(node))
                }
            case .savedProxy(let id):
                if let found = store.savedProxies.first(where: { $0.id == id }) {
                    _entrySelection = State(initialValue: .subscriptionNode(found.primaryNode))
                } else {
                    _entrySelection = State(initialValue: .none)
                }
            case .customSingBoxJSON, .none:
                _entrySelection = State(initialValue: .none)
            }

            if store.customProxyNodes.contains(where: { $0.id == profile.primaryNode.id }) {
                _exitSelection = State(initialValue: .customNode(profile.primaryNode.id))
            } else {
                _exitSelection = State(initialValue: .subscriptionNode(profile.primaryNode))
            }
        } else {
            _entrySelection = State(initialValue: .none)
            _exitSelection = State(initialValue: .none)
        }
    }

    private var allSubscriptionNodes: [ProxyNode] {
        store.proxySubscriptions.flatMap(\.nodes)
    }

    private var namePlaceholder: String {
        if let entry = resolveNode(for: entrySelection),
           let exit = resolveNode(for: exitSelection)
        {
            return "\(entry.name) → \(exit.name)"
        }
        return "e.g. HK Relay -> US Residential"
    }

    private var isDark: Bool {
        theme.colorScheme == .dark
    }

    var body: some View {
        LinoDialogCard(width: 450, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                nameFieldSection
                chainFlowSection
                statusSection

                footerSection
            }
        }
        .onChange(of: entrySelection) { _, _ in
            clearTransientFeedback()
        }
        .onChange(of: exitSelection) { _, _ in
            clearTransientFeedback()
        }
        .onDisappear {
            testTask?.cancel()
        }
    }

    private func swapHops() {
        let prevEntry = entrySelection
        entrySelection = exitSelection
        exitSelection = prevEntry
    }

    private func clearTransientFeedback() {
        errorMessage = nil
        testResult = nil
        testError = nil
    }

    private var canBuildChain: Bool {
        entrySelection != .none && exitSelection != .none
    }

    private func resolveNode(for sel: HopNodeSelection) -> ProxyNode? {
        switch sel {
        case .none: return nil
        case .customNode(let id): return store.customProxyNodes.first { $0.id == id }
        case .subscriptionNode(let node): return node
        }
    }

    private func buildProfile() -> SavedProxyProfile? {
        guard let entryNode = resolveNode(for: entrySelection),
              let exitNode = resolveNode(for: exitSelection)
        else { return nil }

        if entryNode.id == exitNode.id {
            errorMessage = L10n.string("Entry and Exit nodes must be different.")
            return nil
        }

        let preHop: PreHopProxyReference
        switch entrySelection {
        case .customNode(let id):
            preHop = .customNode(id)
        case .subscriptionNode(let node):
            preHop = .subscriptionNode(node)
        case .none:
            return nil
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "\(entryNode.name) → \(exitNode.name)" : trimmedName
        return SavedProxyProfile(
            id: profileId,
            name: resolvedName,
            primaryNode: exitNode,
            preHop: preHop
        )
    }

    private func runChainTest() {
        errorMessage = nil
        testResult = nil
        testError = nil
        guard let draft = buildProfile() else { return }

        testTask?.cancel()
        isTesting = true
        let tempSaved = [draft]
        let customNodes = store.customProxyNodes
        testTask = Task {
            let result = await SingBoxManager.shared.testConnectionDetailed(
                for: .savedProxy(draft.id),
                customNodes: customNodes,
                savedProxies: tempSaved
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                isTesting = false
                switch result {
                case .success(let info):
                    testResult = info
                case .failure(let diag):
                    testError = diag
                }
            }
        }
    }

    private func save() {
        errorMessage = nil
        guard let profile = buildProfile() else { return }
        onSave(profile)
        close()
    }

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}

// MARK: - Sections

private extension ProxyChainEditorSheet {
    var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.string(existingProfile == nil ? "New Proxy Chain" : "Edit Proxy Chain"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.foreground)

            // swiftlint:disable:next line_length
            Text("Route traffic through an Entry relay first, then exit from a Landing node (e.g. Subscription -> Residential SOCKS5).")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.mutedForeground)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var nameFieldSection: some View {
        LinoInput(
            text: $name,
            placeholder: namePlaceholder,
            label: "Chain Name",
            size: .sm,
            onSubmit: { if canBuildChain { save() } }
        )
    }

    var chainFlowSection: some View {
        VStack(spacing: 6) {
            hopRow(
                badge: "1",
                title: L10n.string("Entry Node (Pre-Hop)"),
                subtitle: L10n.string("First hop your Mac connects to directly"),
                selection: $entrySelection
            )

            HStack(spacing: 8) {
                Spacer()
                Image(systemName: "arrow.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(canBuildChain ? theme.accent : theme.mutedForeground.opacity(0.6))

                if entrySelection != .none || exitSelection != .none {
                    Button(action: swapHops) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(theme.mutedForeground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.55))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Entry Node (Pre-Hop)") + " ⇄ " + L10n.string("Exit Node (Landing)"))
                }
                Spacer()
            }
            .padding(.vertical, 1)

            hopRow(
                badge: "2",
                title: L10n.string("Exit Node (Landing)"),
                subtitle: L10n.string("Final exit IP websites see"),
                selection: $exitSelection
            )
        }
    }

    @ViewBuilder
    var statusSection: some View {
        if let testResult {
            statusBanner(
                icon: "checkmark.circle.fill",
                tint: .green,
                title: "\(testResult.exitIP) (\(testResult.countryCode ?? "?")) · \(testResult.latencyMs) ms",
                subtitle: nil,
                monospaced: true
            )
        } else if let testError {
            statusBanner(
                icon: "exclamationmark.triangle.fill",
                tint: theme.destructive,
                title: testError.shortSummary,
                subtitle: testError.recoverySuggestion,
                monospaced: false
            )
        }

        if let errorMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                Text(errorMessage)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(theme.destructive)
        }
    }

    func statusBanner(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String?,
        monospaced: Bool
    ) -> some View {
        HStack(alignment: subtitle == nil ? .center : .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5))
                .foregroundStyle(tint)
                .padding(.top, subtitle == nil ? 0 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(
                        monospaced
                            ? .system(size: 12, weight: .medium).monospacedDigit()
                            : .system(size: 12, weight: .medium)
                    )
                    .foregroundStyle(tint == .green ? theme.foreground : tint)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(tint.opacity(isDark ? 0.12 : 0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    var footerSection: some View {
        HStack(spacing: 8) {
            LinoButton(
                label: "Cancel",
                variant: .secondary,
                keyboardShortcut: "esc",
                action: { close() }
            )
            .keyboardShortcut(.cancelAction)

            LinoButton(
                label: isTesting ? "Testing..." : "Test Chain",
                variant: .secondary,
                isDisabled: isTesting || !canBuildChain,
                isLoading: isTesting,
                leadingIcon: isTesting ? nil : "antenna.radiowaves.left.and.right",
                action: runChainTest
            )

            Spacer()

            LinoButton(
                label: existingProfile == nil ? "Create Chain" : "Save",
                isDisabled: !canBuildChain,
                keyboardShortcut: "return",
                action: save
            )
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
    }

    func hopRow(
        badge: String,
        title: String,
        subtitle: String,
        selection: Binding<HopNodeSelection>
    ) -> some View {
        let selectedNode = resolveNode(for: selection.wrappedValue)
        let isSelected = selectedNode != nil

        return HStack(spacing: 11) {
            Text(badge)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? .white : theme.accent)
                .frame(width: 20, height: 20)
                .background(
                    Circle().fill(isSelected ? theme.accent : theme.accent.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.foreground)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
            nodeMenuPicker(selection: selection, selectedNode: selectedNode)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.mutedBackground.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    func nodeMenuPicker(selection: Binding<HopNodeSelection>, selectedNode: ProxyNode?) -> some View {
        Menu {
            if selection.wrappedValue != .none {
                Button(L10n.string("Clear")) { selection.wrappedValue = .none }
                Divider()
            }
            if !store.customProxyNodes.isEmpty {
                Section(L10n.string("Custom Nodes")) {
                    ForEach(store.customProxyNodes) { node in
                        nodeMenuItem(node, target: .customNode(node.id), selection: selection)
                    }
                }
            }
            if !allSubscriptionNodes.isEmpty {
                Section(L10n.string("Subscriptions")) {
                    ForEach(allSubscriptionNodes) { node in
                        nodeMenuItem(node, target: .subscriptionNode(node), selection: selection)
                    }
                }
            }
        } label: {
            nodeMenuLabel(selectedNode: selectedNode)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }

    func nodeMenuItem(
        _ node: ProxyNode,
        target: HopNodeSelection,
        selection: Binding<HopNodeSelection>
    ) -> some View {
        Button {
            selection.wrappedValue = target
        } label: {
            HStack {
                Text("\(node.protocolBadge) · \(node.name)")
                if selection.wrappedValue == target {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    func nodeMenuLabel(selectedNode: ProxyNode?) -> some View {
        HStack(spacing: 6) {
            if let node = selectedNode {
                Text(node.protocolBadge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(theme.accent.opacity(0.12))
                    )
                Text(node.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("Select a node...")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(theme.mutedForeground.opacity(0.75))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 186)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.08) : theme.mutedBackground.opacity(0.9))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }
}
