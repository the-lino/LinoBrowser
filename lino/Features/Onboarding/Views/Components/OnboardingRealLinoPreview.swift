import AppKit
import SwiftData
import SwiftUI

/// Isolated in-memory sandbox that hosts real Lino production views (`ContainerView`,
/// `ContainerSwitcher`, `HomeView`, `URLBar`, `LauncherMain`, `GlobalMediaPlayer`,
/// `AgentEdgeGlowRepresentable`, `AgentCursorCanvas`) without touching disk or spawning WKWebViews.
@MainActor
final class OnboardingDemoSandbox: ObservableObject {
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    let tabManager: TabManager
    let historyManager: HistoryManager
    let downloadManager: DownloadManager
    let mediaController: MediaController
    let appState: AppState
    let privacyMode: PrivacyMode
    let sidebarManager: SidebarManager
    let toolbarManager: ToolbarManager
    let dialogManager: DialogManager
    let keyModifierListener: KeyModifierListener

    @Published var containers: [TabContainer] = []
    @Published var isSidebarCollapsed: Bool = false

    private(set) var workSpace: TabContainer?
    private(set) var personalSpace: TabContainer?
    private(set) var devSpace: TabContainer?
    private(set) var mediaTabID: UUID = UUID()
    private var lastImportSignature: String = ""

    init() {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container: ModelContainer
        do {
            container = try ModelContainer(
                for: TabContainer.self, Tab.self, Folder.self, History.self, Download.self,
                configurations: config
            )
        } catch {
            fatalError("Failed to create in-memory onboarding ModelContainer: \(error)")
        }

        let context = ModelContext(container)
        let media = MediaController()
        let history = HistoryManager(modelContainer: container, modelContext: context)
        let downloads = DownloadManager(modelContainer: container, modelContext: context)
        let tabs = TabManager(
            modelContainer: container,
            modelContext: context,
            mediaController: media,
            startBackgroundMaintenance: false
        )
        tabs.suppressesWebViewCreation = true
        tabs.defaultHistoryManager = history
        tabs.defaultDownloadManager = downloads

        self.modelContainer = container
        self.modelContext = context
        self.mediaController = media
        self.historyManager = history
        self.downloadManager = downloads
        self.tabManager = tabs
        self.appState = AppState()
        self.privacyMode = PrivacyMode(isPrivate: false)
        self.sidebarManager = SidebarManager()
        self.toolbarManager = ToolbarManager()
        self.dialogManager = DialogManager()
        self.keyModifierListener = KeyModifierListener()

        seedDefaultSpaces()
    }

    func seedDefaultSpaces() {
        clearAllContainers()

        let work = makeSpace(
            name: L10n.string("Work"),
            emoji: "💼",
            favorites: [
                ("GitHub", "https://github.com/the-lino/LinoBrowser"),
                ("Linear", "https://linear.app"),
                ("Notion", "https://notion.so"),
            ],
            pinned: [
                ("Product Roadmap", "https://linear.app/roadmap"),
            ],
            normal: [
                ("Lino Browser · Docs", "https://lino.browser/docs"),
                ("Release Notes", "https://github.com/the-lino/LinoBrowser/releases"),
                ("WebKit Blog", "https://webkit.org/blog"),
            ]
        )

        let personal = makeSpace(
            name: L10n.string("Personal"),
            emoji: "🌿",
            favorites: [
                ("YouTube", "https://youtube.com"),
                ("Apple", "https://apple.com"),
                ("Wikipedia", "https://wikipedia.org"),
            ],
            pinned: [
                ("Morning Reading", "https://news.ycombinator.com"),
            ],
            normal: [
                ("Design Talk · 4K", "https://video.lino.browser/design-talk"),
                ("SwiftUI Animation Guide", "https://developer.apple.com/documentation/swiftui"),
                ("Kyoto Trip Notes", "https://maps.apple.com"),
            ]
        )

        let dev = makeSpace(
            name: L10n.string("Dev"),
            emoji: "🛠️",
            favorites: [
                ("GitHub", "https://github.com"),
                ("Swift.org", "https://swift.org"),
                ("MDN", "https://developer.mozilla.org"),
            ],
            pinned: [
                ("localhost:3000", "http://localhost:3000"),
            ],
            normal: [
                ("the-lino / LinoBrowser", "https://github.com/the-lino/LinoBrowser"),
                ("Sparkle 2 Docs", "https://sparkle-project.org"),
                ("WebKit Standards", "https://webkit.org"),
            ]
        )

        self.workSpace = work
        self.personalSpace = personal
        self.devSpace = dev
        if let mediaTab = personal.tabs.first(where: { $0.title == "Design Talk · 4K" }) {
            self.mediaTabID = mediaTab.id
        }

        try? modelContext.save()
        refreshContainersList()
        selectSpace(index: 0, activateTab: false)
    }

    func selectSpace(index: Int, activateTab: Bool) {
        guard !containers.isEmpty else { return }
        let safeIndex = min(max(index, 0), containers.count - 1)
        let target = containers[safeIndex]
        tabManager.activateContainer(target, activateLastAccessedTab: false)
        if activateTab, let tab = primaryNormalTab(in: target) {
            tabManager.activateTab(tab)
        } else {
            tabManager.activeTab = nil
        }
    }

