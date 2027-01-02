import AppKit
import SwiftUI

enum SettingsTab: String, Hashable, CaseIterable {
    case general
    case spaces
    case proxies
    case extensions
    case passwords
    case shortcuts
    case searchEngines

    static func resolve(rawValue: String) -> SettingsTab {
        if rawValue == "userscripts" || rawValue == "webExtensions" {
            return .extensions
        }
        return SettingsTab(rawValue: rawValue) ?? .general
    }

    var title: String {
        switch self {
        case .general: return L10n.string("General")
        case .spaces: return L10n.string("Spaces")
        case .proxies: return L10n.string("Proxies")
        case .extensions: return L10n.string("Extensions")
        case .passwords: return L10n.string("Passwords")
        case .shortcuts: return L10n.string("Shortcuts")
        case .searchEngines: return L10n.string("Search")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .spaces: return "rectangle.3.group"
        case .proxies: return "network"
        case .extensions: return "puzzlepiece.extension"
        case .passwords: return "key.horizontal"
        case .shortcuts: return "command"
        case .searchEngines: return "magnifyingglass"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            return L10n.string("Browser defaults, app behavior, and software updates.")
        case .spaces:
            return L10n.string("Space-specific defaults, proxy routing, and isolated environments.")
        case .proxies:
            return L10n.string("Manage proxy nodes, then select one per Space in Spaces or the top-right '⋯' menu.")
        case .extensions:
            return L10n.string("Browser extensions and userscripts for your Spaces.")
        case .passwords:
            return L10n.string("Password manager integration, vault access, and autofill behavior.")
        case .shortcuts:
            return L10n.string("Keyboard shortcuts and command mappings.")
        case .searchEngines:
            return L10n.string("Default search providers, AI engines, and custom shortcuts.")
        }
    }
}

enum ExtensionsSettingsSubtab: String, Hashable, CaseIterable {
    case extensions
    case userscripts

    var title: String {
        switch self {
        case .extensions: return L10n.string("Extensions")
        case .userscripts: return L10n.string("Userscripts")
        }
    }
}

@MainActor
func openSettingsTab(_ tab: SettingsTab) {
    UserDefaults.standard.set(
        tab.rawValue,
        forKey: SettingsContentView.selectedTabDefaultsKey
    )

    if let existingSettings = NSApp.windows.first(where: {
        $0.identifier?.rawValue.contains("settings") == true
            || $0.title == "Settings"
            || $0.title == L10n.string("Settings")
    }) {
        existingSettings.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return
    }

    let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible })
    NotificationCenter.default.post(name: .openSettingsWindow, object: hostWindow)
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()
    @Published var shouldPresentBrowserImportSheet = false
    @Published var preferredImportContainerID: UUID?
}

@MainActor
func openBrowserDataImporter(preferredContainerID: UUID? = nil) {
    SettingsNavigationState.shared.preferredImportContainerID = preferredContainerID
    SettingsNavigationState.shared.shouldPresentBrowserImportSheet = true
    openSettingsTab(.general)
}

@MainActor
func openProxiesSettings() {
    openSettingsTab(.proxies)
}

@MainActor
func openUserscriptsSettings() {
    UserDefaults.standard.set(
        ExtensionsSettingsSubtab.userscripts.rawValue,
        forKey: SettingsContentView.selectedExtensionsSubtabDefaultsKey
    )
    openSettingsTab(.extensions)
}

@MainActor
func openWebExtensionsSettings() {
    UserDefaults.standard.set(
        ExtensionsSettingsSubtab.extensions.rawValue,
        forKey: SettingsContentView.selectedExtensionsSubtabDefaultsKey
    )
    openSettingsTab(.extensions)
}

struct SettingsWindowRoot: View {
    @ObservedObject private var localizationManager = LocalizationManager.shared
    @StateObject private var dialogManager = DialogManager()

    var body: some View {
        SettingsContentView()
            .dialogs(manager: dialogManager)
            .environmentObject(dialogManager)
            .environmentObject(ToastManager.shared)
            .environmentObject(localizationManager)
            .environment(\.locale, localizationManager.locale)
            .withTheme()
    }
}

struct SettingsContentView: View {
    static let selectedTabDefaultsKey = "settings.selectedTab"
    static let selectedExtensionsSubtabDefaultsKey = "settings.extensions.subtab"

    @Environment(\.theme) private var theme
    @AppStorage(Self.selectedTabDefaultsKey) private var selectionRawValue: String = SettingsTab.general.rawValue

    private var selection: Binding<SettingsTab> {
        Binding(
            get: { SettingsTab.resolve(rawValue: selectionRawValue) },
            set: { selectionRawValue = $0.rawValue }
        )
    }

    private var selectedTab: SettingsTab {
        SettingsTab.resolve(rawValue: selectionRawValue)
    }

    private var detailCornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 13
        } else {
            return 6
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 204)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 0) {
                detailHeader
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.background)
            .clipShape(RoundedRectangle(cornerRadius: detailCornerRadius, style: .continuous))
            .shadow(
                color: .black.opacity(theme.colorScheme == .dark ? 0.25 : 0.12),
                radius: detailCornerRadius,
                x: 0,
                y: 2
            )
            .padding(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 6))
        }
        .background(theme.subtleWindowBackgroundColor)
        .background(
            BlurEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
        )
        .toast(manager: ToastManager.shared)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                SettingsSidebarItem(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    action: {
                        selection.wrappedValue = tab
                    }
                )
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 46)
        .padding(.bottom, 12)
    }

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selectedTab.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .frame(height: 24, alignment: .leading)

                Text(selectedTab.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 18, alignment: .leading)
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 14)

            SettingsHairline()
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsView()
        case .spaces:
            SpacesSettingsView()
        case .proxies:
            ProxiesSettingsView()
        case .extensions:
            ExtensionsHubSettingsView()
        case .passwords:
            PasswordsSettingsView()
        case .shortcuts:
            ShortcutsSettingsView()
        case .searchEngines:
            SearchEngineSettingsView()
        }
    }
}

private struct SettingsSidebarItem: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 16, height: 16)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer()
            }
            .foregroundStyle(
                isSelected
                    ? .white
                    : (isHovered ? theme.foreground : theme.mutedForeground)
            )
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.accent
                            : (isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
