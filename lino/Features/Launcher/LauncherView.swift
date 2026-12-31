import AppKit
import SwiftUI

struct LauncherView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var historyManager: HistoryManager
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var privacyMode: PrivacyMode
    @Environment(\.theme) private var theme

    @StateObject private var viewModel = LauncherViewModel()

    @State private var input = ""
    @State private var isVisible = false
    @State private var isDismissing = false
    @State private var isTextFieldFocused = false
    @State private var match: LauncherMatch?
    @State private var mouseHasMoved = false
    @State private var mouseMonitor: Any?

    var clearOverlay: Bool? = false

    /// Home page embeds an always-on search box (`clearOverlay: true`).
    /// That instance must not be driven by the modal `showLauncher` flag or play the modal entrance spring.
    private var isEmbeddedHomeLauncher: Bool { clearOverlay == true }
    private var isPresented: Bool { isEmbeddedHomeLauncher || isVisible }

    private var splitLauncherAxis: SplitViewAxis? {
        guard case let .splitView(_, axis) = appState.launcherTargetMode else { return nil }
        return axis
    }

    private func onTabPress() {
        guard !input.isEmpty else { return }
        if let searchEngine = viewModel.searchEngineService.findSearchEngine(for: input) {
            let customEngine = viewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == searchEngine.searchURL }
            match = searchEngine.toLauncherMatch(
                originalAlias: input,
                customEngine: customEngine
            )
            input = ""
        }
    }

    private func onSubmit(_ newInput: String? = nil) {
        let correctInput = newInput ?? input
        var engineToUse = match

        if engineToUse == nil,
           let defaultEngine = viewModel.searchEngineService.getDefaultSearchEngine(
               for: tabManager.activeContainer?.id
           )
        {
            let customEngine = viewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == defaultEngine.searchURL }
            engineToUse = defaultEngine.toLauncherMatch(
                originalAlias: correctInput,
                customEngine: customEngine
            )
        }

        if let engine = engineToUse,
           let url = viewModel.searchEngineService.createSearchURL(for: engine, query: correctInput)
        {
            if !isEmbeddedHomeLauncher,
               case let .splitView(anchorTabID, axis) = appState.launcherTargetMode,
               let anchorTab = tabManager.activeContainer?.tabs.first(where: { $0.id == anchorTabID })
                   ?? tabManager.activeTab
            {
                tabManager.openURLInSplitView(
                    url,
                    alongside: anchorTab,
                    axis: axis,
                    historyManager: historyManager,
                    downloadManager: downloadManager
                )
            } else {
                tabManager
                    .openTab(
                        url: url,
                        historyManager: historyManager,
                        downloadManager: downloadManager,
                        isPrivate: privacyMode.isPrivate
                    )
            }
        }
        dismissLauncher()
    }

    /// Collapse the home search suggestions without hiding the always-on search box.
    private func collapseEmbeddedLauncher() {
        isTextFieldFocused = false
        viewModel.reset()
        input = ""
        match = nil
        isDismissing = false
        isVisible = true
    }

    private func dismissLauncher() {
        if isEmbeddedHomeLauncher {
            collapseEmbeddedLauncher()
            return
        }
        guard !isDismissing else { return }
        isDismissing = true
        withAnimation(.easeOut(duration: 0.14)) {
            isVisible = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            appState.showLauncher = false
            appState.resetLauncherMode()
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Keep a full-bleed layout anchor so the ZStack stays window-sized.
            // Without it, removing the scrim collapses the stack to the search
            // field's intrinsic height and the outer max-frame centers it downward.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

            // AppKit scrim keeps dismiss-on-tap working under PassThroughHostingView.
            // Home embeds a transparent scrim only while focused so outside taps can
            // collapse suggestions without blocking shortcuts when collapsed.
            if !isEmbeddedHomeLauncher || isTextFieldFocused {
                OverlayScrimRepresentable(opacity: isEmbeddedHomeLauncher ? 0 : 0.3) {
                    if isEmbeddedHomeLauncher {
                        collapseEmbeddedLauncher()
                    } else if tabManager.activeTab != nil {
                        dismissLauncher()
                    }
                }
                .ignoresSafeArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isPresented ? 1.0 : 0.0)
                .animation(isEmbeddedHomeLauncher ? nil : .easeOut(duration: 0.18), value: isPresented)
                .allowsHitTesting(true)
            }

            LauncherMain(
                text: $input,
                match: $match,
                isFocused: $isTextFieldFocused,
                autoFocus: !isEmbeddedHomeLauncher,
                splitTargetAxis: isEmbeddedHomeLauncher ? nil : splitLauncherAxis,
                onTabPress: onTabPress,
                onSubmit: onSubmit,
                onCancel: {
                    if isEmbeddedHomeLauncher {
                        if isTextFieldFocused || !viewModel.suggestions.isEmpty || !input.isEmpty || match != nil {
                            collapseEmbeddedLauncher()
                        }
                    } else if tabManager.activeTab != nil {
                        dismissLauncher()
                    }
                },
                viewModel: viewModel
            )
            .gradientAnimatingBorder(
                color: match?.color ?? .clear,
                trigger: match != nil
            )
            .padding(.horizontal, 20)
            .offset(y: isPresented ? 250 : 242)
            // Top anchor: suggestions land a frame after focus; a centered scale makes the top edge jump as height grows.
            .scaleEffect(isPresented ? 1.0 : 0.96, anchor: .top)
            .opacity(isPresented ? 1.0 : 0.0)
            .onAppear {
                isDismissing = false
                if isEmbeddedHomeLauncher {
                    isVisible = true
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        isVisible = true
                    }
                }
                // Modal launcher auto-focuses; home search stays collapsed until tapped.
                if !isEmbeddedHomeLauncher {
                    isTextFieldFocused = true
                }
                if !appState.launcherSearchText.isEmpty {
                    input = appState.launcherSearchText
                    appState.launcherSearchText = ""
                    isTextFieldFocused = true
                }
                viewModel.searchEngineService.setTheme(theme)
                viewModel.configure(
                    tabManager: tabManager,
                    historyManager: historyManager,
                    downloadManager: downloadManager,
                    appState: appState,
                    privacyMode: privacyMode,
                    onSubmit: onSubmit,
                    onDismiss: { dismissLauncher() },
                    splitTargetMode: isEmbeddedHomeLauncher ? .newTab : appState.launcherTargetMode
                )
                if isTextFieldFocused, viewModel.suggestions.isEmpty {
                    viewModel.currentText = input
                    viewModel.searchHandler(input)
                }
                mouseHasMoved = false
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                    mouseHasMoved = true
                    if let monitor = mouseMonitor {
                        NSEvent.removeMonitor(monitor)
                        mouseMonitor = nil
                    }
                    return event
                }
            }
            .onDisappear {
                if let monitor = mouseMonitor {
                    NSEvent.removeMonitor(monitor)
                    mouseMonitor = nil
                }
                viewModel.detachDependencies()
                input = ""
                match = nil
                isTextFieldFocused = false
            }
            .onChange(of: appState.showLauncher) { _, newValue in
                // Embedded home search stays visible even when the modal launcher closes.
                if isEmbeddedHomeLauncher {
                    isDismissing = false
                    isVisible = true
                    return
                }
                if newValue {
                    isDismissing = false
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        isVisible = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isVisible = false
                    }
                }
            }
            .onChange(of: isTextFieldFocused) { _, focused in
                if focused {
                    if viewModel.suggestions.isEmpty || viewModel.currentText != input {
                        viewModel.currentText = input
                        viewModel.searchHandler(input)
                    }
                } else if isEmbeddedHomeLauncher {
                    viewModel.reset()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.launcherMouseHasMoved, mouseHasMoved)
        .onExitCommand {
            if isEmbeddedHomeLauncher {
                if isTextFieldFocused || !viewModel.suggestions.isEmpty || !input.isEmpty || match != nil {
                    collapseEmbeddedLauncher()
                }
            } else if tabManager.activeTab != nil {
                dismissLauncher()
            }
        }
    }
}