    func activateDemoTab(in spaceIndex: Int, tabIndex: Int = 0) {
        guard !containers.isEmpty else { return }
        let safeIndex = min(max(spaceIndex, 0), containers.count - 1)
        let target = containers[safeIndex]
        tabManager.activateContainer(target, activateLastAccessedTab: false)
        let normals = target.tabs
            .filter { $0.type == .normal }
            .sorted { $0.order > $1.order }
        if tabIndex < normals.count {
            tabManager.activateTab(normals[tabIndex])
        } else if let first = normals.first {
            tabManager.activateTab(first)
        }
    }

    func syncImportPreview(
        selectedSources: Set<ImportBrowserSource>,
        destination: ImportDestinationOption,
        mergedName: String,
        mergedEmoji: String
    ) {
        let ordered = ImportBrowserSource.allCases.filter { selectedSources.contains($0) }
        guard !ordered.isEmpty else {
            restoreDefaultSpacesIfNeeded()
            return
        }

        let signature = ordered.map(\.rawValue).joined(separator: ",")
            + "|" + destination.rawValue
            + "|" + mergedName + "|" + mergedEmoji
        guard signature != lastImportSignature else { return }
        lastImportSignature = signature

        clearAllContainers()

        switch destination {
        case .separateSpaces:
            for source in ordered {
                let emoji = source == .chrome ? "🧭" : (source == .safari ? "🦋" : (source == .arc ? "🌈" : "🦊"))
                _ = makeSpace(
                    name: source.shortName,
                    emoji: emoji,
                    favorites: [
                        ("GitHub", "https://github.com"),
                        ("YouTube", "https://youtube.com"),
                        ("Docs", "https://developer.apple.com"),
                    ],
                    pinned: [
                        ("\(source.shortName) Bookmarks", "https://lino.browser/bookmarks"),
                    ],
                    normal: [
                        ("\(source.shortName) History", "https://lino.browser/history"),
                        ("Saved Reading", "https://webkit.org"),
                    ]
                )
            }
        case .mergedNewSpace:
            let name = mergedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L10n.string("Imported")
                : mergedName
            _ = makeSpace(
                name: name,
                emoji: mergedEmoji,
                favorites: [
                    ("GitHub", "https://github.com"),
                    ("YouTube", "https://youtube.com"),
                    ("Docs", "https://developer.apple.com"),
                ],
                pinned: ordered.map { ("\($0.shortName) Bookmarks", "https://lino.browser/bookmarks") },
                normal: ordered.map { ("\($0.shortName) History", "https://lino.browser/history") }
            )
        case .existingSpace:
            _ = makeSpace(
                name: L10n.string("Default"),
                emoji: "🧭",
                favorites: [
                    ("GitHub", "https://github.com"),
                    ("YouTube", "https://youtube.com"),
                    ("Docs", "https://developer.apple.com"),
                ],
                pinned: ordered.map { ("\($0.shortName) Bookmarks", "https://lino.browser/bookmarks") },
                normal: [
                    ("Imported Tabs & History", "https://lino.browser/imported"),
                    ("Lino Start", "https://lino.browser"),
                ]
            )
        }

        try? modelContext.save()
        refreshContainersList()
        selectSpace(index: 0, activateTab: false)
    }

    func restoreDefaultSpacesIfNeeded() {
        guard !lastImportSignature.isEmpty else { return }
        lastImportSignature = ""
        seedDefaultSpaces()
    }

    @discardableResult
    func createDemoNewSpace() -> Int {
        let candidates: [(emoji: String, name: String)] = [
            ("🎨", L10n.string("Design")),
            ("📚", L10n.string("Reading")),
            ("✈️", L10n.string("Travel")),
        ]
        if containers.count >= 5 {
            selectSpace(index: containers.count - 1, activateTab: false)
            return containers.count - 1
        }
        let next = candidates[(containers.count - 3).magnitude > 2 ? 0 : max(0, containers.count - 3)]
        _ = makeSpace(
            name: next.name,
            emoji: next.emoji,
            favorites: [
                ("GitHub", "https://github.com"),
                ("Docs", "https://lino.browser"),
                ("Apple", "https://apple.com"),
            ],
            pinned: [],
            normal: [
                ("\(next.name) · Start", "https://lino.browser"),
            ]
        )
        try? modelContext.save()
        refreshContainersList()
        let newIndex = max(0, containers.count - 1)
        selectSpace(index: newIndex, activateTab: false)
        return newIndex
    }

    func setDemoMediaActive(_ active: Bool, floatingPiP: Bool) {
        if active {
            let session = MediaController.Session(
                tabID: mediaTabID,
                title: "Design Talk · 4K",
                pageURL: URL(string: "https://video.lino.browser/design-talk")!,
                favicon: nil,
                isPlaying: true,
                volume: 0.85,
                canGoNext: true,
                canGoPrevious: true,
                lastActive: Date(),
                wasPlayed: true,
                hasVideo: false,
                videoAspectRatio: 16.0 / 9.0
            )
            mediaController.setPreviewSession(session)
            mediaController.layoutState.isFloating = floatingPiP
        } else {
            mediaController.setPreviewSession(nil)
        }
    }

    // MARK: - Helpers

    private func primaryNormalTab(in container: TabContainer) -> Tab? {
        container.tabs
            .filter { $0.type == .normal }
            .sorted { $0.order > $1.order }
            .first
    }

