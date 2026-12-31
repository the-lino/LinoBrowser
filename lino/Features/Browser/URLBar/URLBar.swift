import AppKit
import SwiftUI

// MARK: - URLBar

struct URLBar: View {
    @Environment(\.windowServices) private var windowServices

    var paneState: BrowserPaneSlotState?
    let onSidebarToggle: () -> Void

    var body: some View {
        if let paneState, let services = windowServices {
            IsolatedURLBarView(
                paneState: paneState,
                services: services,
                onSidebarToggle: onSidebarToggle
            )
        } else {
            StandaloneURLBarView(
                paneState: paneState,
                onSidebarToggle: onSidebarToggle
            )
        }
    }
}

/// Production pane URLBar: reads `paneState` and `services` without observing `TabManager` or
/// `AppState` directly so Launcher, Find, TabSwitcher, and background tab changes fire 0 URLBar evals.
private struct IsolatedURLBarView: View {
    @ObservedObject var paneState: BrowserPaneSlotState
    let services: WindowServicesHost
    let onSidebarToggle: () -> Void

    var body: some View {
        URLBarBodyView(
            targetTab: paneState.tab,
            isInSplitView: paneState.isInSplitView,
            isFocusedPane: paneState.isFocusedPane,
            density: paneState.toolbarDensity,
            showsLeadingWindowChrome: !paneState.isInSplitView || paneState.isTopLeadingCornerPane,
            showsTrailingWindowChrome: !paneState.isInSplitView || paneState.isTopTrailingCornerPane,
            isEditing: paneState.isURLBarEditing,
            isFullscreen: paneState.isFullscreen,
            tabManager: services.tabManager,
            appState: services.appState,
            onSidebarToggle: onSidebarToggle
        )
    }
}

private struct StandaloneURLBarView: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var appState: AppState
    var paneState: BrowserPaneSlotState?
    let onSidebarToggle: () -> Void

    private var targetTab: Tab? {
        paneState?.tab ?? tabManager.activeTab
    }

    private var isInSplitView: Bool {
        paneState?.isInSplitView ?? false
    }

    private var isFocusedPane: Bool {
        paneState?.isFocusedPane ?? true
    }

    private var isEditing: Bool {
        guard appState.isURLBarEditing else { return false }
        if let editingID = appState.editingURLBarTabID {
            return editingID == targetTab?.id
        }
        return isFocusedPane
    }

    var body: some View {
        URLBarBodyView(
            targetTab: targetTab,
            isInSplitView: isInSplitView,
            isFocusedPane: isFocusedPane,
            density: paneState?.toolbarDensity ?? .regular,
            showsLeadingWindowChrome: !(paneState?.isInSplitView ?? false) || (paneState?.isTopLeadingCornerPane ?? true),
            showsTrailingWindowChrome: !(paneState?.isInSplitView ?? false) || (paneState?.isTopTrailingCornerPane ?? true),
            isEditing: isEditing,
            isFullscreen: appState.isFullscreen,
            tabManager: tabManager,
            appState: appState,
            onSidebarToggle: onSidebarToggle
        )
        .onChange(of: tabManager.activeTab?.id) { _, _ in
            if isEditing, appState.editingURLBarTabID != targetTab?.id {
                DispatchQueue.main.async {
                    guard appState.isURLBarEditing else { return }
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                        appState.editingURLBarTabID = nil
                        appState.isURLBarEditing = false
                    }
                }
            }
        }
        .onChange(of: appState.showLauncher) { _, newValue in
            if newValue, isEditing {
                DispatchQueue.main.async {
                    guard appState.isURLBarEditing else { return }
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                        appState.editingURLBarTabID = nil
                        appState.isURLBarEditing = false
                    }
                }
            }
        }
    }
}

private struct URLBarBodyView: View {
    let targetTab: Tab?
    let isInSplitView: Bool
    let isFocusedPane: Bool
    let density: PaneToolbarDensity
    let showsLeadingWindowChrome: Bool
    let showsTrailingWindowChrome: Bool
    let isEditing: Bool
    let isFullscreen: Bool
    let tabManager: TabManager
    let appState: AppState
    let onSidebarToggle: () -> Void

