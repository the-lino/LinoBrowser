import SwiftUI

struct LinoSidebarCommands: Commands {
    @AppStorage("AppAppearance") private var appearanceRaw: String = AppAppearance.system.rawValue
    @AppStorage("ui.sidebar.hidden") private var isSidebarHidden: Bool = false
    @AppStorage("ui.sidebar.position") private var sidebarPosition: SidebarPosition = .primary
    @AppStorage("ui.toolbar.hidden") private var isToolbarHidden: Bool = false
    @AppStorage("ui.toolbar.showfullurl") private var showFullURL: Bool = false
    @ObservedObject private var localizationManager = LocalizationManager.shared
    @ObservedObject private var shortcutManager = CustomKeyboardShortcutManager.shared

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            // APPEARANCE
            Picker("Appearance", selection: Binding(
                get: { AppAppearance(rawValue: appearanceRaw) ?? .system },
                set: { newValue in
                    appearanceRaw = newValue.rawValue
                    NotificationCenter.default.post(
                        name: .setAppearance,
                        object: NSApp.keyWindow,
                        userInfo: ["appearance": newValue.rawValue]
                    )
                }
            )) {
                ForEach(AppAppearance.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Divider()

            // VISIBILITY
            Button(isSidebarHidden ? L10n.string("Show Sidebar") : L10n.string("Hide Sidebar")) {
                NotificationCenter.default.post(name: .toggleSidebar, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.App.toggleSidebar.keyboardShortcut)

            Button(isToolbarHidden ? L10n.string("Show Toolbar") : L10n.string("Hide Toolbar")) {
                NotificationCenter.default.post(name: .toggleToolbar, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.App.toggleToolbar.keyboardShortcut)

            Divider()

            // LAYOUT
            Button(sidebarPosition == .primary ? L10n.string("Right Side Tabs") : L10n.string("Left Side Tabs")) {
                NotificationCenter.default.post(name: .toggleSidebarPosition, object: NSApp.keyWindow)
            }

            Button(showFullURL ? L10n.string("Hide Full URL") : L10n.string("Show Full URL")) {
                NotificationCenter.default.post(name: .toggleFullURL, object: NSApp.keyWindow)
            }
            Divider()
        }
    }
}

struct LinoCommands: Commands {
    @ObservedObject private var localizationManager = LocalizationManager.shared
    @ObservedObject private var shortcutManager = CustomKeyboardShortcutManager.shared
    @ObservedObject private var onboardingController = OnboardingWindowController.shared
    @Environment(\.openWindow) private var openWindow

    private var isFirstLaunchLocked: Bool {
        onboardingController.isFirstLaunchActive
    }

    @MainActor
    private func blockIfFirstLaunchOnboardingRequired() -> Bool {
        if let appDelegate = NSApp.delegate as? AppDelegate {
            return appDelegate.presentFirstLaunchOnboardingIfNeeded()
        }
        if onboardingController.isFirstLaunchActive {
            onboardingController.bringToFront()
            return true
        }
        return false
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                if let appDelegate = NSApp.delegate as? AppDelegate {
                    appDelegate.openNewBrowserWindow(isPrivate: false)
                } else {
                    openWindow(id: "normal")
                }
            }
            .keyboardShortcut(KeyboardShortcuts.Window.new.keyboardShortcut)
            .disabled(isFirstLaunchLocked)

            Button("New Private Window") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                if let appDelegate = NSApp.delegate as? AppDelegate {
                    appDelegate.openNewBrowserWindow(isPrivate: true)
                } else {
                    openWindow(id: "private")
                }
            }
            .keyboardShortcut(KeyboardShortcuts.Window.newPrivate.keyboardShortcut)
            .disabled(isFirstLaunchLocked)

            Button("New Tab") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                NotificationCenter.default.post(name: .showLauncher, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.new.keyboardShortcut)
            .disabled(isFirstLaunchLocked)

            Divider()

            ImportDataButton()
                .disabled(isFirstLaunchLocked)

            Divider()

            Button("Close Tab") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                if let keyWindow = NSApp.keyWindow, isAuxiliaryWindow(keyWindow) {
                    keyWindow.performClose(nil)
                } else {
                    NotificationCenter.default.post(name: .closeActiveTab, object: NSApp.keyWindow)
                }
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.close.keyboardShortcut)
            .disabled(isFirstLaunchLocked)