    private func clearAllContainers() {
        tabManager.activeTab = nil
        tabManager.activeContainer = nil
        containers = []
        workSpace = nil
        personalSpace = nil
        devSpace = nil

        let existing = (try? modelContext.fetch(FetchDescriptor<TabContainer>())) ?? []
        guard !existing.isEmpty else { return }

        // Save child deletions before deleting parent containers so SwiftData never
        // dereferences an invalidated non-optional Tab.container inverse on macOS 15.
        for container in existing {
            for tab in Array(container.tabs) {
                modelContext.delete(tab)
            }
            for folder in Array(container.folders) {
                modelContext.delete(folder)
            }
        }
        try? modelContext.save()

        let remaining = (try? modelContext.fetch(FetchDescriptor<TabContainer>())) ?? []
        for container in remaining {
            modelContext.delete(container)
        }
        try? modelContext.save()
    }

    private func refreshContainersList() {
        let fetched = (try? modelContext.fetch(FetchDescriptor<TabContainer>())) ?? []
        containers = fetched
    }

    @discardableResult
    private func makeSpace(
        name: String,
        emoji: String,
        favorites: [(String, String)],
        pinned: [(String, String)],
        normal: [(String, String)]
    ) -> TabContainer {
        let space = TabContainer(name: name, emoji: emoji)
        modelContext.insert(space)

        var order = 100
        for (title, urlStr) in favorites {
            let tab = Tab(
                url: URL(string: urlStr) ?? URL(string: "https://lino.browser")!,
                title: title,
                container: space,
                type: .fav,
                order: order,
                isPrivate: false
            )
            tab.lastAccessedAt = Date()
            modelContext.insert(tab)
            space.tabs.append(tab)
            order -= 1
        }
        for (title, urlStr) in pinned {
            let tab = Tab(
                url: URL(string: urlStr) ?? URL(string: "https://lino.browser")!,
                title: title,
                container: space,
                type: .pinned,
                order: order,
                isPrivate: false
            )
            tab.lastAccessedAt = Date()
            modelContext.insert(tab)
            space.tabs.append(tab)
            order -= 1
        }
        for (title, urlStr) in normal {
            let tab = Tab(
                url: URL(string: urlStr) ?? URL(string: "https://lino.browser")!,
                title: title,
                container: space,
                type: .normal,
                order: order,
                isPrivate: false
            )
            tab.lastAccessedAt = Date()
            modelContext.insert(tab)
            space.tabs.append(tab)
            order -= 1
        }

        return space
    }
}