    @EnvironmentObject var sidebarManager: SidebarManager
    @EnvironmentObject var toolbarManager: ToolbarManager

    @Environment(\.theme) private var theme
    @Environment(\.window) private var window

    // Display mode state
    @State private var showCopiedAnimation = false
    @State private var startWheelAnimation = false

    // MARK: - Helpers

    private func effectiveBackgroundColor(for tab: Tab) -> Color {
        tab.hasCustomBackgroundColor ? tab.backgroundColor : theme.background
    }

    private func isDarkBackground(_ tab: Tab) -> Bool {
        if tab.hasCustomBackgroundColor {
            return tab.isDarkBackgroundColor
        }
        return theme.colorScheme == .dark
    }

    private func getForegroundColor(_ tab: Tab) -> Color {
        isDarkBackground(tab) ? .white : .black
    }

    private func triggerCopy(_ text: String) {
        ClipboardUtils.triggerCopy(
            text,
            showCopiedAnimation: $showCopiedAnimation,
            startWheelAnimation: $startWheelAnimation
        )
    }

    var buttonForegroundColor: Color {
        return tabManager.activeTab.map { getForegroundColor($0).opacity(0.5) } ?? .gray
    }

    private func shareCurrentPage(tab: Tab, sourceView: NSView, sourceRect: NSRect) {
        let url = tab.url
        let title = tab.title.isEmpty ? "Shared from Lino" : tab.title
        let items: [Any] = [title, url]
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = nil
        DispatchQueue.main.async {
            picker.show(relativeTo: sourceRect, of: sourceView, preferredEdge: .minY)
        }
    }

    // MARK: - Inline Launcher