            Button("Close Window") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                NSApp.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(isFirstLaunchLocked)
        }

        CommandGroup(after: .undoRedo) {
            Button("Find in Page") {
                NotificationCenter.default.post(name: .findInPage, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Edit.find.keyboardShortcut)

            Divider()

            Button("Copy URL") {
                NotificationCenter.default.post(name: .copyAddressURL, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Address.copyURL.keyboardShortcut)
        }

        CommandMenu("Navigation") {
            Button("Reload Page") {
                NotificationCenter.default.post(name: .reloadPage, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.reload.keyboardShortcut)

            Button("Clear Cache & Reload") {
                NotificationCenter.default.post(name: .clearCacheAndReload, object: NSApp.keyWindow)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button("Clear Cookies & Reload") {
                NotificationCenter.default.post(name: .clearCookiesAndReload, object: NSApp.keyWindow)
            }
            .keyboardShortcut("r", modifiers: [.command, .option, .shift])

            Menu("Clear Data") {
                Button("Clear Cache") {
                    NotificationCenter.default.post(name: .clearSpaceCache, object: NSApp.keyWindow)
                }
                .keyboardShortcut(KeyboardShortcuts.ClearData.clearCache.keyboardShortcut)

                Button("Clear Cookies") {
                    NotificationCenter.default.post(name: .clearSpaceCookies, object: NSApp.keyWindow)
                }
                .keyboardShortcut(KeyboardShortcuts.ClearData.clearCookies.keyboardShortcut)

                Button("Clear History") {
                    NotificationCenter.default.post(name: .clearSpaceHistory, object: NSApp.keyWindow)
                }
                .keyboardShortcut(KeyboardShortcuts.ClearData.clearHistory.keyboardShortcut)
            }

            Divider()

            Button("Back") {
                NotificationCenter.default.post(name: .goBack, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.back.keyboardShortcut)

            Button("Forward") {
                NotificationCenter.default.post(name: .goForward, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.forward.keyboardShortcut)

            Divider()

            Button("Zoom In") {
                NotificationCenter.default.post(name: .zoomIn, object: NSApp.keyWindow)
            }
            .keyboardShortcut("=", modifiers: .command)

            Button("Zoom Out") {
                NotificationCenter.default.post(name: .zoomOut, object: NSApp.keyWindow)
            }
            .keyboardShortcut("-", modifiers: .command)

            Button("Actual Size") {
                NotificationCenter.default.post(name: .zoomReset, object: NSApp.keyWindow)
            }
            .keyboardShortcut("0", modifiers: .command)

            Divider()

            Button("Developer Tools") {
                NotificationCenter.default.post(name: .openDevTools, object: NSApp.keyWindow)
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }

        CommandMenu("Tabs") {
            Button("Reopen Closed Tab") {
                NotificationCenter.default.post(name: .restoreLastTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.restore.keyboardShortcut)

            Divider()

            Button("Pin Tab") {
                NotificationCenter.default.post(name: .togglePinTab, object: NSApp.keyWindow)
            }.keyboardShortcut(KeyboardShortcuts.Tabs.pin.keyboardShortcut)

            Divider()

            Button("New Split View") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                NotificationCenter.default.post(name: .newSplitView, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.newSplit.keyboardShortcut)
            .disabled(isFirstLaunchLocked)

            Button("Switch Split Pane") {
                NotificationCenter.default.post(name: .focusAdjacentSplitPane, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.focusAdjacentSplit.keyboardShortcut)

            Button("Swap Split Panes") {
                NotificationCenter.default.post(name: .swapSplitPanes, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.swapSplit.keyboardShortcut)

            Button("Toggle Split Orientation") {
                NotificationCenter.default.post(name: .toggleSplitAxis, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.toggleSplitAxis.keyboardShortcut)

            Button("Unsplit Tab") {
                NotificationCenter.default.post(name: .unsplitActiveTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.unsplit.keyboardShortcut)

            Button("Unsplit All") {
                NotificationCenter.default.post(name: .unsplitAllSplitPanes, object: NSApp.keyWindow)
            }

            Divider()

            Button("Next Tab") {
                NotificationCenter.default.post(name: .nextTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.next.keyboardShortcut)

            Button("Previous Tab") {
                NotificationCenter.default.post(name: .previousTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.previous.keyboardShortcut)

            Divider()

            // Quick Tab Selection (1–9)
            ForEach(1 ... 9, id: \.self) { index in
                Button("Tab \(index)") {
                    NotificationCenter.default.post(
                        name: .selectTabAtIndex,
                        object: NSApp.keyWindow,
                        userInfo: ["index": index]
                    )
                }
                .keyboardShortcut(KeyboardShortcuts.Tabs.keyboardShortcut(for: index))
            }
        }

        CommandMenu("Passwords") {
            Button("Manage Passwords") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                UserDefaults.standard.set(
                    SettingsTab.passwords.rawValue,
                    forKey: SettingsContentView.selectedTabDefaultsKey
                )
                openWindow(id: "settings")
            }
            .disabled(isFirstLaunchLocked)

            Button("Import Passwords from CSV...") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                PasswordCSVTransferHelper.importCSVWithToast()
            }
            .disabled(isFirstLaunchLocked)

            #if DEBUG
                Divider()
                Menu("Debug: Passkey Prompt" as String) {
                    Button("Sign In (Phone QR)" as String) {
                        PasskeyPromptCoordinator.shared.presentDebugPreview(.phoneQR)
                    }
                    .keyboardShortcut("p", modifiers: [.command, .option, .control])
                    Button("Create Passkey" as String) {
                        PasskeyPromptCoordinator.shared.presentDebugPreview(.chooseCreate)
                    }
                    Button("Choose Saved Passkey" as String) {
                        PasskeyPromptCoordinator.shared.presentDebugPreview(
                            .chooseLocalGet(PasskeyPromptCoordinator.debugPreviewCandidates)
                        )
                    }
                }
                Menu("Debug: Password Autofill" as String) {
                    Button("Fill Suggestions" as String) { postDebugPasswordAutofill("fill") }
                        .keyboardShortcut("o", modifiers: [.command, .option, .control])
                    Button("Generated Password" as String) { postDebugPasswordAutofill("generate") }
                    Button("Save Password" as String) { postDebugPasswordAutofill("save") }
                        .keyboardShortcut("s", modifiers: [.command, .option, .control])
                    Button("Update Password" as String) { postDebugPasswordAutofill("update") }
                    Button("Save on Insecure Page" as String) { postDebugPasswordAutofill("insecure") }
                }
            #endif
        }

        CommandGroup(replacing: .appInfo) {
            Button("About Lino") { showAboutWindow() }
            Button("Check for Updates") {
                UpdateService.shared.checkForUpdates()
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                openWindow(id: "settings")
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(isFirstLaunchLocked)
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to Lino...") {
                guard !blockIfFirstLaunchOnboardingRequired() else { return }
                OnboardingWindowController.shared.show(mode: .revisit) { preferredContainerID in
                    if let appDelegate = NSApp.delegate as? AppDelegate {
                        appDelegate.openBrowserWindowAfterOnboarding(preferredContainerId: preferredContainerID)
                    }
                }
            }
            .disabled(isFirstLaunchLocked)
        }
    }

    // MARK: - Utility Helpers

    #if DEBUG
        private func postDebugPasswordAutofill(_ kind: String) {
            NotificationCenter.default.post(name: .debugPasswordAutofill, object: NSApp.keyWindow, userInfo: ["kind": kind])
        }
    #endif

    private func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        if OnboardingWindowController.shared.isOnboardingWindow(window) {
            return true
        }
        let auxiliaryTitles = [
            "Settings", "Passwords", "Welcome",
            L10n.string("Settings"), L10n.string("Passwords"), L10n.string("Welcome")
        ]
        return auxiliaryTitles.contains(window.title)
    }

    private func showAboutWindow() {
        let alert = NSAlert()
        alert.messageText = L10n.string("Lino Browser")
        alert.informativeText = """
        \(L10n.format("Version %@", getAppVersion()))

        \(L10n.string("Fast, secure, and beautiful browser built for macOS."))

        © 2026 Lino Browser
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.runModal()
    }

    private func getAppVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L10n.string("Unknown")
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? L10n.string("Unknown")
        return "\(version) (\(build))"
    }
}