/// Persistent lower-band real Lino Browser window powered by `OnboardingDemoSandbox`.
/// Renders authentic Lino SwiftUI components at true desktop proportions, scaled cleanly
/// into the onboarding window, with calm one-shot demonstrations and instant reaction to user choices.
struct OnboardingRealLinoPreview: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @StateObject private var sandbox = OnboardingDemoSandbox()
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @AppStorage("ui.sidebar.position") private var sidebarPosition: SidebarPosition = .primary

    // Calm step-specific interactive demonstration states
    @State private var showFocusKeycapBadge = false
    @State private var launcherDemoInput: String = ""
    @State private var launcherDemoMatch: LauncherMatch?
    @State private var launcherDemoShowTabHint: Bool = false
    @State private var agentCursorState = AgentCursorState(
        point: CGPoint(x: 640, y: 230),
        status: "Reading page",
        isBusy: true,
        lastUpdatedAt: Date()
    )
    @State private var agentDemoClicked = false
    @State private var showCopiedToast = false
    @State private var showTabSwitcherOverlay = false
    @State private var showFloatingPiPCard = false
    @State private var showNewSpaceDialog = false
    @State private var plusButtonPulse = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }
    private let searchEngineService = SearchEngineService()

    // Desktop virtual dimensions scaled cleanly into the lower band.
    // Height 468pt comfortably fits HomeView's 324pt spacer + HomeShortcutsView without overflow.
    private let virtualSize = CGSize(width: 1180, height: 468)

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / virtualSize.width, proxy.size.height / virtualSize.height)
            let renderedWidth = virtualSize.width * scale
            let renderedHeight = virtualSize.height * scale

            realBrowserShell
                .frame(width: virtualSize.width, height: virtualSize.height, alignment: .top)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 18,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 18,
                        style: .continuous
                    )
                )
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: renderedWidth, height: renderedHeight, alignment: .topLeading)
                .shadow(
                    color: Color.black.opacity(colors.isDark ? 0.32 : 0.09),
                    radius: 18,
                    y: 4
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .modelContainer(sandbox.modelContainer)
        .environmentObject(sandbox.tabManager)
        .environmentObject(sandbox.historyManager)
        .environmentObject(sandbox.downloadManager)
        .environmentObject(sandbox.mediaController)
        .environmentObject(sandbox.appState)
        .environmentObject(sandbox.privacyMode)
        .environmentObject(sandbox.sidebarManager)
        .environmentObject(sandbox.toolbarManager)
        .environmentObject(sandbox.dialogManager)
        .environmentObject(sandbox.keyModifierListener)
        .task(id: viewModel.currentStep) {
            await runStepEntryChoreography(for: viewModel.currentStep)
        }
        .onChange(of: viewModel.selectedSources) { _, _ in
            if viewModel.currentStep == .importData {
                syncImportSandbox()
            }
        }
        .onChange(of: viewModel.destinationOption) { _, _ in
            if viewModel.currentStep == .importData {
                syncImportSandbox()
            }
        }
        .onChange(of: viewModel.demoSidebarFocusTrigger) { _, _ in
            guard viewModel.currentStep == .appearance else { return }
            Task { await playSidebarCollapseOnce() }
        }
        .onChange(of: viewModel.demoSpaceIndex) { _, newIndex in
            guard viewModel.currentStep == .spaces else { return }
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.32)) {
                sandbox.selectSpace(index: newIndex, activateTab: false)
            }
        }
        .onChange(of: viewModel.spacesGuideTrigger) { _, _ in
            guard viewModel.currentStep == .spaces else { return }
            Task { await handleSpacesGuideAction(viewModel.spacesGuideFocus) }
        }
        .onChange(of: viewModel.demoShortcutTrigger) { _, _ in
            guard viewModel.currentStep == .mediaAndShortcuts else { return }
            Task { await triggerShortcutDemo(viewModel.demoShortcutAction) }
        }
        .onChange(of: settings.globalDefaultSearchEngine) { _, _ in
            if viewModel.currentStep == .searchEngine {
                Task { await playSearchEngineDemoOnce() }
            }
        }
        .onChange(of: settings.agentInterfaceEnabled) { _, enabled in
            if viewModel.currentStep == .privacyAndAgent, enabled {
                Task { await playAgentCursorDemoOnce() }
            }
        }
        .onDisappear {
            sandbox.setDemoMediaActive(false, floatingPiP: false)
        }
    }

    // MARK: - Authentic Browser Shell

    private var realBrowserShell: some View {
        HStack(spacing: 0) {
            if sidebarPosition == .primary {
                realSidebarPane
                realContentPane
            } else {
                realContentPane
                realSidebarPane
            }
        }
        .background(theme.subtleWindowBackgroundColor)
        .background(
            BlurEffectView(material: .underWindowBackground, blendingMode: .withinWindow)
        )
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 18,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 18,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 18,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 18,
                style: .continuous
            )
            .stroke(colors.hairlineStrong, lineWidth: 1.25)
        )
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34), value: sidebarPosition)
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.38), value: sandbox.isSidebarCollapsed)
    }

    // MARK: - Real Sidebar (`ContainerView` + `GlobalMediaPlayer` + `ContainerSwitcher`)

    private var realSidebarPane: some View {
        VStack(spacing: 0) {
            // Authentic top traffic lights & settings gear (`SidebarHeader` visual parity)
            if sidebarPosition == .primary {
                HStack(spacing: 0) {
                    HStack(spacing: 7) {
                        Circle().fill(Color(hex: "#FF5F57")).frame(width: 11.5, height: 11.5)
                        Circle().fill(Color(hex: "#FEBC2E")).frame(width: 11.5, height: 11.5)
                        Circle().fill(Color(hex: "#28C840")).frame(width: 11.5, height: 11.5)
                    }
                    Spacer()
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .frame(height: 40)
            } else {
                Spacer().frame(height: 10)
            }

            // Real ContainerView (FavTabsGrid + PinnedTabsList + NormalTabsList + real TabItem)
            if let activeContainer = sandbox.tabManager.activeContainer ?? sandbox.containers.first {
                ContainerView(
                    container: activeContainer,
                    selectedContainer: activeContainer.name,
                    containers: sandbox.containers
                )
                .id(activeContainer.id)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .opacity(viewModel.currentStep == .spaces ? 0.62 : 1.0)
                .allowsHitTesting(false)
            }

            // Real GlobalMediaPlayer docked in sidebar bottom when on Media & Shortcuts step
            if viewModel.currentStep == .mediaAndShortcuts, !showFloatingPiPCard, sandbox.mediaController.isVisible {
                GlobalMediaPlayer(
                    layoutState: sandbox.mediaController.layoutState,
                    containerSize: virtualSize
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Contextual callout pointing directly at the bottom Space switcher or `+` button
            if viewModel.currentStep == .spaces {
                spacesBottomBarCallout
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }

            // Real ContainerSwitcher + interactive `+` bottom controls
            let isSpacesStep = viewModel.currentStep == .spaces
            let highlightSwitcher = isSpacesStep && viewModel.spacesGuideFocus == .switcher
            let highlightPlus = isSpacesStep && viewModel.spacesGuideFocus == .createNew

            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .opacity(isSpacesStep ? 0.45 : 1.0)

                ContainerSwitcher(allowsReordering: false) { selected in
                    withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.28)) {
                        sandbox.tabManager.activateContainer(selected, activateLastAccessedTab: false)
                        if let idx = sandbox.containers.firstIndex(where: { $0.id == selected.id }) {
                            viewModel.demoSpaceIndex = idx
                        }
                        if isSpacesStep {
                            viewModel.spacesGuideFocus = .switcher
                            showNewSpaceDialog = false
                        }
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(highlightSwitcher ? theme.accent.opacity(0.14) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(highlightSwitcher ? theme.accent : Color.clear, lineWidth: 1.75)
                )
                .shadow(
                    color: highlightSwitcher ? theme.accent.opacity(0.28) : .clear,
                    radius: 8,
                    y: 0
                )

                Button {
                    guard isSpacesStep else { return }
                    performHapticFeedback(pattern: .alignment)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        viewModel.spacesGuideFocus = .createNew
                        showNewSpaceDialog.toggle()
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13.5, weight: highlightPlus ? .bold : .medium))
                        .foregroundStyle(highlightPlus ? .white : .secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(highlightPlus ? theme.accent : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(highlightPlus ? Color.white.opacity(0.3) : Color.clear, lineWidth: 1)
                        )
                        .shadow(
                            color: highlightPlus ? theme.accent.opacity(0.45) : .clear,
                            radius: plusButtonPulse ? 10 : 6,
                            y: 0
                        )
                        .scaleEffect(highlightPlus && plusButtonPulse ? 1.08 : 1.0)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(isSpacesStep)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: viewModel.spacesGuideFocus)
            .animation(.easeInOut(duration: 0.25), value: plusButtonPulse)
        }
        .frame(width: sandbox.isSidebarCollapsed ? 0 : 260)
        .opacity(sandbox.isSidebarCollapsed ? 0 : 1)
        .clipped()
    }

    private var spacesBottomBarCallout: some View {
        let isCreateFocus = viewModel.spacesGuideFocus == .createNew

        return VStack(alignment: isCreateFocus ? .trailing : .center, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: isCreateFocus ? "plus.circle.fill" : "hand.tap.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(
                    isCreateFocus
                        ? L10n.string("Click + to add a Space")
                        : L10n.string("Click icons to switch Spaces")
                )
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(theme.accent))
            .shadow(color: theme.accent.opacity(0.32), radius: 8, y: 3)

            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 8))
                .foregroundStyle(theme.accent)
                .padding(.trailing, isCreateFocus ? 10 : 0)
                .offset(y: -2)
        }
        .frame(maxWidth: .infinity, alignment: isCreateFocus ? .trailing : .center)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isCreateFocus)
    }

    // MARK: - Real Content Pane

    private var realContentPane: some View {
        ZStack {
            switch viewModel.currentStep {
            case .language, .appearance, .importData, .ready, .cover:
                realHomeCanvas
            case .searchEngine:
                realLauncherDemoCanvas
            case .privacyAndAgent:
                realPrivacyAndAgentCanvas
            case .spaces:
                realSpacesDetailCanvas
            case .mediaAndShortcuts:
                realMediaShortcutsCanvas
            }

            // Calm ⌘S hint during appearance sidebar fold demo
            if viewModel.currentStep == .appearance, showFocusKeycapBadge {
                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            PreviewKeycap(label: "⌘", highlighted: sandbox.isSidebarCollapsed)
                            PreviewKeycap(label: "S", highlighted: sandbox.isSidebarCollapsed)
                        }
                        Text(sandbox.isSidebarCollapsed ? L10n.string("Sidebar hidden") : L10n.string("Sidebar visible"))
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(colors.textSecondary)
                    }
                    .padding(.bottom, 22)
                }
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 12,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 12,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 12,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 12,
                style: .continuous
            )
            .stroke(colors.hairline, lineWidth: 0.75)
        )
        .padding(.top, 8)
        .padding(.trailing, sidebarPosition == .primary ? 8 : (sandbox.isSidebarCollapsed ? 8 : 0))
        .padding(.leading, sidebarPosition == .secondary ? 8 : (sandbox.isSidebarCollapsed ? 8 : 0))
        .padding(.bottom, 0)
    }

    // MARK: - Real HomeView Canvas

    private var realHomeCanvas: some View {
        ZStack {
            theme.background
            HomeView()
                .padding(.bottom, -32)
                .offset(y: -24)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    // MARK: - Search Engine Preview Canvas (.searchEngine)

    private var realLauncherDemoCanvas: some View {
        ZStack(alignment: .top) {
            realHomeCanvas
                .opacity(0.16)

            Color.black.opacity(colors.isDark ? 0.22 : 0.08)

            VStack(spacing: 14) {
                previewLauncherBar
                    .frame(width: 620)
                    .allowsHitTesting(false)

                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        PreviewKeycap(label: "⌘", highlighted: true)
                        PreviewKeycap(label: "T", highlighted: true)
                    }
                    Text("·")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.textMuted)
                    Text(L10n.string("Type alias +"))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(colors.textSecondary.opacity(0.85))
                    PreviewKeycap(
                        label: "Tab",
                        highlighted: launcherDemoShowTabHint || launcherDemoMatch != nil
                    )
                }
            }
            .padding(.top, 82)
        }
    }

    private var previewLauncherBar: some View {
        HStack(alignment: .center, spacing: 11) {
            previewLauncherLeadingIcon
                .frame(width: 20, height: 20)
                .animation(.easeOut(duration: 0.16), value: launcherDemoMatch?.text)

            Text(
                launcherDemoInput.isEmpty
                    ? L10n.string("Search the web or enter url...")
                    : launcherDemoInput
            )
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(
                launcherDemoInput.isEmpty
                    ? Color(.placeholderTextColor)
                    : colors.textPrimary
            )
            .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background {
            ZStack {
                BlurEffectView(material: .popover, blendingMode: .withinWindow)
                theme.launcherMainBackground
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(
                color: Color.black.opacity(colors.isDark ? 0.24 : 0.08),
                radius: 16, x: 0, y: 6
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(theme.foreground.opacity(0.08), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private var previewLauncherLeadingIcon: some View {
        if let match = launcherDemoMatch, !match.icon.isEmpty, NSImage(named: match.icon) != nil {
            Image(match.icon)
                .resizable()
                .scaledToFit()
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
        } else {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(Color(.placeholderTextColor))
        }
    }

    // MARK: - Real URLBar + Real AgentEdgeGlow + Real AgentCursorCanvas (.privacyAndAgent)

    private var realPrivacyAndAgentCanvas: some View {
        let agentEnabled = settings.agentInterfaceEnabled
        let adBlockOn = settings.adBlocking

        return ZStack {
            VStack(spacing: 0) {
                URLBar(onSidebarToggle: {})
                    .allowsHitTesting(false)

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 16) {
                    // Native AdBlock status bar
                    HStack(spacing: 10) {
                        Image(systemName: adBlockOn ? "shield.lefthalf.filled.badge.checkmark" : "shield.slash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(adBlockOn ? colors.positive : colors.textMuted)

                        Text(
                            adBlockOn
                                ? L10n.string("12 ads & trackers blocked cleanly")
                                : L10n.string("Ad Blocking paused")
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.textPrimary)

                        Spacer()

                        if agentEnabled {
                            Text(L10n.string("Isolated Space"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule(style: .continuous).fill(theme.accent.opacity(0.14)))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(colors.recessed))

                    // Sample webpage card that real AgentCursorCanvas interacts with
                    VStack(alignment: .leading, spacing: 12) {
                        RoundedRectangle(cornerRadius: 4).fill(colors.textPrimary.opacity(0.20)).frame(width: 260, height: 12)
                        RoundedRectangle(cornerRadius: 4).fill(colors.textPrimary.opacity(0.10)).frame(maxWidth: .infinity).frame(height: 8)
                        RoundedRectangle(cornerRadius: 4).fill(colors.textPrimary.opacity(0.10)).frame(width: 420, height: 8)

                        HStack(spacing: 12) {
                            HStack(spacing: 7) {
                                Image(systemName: agentDemoClicked ? "checkmark.circle.fill" : "sparkles")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text(agentDemoClicked ? L10n.string("Summary Extracted") : L10n.string("Inspect Page"))
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(agentDemoClicked ? colors.positive : theme.accent)
                            )

                            if !adBlockOn {
                                Text("AD · TRACKER BANNER")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(colors.textMuted)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(Color.orange.opacity(0.16))
                                    )
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.surface))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(colors.hairline, lineWidth: 1))

                    Spacer(minLength: 0)
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.background)
            }

            // REAL CoreAnimation 9-slice AgentEdgeGlow + REAL AgentCursorCanvas
            if agentEnabled {
                AgentEdgeGlowRepresentable(cornerRadius: 12, roundTopCorners: true)
                    .allowsHitTesting(false)
                    .transition(.opacity)

                AgentCursorCanvas(state: agentCursorState)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: agentEnabled)
        .animation(.easeInOut(duration: 0.24), value: adBlockOn)
    }

    // MARK: - Real Spaces Switcher & `+` Create Dialog Canvas (.spaces)

    private var realSpacesDetailCanvas: some View {
        let activeSpace = sandbox.tabManager.activeContainer ?? sandbox.containers.first

        return ZStack {
            realHomeCanvas
                .opacity(showNewSpaceDialog ? 0.32 : 1.0)
                .blur(radius: showNewSpaceDialog ? 1.5 : 0)

            // Subtle top active-Space status pill (pure informational reflection of bottom bar)
            if !showNewSpaceDialog, let activeSpace {
                VStack {
                    HStack(spacing: 8) {
                        Text(activeSpace.emoji)
                            .font(.system(size: 15))
                        Text(activeSpace.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(colors.textPrimary)
                        Text("·")
                            .foregroundStyle(colors.textMuted)
                        Text(L10n.string("Isolated tabs, cookies, proxy & environment"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(colors.textSecondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule(style: .continuous).fill(colors.surface))
                    .overlay(Capsule(style: .continuous).stroke(colors.hairlineStrong, lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
                    .padding(.top, 20)
                    .id(activeSpace.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))

                    Spacer()
                }
            }

            // Authentic preview of Lino's real `Create a new Space` dialog when `+` is clicked/focused
            if showNewSpaceDialog {
                Color.black.opacity(colors.isDark ? 0.28 : 0.14)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            showNewSpaceDialog = false
                            viewModel.spacesGuideFocus = .switcher
                        }
                    }

                authenticNewSpaceDialogPreview
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: showNewSpaceDialog)
    }

    /// Mirrors Lino's real `NewContainerDialog` (`NewContainerButton.swift`) using the exact
    /// same `LinoIcons`, `theme.popoverBackground`, `LinoButton`, and copy.
    private var authenticNewSpaceDialogPreview: some View {
        let nextPreviewEmoji = sandbox.containers.count <= 3 ? "🎨" : (sandbox.containers.count == 4 ? "📚" : "✈️")
        let nextPreviewName = sandbox.containers.count <= 3
            ? L10n.string("Design")
            : (sandbox.containers.count == 4 ? L10n.string("Reading") : L10n.string("Travel"))

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    LinoIcons(icon: .spaceCards, size: .custom(36), color: theme.mutedForeground)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Create a new Space")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        Text("Choose a name and icon")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.mutedForeground)
                    }
                }

                HStack(spacing: 8) {
                    Text(nextPreviewEmoji)
                        .font(.system(size: 14))
                        .frame(width: 34, height: 34)
                        .background(theme.mutedBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )

                    HStack {
                        Text(nextPreviewName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(theme.mutedBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(theme.accent.opacity(0.65), lineWidth: 1)
                    )
                }

                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("Spaces are an isolated profiles with their own history, passwords, configs, etc.")
                        .font(.system(size: 11))
                }
                .foregroundStyle(theme.mutedForeground)

                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.accent)
                    Text(L10n.string("Per-Space proxy & browser fingerprint can be configured anytime in Settings"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.foreground.opacity(0.85))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(theme.mutedBackground.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            showNewSpaceDialog = false
                            viewModel.spacesGuideFocus = .switcher
                        }
                    }
                    Spacer()
                    LinoButton(label: "Save") {
                        performHapticFeedback(pattern: .generic)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            let createdIdx = sandbox.createDemoNewSpace()
                            viewModel.demoSpaceIndex = createdIdx
                            showNewSpaceDialog = false
                            viewModel.spacesGuideFocus = .switcher
                        }
                    }
                }
            }
            .frame(width: 410)
            .padding(16)
            .background(theme.popoverMutedBackground)
            .cornerRadius(11)
            .overlay {
                ConditionallyConcentricRectangle(cornerRadius: 11)
                    .stroke(theme.border, lineWidth: 0.5)
            }
        }
        .padding(3)
        .background(theme.popoverBackground)
        .cornerRadius(14)
        .shadow(color: .black.opacity(0.25), radius: 22, y: 8)
    }

    // MARK: - Real Media PiP & Fast Shortcuts Canvas (.mediaAndShortcuts)

    private var realMediaShortcutsCanvas: some View {
        ZStack {
            VStack(spacing: 0) {
                URLBar(onSidebarToggle: {})
                    .allowsHitTesting(false)

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 14) {
                    RoundedRectangle(cornerRadius: 5).fill(colors.textPrimary.opacity(0.20)).frame(width: 280, height: 14)
                    RoundedRectangle(cornerRadius: 4).fill(colors.textPrimary.opacity(0.11)).frame(maxWidth: .infinity).frame(height: 8)
                    RoundedRectangle(cornerRadius: 4).fill(colors.textPrimary.opacity(0.11)).frame(width: 480, height: 8)

                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colors.recessed)
                        .frame(height: 180)
                        .overlay(
                            VStack(spacing: 8) {
                                Image(systemName: "doc.richtext")
                                    .font(.system(size: 24, weight: .light))
                                    .foregroundStyle(colors.textMuted)
                                Text("developer.apple.com/documentation/swiftui")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(colors.textSecondary)
                            }
                        )

                    Spacer(minLength: 0)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.background)
            }

            // Copied URL hint matching Lino's CopiedURLOverlay on ⌘⇧C
            if showCopiedToast {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(colors.positive)
                        Text(L10n.string("URL Copied"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(colors.textPrimary)
                        HStack(spacing: 3) {
                            PreviewKeycap(label: "⌘", highlighted: true)
                            PreviewKeycap(label: "⇧", highlighted: true)
                            PreviewKeycap(label: "C", highlighted: true)
                        }
                    }
                    .padding(.top, 56)

                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Floating Tab Switcher preview matching FloatingTabSwitcher aesthetic on ⌃Tab
            if showTabSwitcherOverlay {
                Color.black.opacity(0.22)
                    .transition(.opacity)

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        previewSwitcherCard(title: "Design Talk · 4K", host: "video.lino.browser", selected: false)
                        previewSwitcherCard(title: "SwiftUI Animation Guide", host: "developer.apple.com", selected: true)
                        previewSwitcherCard(title: "Kyoto Trip Notes", host: "maps.apple.com", selected: false)
                    }
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            PreviewKeycap(label: "⌃", highlighted: true)
                            PreviewKeycap(label: "Tab", highlighted: true)
                        }
                        Text(L10n.string("Quick Tab Switcher"))
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(colors.textSecondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .background(BlurEffectView(material: .popover, blendingMode: .withinWindow))
                .background(theme.background.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(colors.hairlineStrong, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 22, y: 10)
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }

            // Floating PiP card using REAL GlobalMediaPlayer
            if showFloatingPiPCard, sandbox.mediaController.isVisible {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        GlobalMediaPlayer(
                            layoutState: sandbox.mediaController.layoutState,
                            containerSize: virtualSize
                        )
                        .frame(width: 280)
                        .shadow(color: Color.black.opacity(0.22), radius: 18, y: 8)
                        .allowsHitTesting(false)
                        .padding(18)
                    }
                }
                .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: showFloatingPiPCard)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: showCopiedToast)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: showTabSwitcherOverlay)
    }

    private func previewSwitcherCard(title: String, host: String, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? theme.accent.opacity(0.18) : colors.recessed)
                .frame(width: 176, height: 104)
                .overlay(
                    VStack(spacing: 6) {
                        Image(systemName: selected ? "doc.text.fill" : "globe")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(selected ? theme.accent : colors.textSecondary)
                        Text(host)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(colors.textSecondary)
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selected ? theme.accent : colors.hairline, lineWidth: selected ? 2 : 1)
                )

            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? colors.textPrimary : colors.textSecondary)
                .lineLimit(1)
                .frame(width: 176, alignment: .leading)
        }
    }

    // MARK: - Calm One-Shot Step Choreography

    private func runStepEntryChoreography(for step: OnboardingStep) async {
        // Reset transient overlays cleanly when changing step
        sandbox.isSidebarCollapsed = false
        showFocusKeycapBadge = false
        showCopiedToast = false
        showTabSwitcherOverlay = false
        showFloatingPiPCard = false
        showNewSpaceDialog = false
        plusButtonPulse = false
        sandbox.setDemoMediaActive(false, floatingPiP: false)

        if step != .importData {
            sandbox.restoreDefaultSpacesIfNeeded()
        }

        switch step {
        case .cover, .language, .ready:
            sandbox.selectSpace(index: 0, activateTab: false)

        case .appearance:
            sandbox.selectSpace(index: 0, activateTab: false)
            // Gentle one-shot sidebar collapse demo after a calm pause
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .appearance else { return }
            await playSidebarCollapseOnce()

        case .searchEngine:
            sandbox.selectSpace(index: 0, activateTab: false)
            await playSearchEngineDemoOnce()

        case .importData:
            syncImportSandbox()

        case .privacyAndAgent:
            sandbox.activateDemoTab(in: 0, tabIndex: 0)
            if settings.agentInterfaceEnabled {
                await playAgentCursorDemoOnce()
            }

        case .spaces:
            viewModel.spacesGuideFocus = .switcher
            viewModel.demoSpaceIndex = 0
            sandbox.selectSpace(index: 0, activateTab: false)
            // Calm one-shot guide: spotlight bottom Space switcher -> switch once -> spotlight `+` button
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .spaces else { return }
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34)) {
                viewModel.demoSpaceIndex = 1
                sandbox.selectSpace(index: 1, activateTab: false)
            }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .spaces else { return }
            await handleSpacesGuideAction(.createNew)

        case .mediaAndShortcuts:
            sandbox.activateDemoTab(in: 1, tabIndex: 1)
            sandbox.setDemoMediaActive(true, floatingPiP: false)
            viewModel.demoShortcutAction = .pip
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .mediaAndShortcuts else { return }
            await triggerShortcutDemo(.pip)
        }
    }

    private func handleSpacesGuideAction(_ focus: OnboardingSpacesGuideFocus) async {
        switch focus {
        case .switcher:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                showNewSpaceDialog = false
                viewModel.spacesGuideFocus = .switcher
            }
            let count = max(1, sandbox.containers.count)
            let nextIndex = (viewModel.demoSpaceIndex + 1) % count
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.32)) {
                viewModel.demoSpaceIndex = nextIndex
                sandbox.selectSpace(index: nextIndex, activateTab: false)
            }

        case .createNew:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                viewModel.spacesGuideFocus = .createNew
                plusButtonPulse = true
            }
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .spaces else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                plusButtonPulse = false
                showNewSpaceDialog = true
            }
        }
    }

    private func syncImportSandbox() {
        sandbox.syncImportPreview(
            selectedSources: viewModel.selectedSources,
            destination: viewModel.destinationOption,
            mergedName: viewModel.mergedSpaceName,
            mergedEmoji: viewModel.mergedSpaceEmoji
        )
    }

    private func playSidebarCollapseOnce() async {
        withAnimation(.easeOut(duration: 0.22)) {
            showFocusKeycapBadge = true
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .appearance else { return }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.42)) {
            sandbox.isSidebarCollapsed = true
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .appearance else { return }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.42)) {
            sandbox.isSidebarCollapsed = false
        }
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .appearance else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            showFocusKeycapBadge = false
        }
    }

    private func playSearchEngineDemoOnce() async {
        searchEngineService.setTheme(theme)
        let selectedName = settings.globalDefaultSearchEngine ?? "Google"
        let engine = searchEngineService.getSearchEngine(byName: selectedName)
            ?? searchEngineService.getSearchEngine(.google)
        let alias = engine?.aliases.last ?? engine?.aliases.first ?? "g"

        launcherDemoMatch = nil
        launcherDemoShowTabHint = false
        launcherDemoInput = ""

        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .searchEngine else { return }

        // Gently type the real alias
        for ch in alias {
            launcherDemoInput.append(ch)
            try? await Task.sleep(nanoseconds: 130_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .searchEngine else { return }
        }

        withAnimation(.easeOut(duration: 0.2)) {
            launcherDemoShowTabHint = true
        }
        try? await Task.sleep(nanoseconds: 650_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .searchEngine else { return }

        if let engine {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                launcherDemoMatch = engine.toLauncherMatch(originalAlias: alias)
                launcherDemoInput = engine.isAIChat
                    ? L10n.string("Summarize this article")
                    : L10n.string("macOS native WebKit browser")
                launcherDemoShowTabHint = false
            }
        }
    }

    private func playAgentCursorDemoOnce() async {
        agentDemoClicked = false
        agentCursorState = AgentCursorState(
            point: CGPoint(x: 680, y: 270),
            status: L10n.string("Inspecting page"),
            isBusy: true,
            lastUpdatedAt: Date()
        )
        try? await Task.sleep(nanoseconds: 650_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .privacyAndAgent, settings.agentInterfaceEnabled else { return }

        agentCursorState = AgentCursorState(
            point: CGPoint(x: 112, y: 224),
            status: L10n.string("Clicking element"),
            isBusy: true,
            lastUpdatedAt: Date()
        )
        try? await Task.sleep(nanoseconds: 900_000_000)
        guard !Task.isCancelled, viewModel.currentStep == .privacyAndAgent, settings.agentInterfaceEnabled else { return }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            agentDemoClicked = true
        }
        agentCursorState = AgentCursorState(
            point: CGPoint(x: 112, y: 224),
            status: L10n.string("Done"),
            isBusy: false,
            lastUpdatedAt: Date()
        )
    }

    private func triggerShortcutDemo(_ action: OnboardingShortcutDemoAction) async {
        showCopiedToast = false
        showTabSwitcherOverlay = false
        showFloatingPiPCard = false

        switch action {
        case .pip:
            sandbox.setDemoMediaActive(true, floatingPiP: false)
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .mediaAndShortcuts else { return }
            sandbox.setDemoMediaActive(true, floatingPiP: true)
            showFloatingPiPCard = true

        case .copyURL:
            sandbox.setDemoMediaActive(true, floatingPiP: false)
            showCopiedToast = true
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled, viewModel.currentStep == .mediaAndShortcuts else { return }
            showCopiedToast = false

        case .tabSwitcher:
            sandbox.setDemoMediaActive(true, floatingPiP: false)
            showTabSwitcherOverlay = true
        }
    }
}

private struct PreviewKeycap: View {
    let label: String
    var highlighted: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(highlighted ? .white : colors.textPrimary.opacity(0.85))
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(highlighted ? theme.accent : colors.recessed)
            )
            .animation(.easeOut(duration: 0.15), value: highlighted)
    }
}