    private func startEditing() {
        guard let tab = targetTab else { return }
        if tabManager.activeTab?.id != tab.id {
            tabManager.activateTab(tab)
        }
        guard !isEditing else { return }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            appState.editingURLBarTabID = tab.id
            appState.isURLBarEditing = true
        }
    }

    private func dismissEditing() {
        DispatchQueue.main.async {
            guard appState.isURLBarEditing else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                appState.editingURLBarTabID = nil
                appState.isURLBarEditing = false
            }
        }
    }

    // MARK: - Body

    var body: some View {
        if let tab = targetTab {
            let isDark = isDarkBackground(tab)
            let baseFg: Color = isDark ? .white : .black
            let btnFg = isDark ? Color.white.opacity(0.82) : Color.black.opacity(0.55)
            HStack(spacing: density == .regular ? 4 : 2) {
                if showsLeadingWindowChrome,
                   toolbarManager.isToolbarHidden || sidebarManager.sidebarPosition == .secondary
                {
                    WindowControls(isFullscreen: isFullscreen)
                }

                if showsLeadingWindowChrome, sidebarManager.sidebarPosition == .primary {
                    URLBarButton(
                        systemName: "sidebar.left",
                        isEnabled: true,
                        foregroundColor: btnFg,
                        action: onSidebarToggle
                    )
                    .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
                }

                URLBarNavButtons(tab: tab, navState: tab.navigationState, btnFg: btnFg, density: density)

                // URL field area - morphs between display and launcher input
                Group {
                    if isEditing {
                        URLBarInlineEditor(
                            tab: tab,
                            initialURL: tab.url.absoluteString,
                            isDark: isDark,
                            baseFg: baseFg,
                            onDismiss: dismissEditing
                        )
                        .transition(.opacity)
                    } else {
                        urlDisplayField(tab: tab, isDark: isDark, btnFg: btnFg, density: density)
                            .transition(.opacity)
                    }
                }
                .zIndex(1)

                if density == .regular {
                    URLBarPasswordButton(
                        tab: tab,
                        foregroundColor: btnFg
                    )

                    URLBarUserscriptButton(
                        tab: tab,
                        foregroundColor: btnFg
                    )

                    URLBarExtensionsButton(
                        tab: tab,
                        foregroundColor: btnFg
                    )
                }

                URLBarMenuButton(
                    tab: tab,
                    foregroundColor: btnFg,
                    onShare: { sourceView, sourceRect in
                        shareCurrentPage(tab: tab, sourceView: sourceView, sourceRect: sourceRect)
                    }
                )

                if isInSplitView {
                    if density == .regular {
                        URLBarButton(
                            systemName: "rectangle.split.2x1.slash",
                            isEnabled: true,
                            foregroundColor: btnFg,
                            action: {
                                tabManager.unsplitTab(tab)
                            }
                        )
                        .linoShortcutHelp("Unsplit Tab", for: KeyboardShortcuts.Tabs.unsplit)
                    }

                    URLBarButton(
                        systemName: "xmark",
                        isEnabled: true,
                        foregroundColor: btnFg,
                        action: {
                            tabManager.closeTab(tab: tab)
                        }
                    )
                    .help(L10n.string("Close Tab"))
                }

                if showsTrailingWindowChrome, sidebarManager.sidebarPosition == .secondary {
                    URLBarButton(
                        systemName: "sidebar.right",
                        isEnabled: true,
                        foregroundColor: btnFg,
                        action: onSidebarToggle
                    )
                    .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
                }
            }
            .opacity(isInSplitView && !isFocusedPane ? 0.68 : 1.0)
            .padding(4)
            .background(
                Rectangle()
                    .fill(effectiveBackgroundColor(for: tab))
                    .animation(.easeOut(duration: 0.2), value: tab.backgroundColorHex)
            )
            // Hidden button for keyboard shortcut (focused pane only to avoid duplicate triggers in Split View)
            .overlay {
                if isFocusedPane {
                    Button("") { startEditing() }
                        .linoShortcut(KeyboardShortcuts.Address.focus)
                        .opacity(0)
                        .allowsHitTesting(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyAddressURL)) { note in
                guard isFocusedPane else { return }
                if let sender = note.object as? NSWindow, let win = window, sender !== win { return }
                ClipboardUtils.copyWithToast(
                    tab.url.absoluteString,
                    toastManager: ToastManager.shared
                )
            }
        }
    }

    // MARK: - URL Display Field (non-editing)

    private func urlDisplayField(tab: Tab, isDark: Bool, btnFg: Color, density: PaneToolbarDensity) -> some View {
        let hostFg = isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.62)
        let titleFg = isDark ? Color.white.opacity(0.55) : Color.black.opacity(0.4)
        let iconFg = isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.5)
        let capsuleFill = isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.05)
        let capsuleStroke = isDark ? Color.white.opacity(0.08) : Color.clear
        let fontSize: CGFloat = switch density {
        case .regular: 14
        case .compact: 13
        case .ultraCompact: 12.5
        }

        return HStack(spacing: density == .regular ? 8 : 5) {
            // Security / loading indicator (hides idle shield in ultraCompact so domain gets maximum room)
            URLBarLoadingIndicator(
                tab: tab,
                navState: tab.navigationState,
                btnFg: iconFg,
                isDarkBackground: isDark,
                hideWhenIdle: density == .ultraCompact
            )

            ZStack(alignment: .leading) {
                CopiedURLOverlay(
                    foregroundColor: hostFg,
                    showCopiedAnimation: $showCopiedAnimation,
                    startWheelAnimation: $startWheelAnimation
                )

                // URL display
                let parts = URLDisplayUtils.displayParts(
                    url: tab.url,
                    title: tab.title,
                    showFull: density == .regular && toolbarManager.showFullURL
                )
                HStack(spacing: 0) {
                    Text(parts.host)
                        .font(.system(size: fontSize))
                        .foregroundColor(hostFg)
                    if density == .regular, let title = parts.title {
                        Text(" / \(title)")
                            .font(.system(size: fontSize))
                            .foregroundColor(titleFg)
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .truncationMode(density == .regular ? .middle : .tail)
                .opacity(showCopiedAnimation ? 0 : 1)
                .offset(y: showCopiedAnimation ? (startWheelAnimation ? -12 : 12) : 0)
                .animation(.easeOut(duration: 0.3), value: showCopiedAnimation)
                .animation(.easeOut(duration: 0.3), value: startWheelAnimation)
            }
            .font(.system(size: fontSize))
            .foregroundColor(hostFg)
            .frame(maxWidth: .infinity, alignment: .leading)

            if density == .regular {
                Button {
                    triggerCopy(tab.url.absoluteString)
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(iconFg)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .linoShortcutHelp("Copy URL", for: KeyboardShortcuts.Address.copyURL)
                .accessibilityLabel(Text("Copy URL"))
            }
        }
        .frame(height: 30)
        .padding(.horizontal, density == .regular ? 8 : 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(capsuleFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(capsuleStroke, lineWidth: 0.5)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { startEditing() }
    }

}

/// Isolates inline launcher typing & suggestion updates from the rest of `URLBar`
/// so keystrokes never re-evaluate sibling toolbar controls.
private struct URLBarInlineEditor: View {
    let tab: Tab
    // Keep the comparison baseline for the same lifetime as launcherInput.
    @State private var initialURL: String
    let isDark: Bool
    let baseFg: Color
    let onDismiss: () -> Void

    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var appState: AppState
    @Environment(\.theme) private var theme
    @Environment(\.windowServices) private var windowServices

    @StateObject private var launcherViewModel = LauncherViewModel()
    @State private var launcherInput: String
    @State private var isLauncherFocused = true
    @State private var mouseHasMoved = false
    @State private var mouseMonitor: Any?
    @State private var isDeletingLauncherInput = false

    init(tab: Tab, initialURL: String, isDark: Bool, baseFg: Color, onDismiss: @escaping () -> Void) {
        self.tab = tab
        _initialURL = State(initialValue: initialURL)
        self.isDark = isDark
        self.baseFg = baseFg
        self.onDismiss = onDismiss
        _launcherInput = State(initialValue: initialURL)
    }

    var body: some View {
        let iconFg = isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.5)
        let inputFg = isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.85)
        let capsuleFill = isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.06)
        let capsuleStroke = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.12)

        HStack(spacing: 8) {
            Image(systemName: (isValidURL(launcherInput) || launcherViewModel.inlineCompletion != nil) ? "globe" : "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(iconFg)
                .frame(width: 16, height: 16)

            LauncherTextField(
                text: $launcherInput,
                font: NSFont.systemFont(ofSize: 14, weight: .regular),
                onTab: {},
                onSubmit: {
                    launcherViewModel.submitAddressBarInput(
                        launcherInput,
                        initialURL: initialURL,
                        onNavigate: { tab.loadURL($0) },
                        onDismiss: onDismiss
                    )
                },
                onDelete: { false },
                onMoveUp: {
                    launcherViewModel.moveFocusedElement(.up)
                },
                onMoveDown: {
                    launcherViewModel.moveFocusedElement(.down)
                },
                cursorColor: baseFg.opacity(0.9),
                textColor: inputFg,
                placeholder: "Search the web or enter URL...",
                shouldFocus: isLauncherFocused,
                inlineCompletion: launcherViewModel.inlineCompletion,
                onDeletingChange: { isDeleting in
                    isDeletingLauncherInput = isDeleting
                },
                onClearInlineCompletion: {
                    launcherViewModel.clearInlineCompletion()
                },
                onCancel: onDismiss
            )
            .textFieldStyle(PlainTextFieldStyle())
            .onChange(of: launcherInput) { _, newValue in
                launcherViewModel.currentText = newValue
                launcherViewModel.searchHandler(newValue, isDeleting: isDeletingLauncherInput)
                isDeletingLauncherInput = false
            }
        }
        .onAppear {
            setupInlineLauncher()
        }
        .onDisappear {
            cleanupInlineLauncher()
        }
        .frame(height: 30)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(capsuleFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            capsuleStroke,
                            lineWidth: 1.2
                        )
                )
        )
        .overlay(alignment: .top) {
            suggestionsOverlay()
                .offset(y: 38)
                .transition(.opacity.combined(with: .offset(y: -6)))
        }
    }

    @ViewBuilder
    private func suggestionsOverlay() -> some View {
        if !launcherViewModel.suggestions.isEmpty {
            LauncherSuggestionsView(
                suggestions: launcherViewModel.suggestions,
                focusState: launcherViewModel.focusState,
                onHoverFocus: { id in
                    launcherViewModel.focusSuggestionFromHover(id)
                },
                onSelect: { suggestion in
                    launcherViewModel.executeSuggestion(suggestion)
                }
            )
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    BlurEffectView(material: .popover, blendingMode: .withinWindow)
                    theme.launcherMainBackground
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.1), radius: 20, x: 0, y: 10)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(theme.foreground.opacity(0.05), lineWidth: 1)
                    .padding(0.25)
                    .allowsHitTesting(false)
            )
            .environment(\.launcherMouseHasMoved, mouseHasMoved)
        }
    }

    private func setupInlineLauncher() {
        launcherViewModel.searchEngineService.setTheme(theme)
        if let windowServices {
            launcherViewModel.configure(
                tabManager: tabManager,
                historyManager: windowServices.historyManager,
                downloadManager: windowServices.downloadManager,
                appState: appState,
                privacyMode: windowServices.privacyMode,
                onSubmit: onLauncherSubmit,
                onDismiss: onDismiss,
                navigateInCurrentTab: true,
                showBookmarksOnEmptyQuery: false
            )
        }

        isLauncherFocused = true

        mouseHasMoved = false
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                mouseHasMoved = true
                if let monitor = mouseMonitor {
                    NSEvent.removeMonitor(monitor)
                    mouseMonitor = nil
                }
                return event
            }
        }
    }

    private func cleanupInlineLauncher() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        isLauncherFocused = false
        mouseHasMoved = false
        launcherViewModel.detachDependencies()
    }

    private func onLauncherSubmit(_ newInput: String? = nil) {
        let correctInput = newInput ?? launcherInput

        if let defaultEngine = launcherViewModel.searchEngineService.getDefaultSearchEngine(
            for: tabManager.activeContainer?.id
        ) {
            let customEngine = launcherViewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == defaultEngine.searchURL }
            let match = defaultEngine.toLauncherMatch(
                originalAlias: correctInput,
                customEngine: customEngine
            )
            if let url = launcherViewModel.searchEngineService.createSearchURL(for: match, query: correctInput) {
                tab.loadURL(url.absoluteString)
            }
        }
        onDismiss()
    }
}

