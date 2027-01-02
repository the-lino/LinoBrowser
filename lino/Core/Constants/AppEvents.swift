import Foundation

extension Notification.Name {
    static let toggleSidebar = Notification.Name("ToggleSidebar")
    static let toggleSidebarPosition = Notification.Name("ToggleSidebarPosition")
    static let copyAddressURL = Notification.Name("CopyAddressURL")

    static let showLauncher = Notification.Name("ShowLauncher")
    static let closeActiveTab = Notification.Name("CloseActiveTab")
    static let restoreLastTab = Notification.Name("RestoreLastTab")
    static let findInPage = Notification.Name("FindInPage")
    static let toggleFullURL = Notification.Name("ToggleFullURL")
    static let reloadPage = Notification.Name("ReloadPage")
    static let goBack = Notification.Name("GoBack")
    static let goForward = Notification.Name("GoForward")
    /// Posted when a tab finishes a navigation (including bfcache back/forward).
    static let tabDidFinishNavigation = Notification.Name("TabDidFinishNavigation")
    static let togglePinTab = Notification.Name("TogglePinTab")
    static let newSplitView = Notification.Name("NewSplitView")
    static let focusAdjacentSplitPane = Notification.Name("FocusAdjacentSplitPane")
    static let swapSplitPanes = Notification.Name("SwapSplitPanes")
    static let toggleSplitAxis = Notification.Name("ToggleSplitAxis")
    static let unsplitActiveTab = Notification.Name("UnsplitActiveTab")
    static let unsplitAllSplitPanes = Notification.Name("UnsplitAllSplitPanes")
    static let nextTab = Notification.Name("NextTab")
    static let previousTab = Notification.Name("PreviousTab")
    static let toggleToolbar = Notification.Name("ToggleToolbar")
    static let selectTabAtIndex = Notification.Name("SelectTabAtIndex") // userInfo: ["index": Int]
    static let debugPasswordAutofill = Notification.Name("DebugPasswordAutofill") // userInfo: ["kind": String]

    // Per-window settings/events
    static let setAppearance = Notification.Name("SetAppearance") // userInfo: ["appearance": String]

    /// AppDelegate → UI routing
    static let openURL = Notification.Name("OpenURL") // userInfo: ["url": URL]

    // Cache and cookies
    static let clearCacheAndReload = Notification.Name("ClearCacheAndReload")
    static let clearCookiesAndReload = Notification.Name("ClearCookiesAndReload")
    static let clearSpaceCache = Notification.Name("ClearSpaceCache")
    static let clearSpaceCookies = Notification.Name("ClearSpaceCookies")
    static let clearSpaceHistory = Notification.Name("ClearSpaceHistory")
    static let spacePrivacySettingsChanged = Notification.Name("SpacePrivacySettingsChanged")
    static let adBlockRulesDidUpdate = Notification.Name("AdBlockRulesDidUpdate")
    static let spaceEnvironmentSettingsChanged = Notification.Name("SpaceEnvironmentSettingsChanged")
    static let tabContainersDidChange = Notification.Name("TabContainersDidChange")
    static let singBoxDidRestart = Notification.Name("SingBoxDidRestart")
    static let passwordManagerSettingsChanged = Notification.Name("PasswordManagerSettingsChanged")
    static let reattachWebExtensionsForSpace = Notification.Name("ReattachWebExtensionsForSpace") // userInfo: ["spaceID": UUID]

    /// Developer tools & zoom
    static let openDevTools = Notification.Name("OpenDevTools")
    static let zoomIn = Notification.Name("ZoomIn")
    static let zoomOut = Notification.Name("ZoomOut")
    static let zoomReset = Notification.Name("ZoomReset")

    /// App lifecycle
    static let quitRequested = Notification.Name("QuitRequested")
    static let openSettingsWindow = Notification.Name("OpenSettingsWindow")
    static let openWelcomeWindow = Notification.Name("OpenWelcomeWindow")
    static let browserDataDidImport = Notification.Name("BrowserDataDidImport")
}