private struct URLBarNavButtons: View {
    let tab: Tab
    @ObservedObject var navState: TabNavigationState
    let btnFg: Color
    var density: PaneToolbarDensity = .regular

    private var showsForwardButton: Bool {
        switch density {
        case .regular:
            return true
        case .compact:
            return navState.canGoForward
        case .ultraCompact:
            return false
        }
    }

    var body: some View {
        URLBarButton(
            systemName: "chevron.left",
            isEnabled: navState.canGoBack,
            foregroundColor: btnFg,
            action: { tab.goBack() }
        )
        .linoShortcutHelp("Go Back", for: KeyboardShortcuts.Navigation.back)

        if showsForwardButton {
            URLBarButton(
                systemName: "chevron.right",
                isEnabled: navState.canGoForward,
                foregroundColor: btnFg,
                action: { tab.goForward() }
            )
            .linoShortcutHelp("Go Forward", for: KeyboardShortcuts.Navigation.forward)
        }

        URLBarButton(
            systemName: "arrow.clockwise",
            isEnabled: true,
            foregroundColor: btnFg,
            action: { tab.reload() }
        )
        .linoShortcutHelp("Reload This Page", for: KeyboardShortcuts.Navigation.reload)
    }
}

private struct URLBarLoadingIndicator: View {
    let tab: Tab
    @ObservedObject var navState: TabNavigationState
    let btnFg: Color
    let isDarkBackground: Bool
    var hideWhenIdle: Bool = false

    var body: some View {
        if navState.isLoading || !hideWhenIdle {
            ZStack {
                if navState.isLoading {
                    ProgressView()
                        .colorScheme(isDarkBackground ? .dark : .light)
                        .scaleEffect(0.5)
                } else {
                    Image(systemName: tab.url.scheme == "https" ? "shield.lefthalf.filled" : "globe")
                        .font(.system(size: 12))
                        .foregroundColor(btnFg)
                }
            }
            .frame(width: 16, height: 16)
        }
    }
}
