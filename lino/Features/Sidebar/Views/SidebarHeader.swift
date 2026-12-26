//
//  SidebarHeader.swift
//  lino
//

import SwiftUI

struct SidebarHeader: View {
    let isFullscreen: Bool

    @Environment(\.theme) private var theme
    @EnvironmentObject var sidebarManager: SidebarManager
    @EnvironmentObject var toolbarManager: ToolbarManager

    private var sidebarIcon: String {
        sidebarManager.sidebarPosition == .secondary ? "sidebar.right" : "sidebar.left"
    }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarManager.sidebarPosition != .secondary, !isFullscreen {
                WindowControls(isFullscreen: isFullscreen)
                    .frame(height: 30)
            }

            if toolbarManager.isToolbarHidden {
                SidebarHiddenToolbarNavButtons(sidebarIcon: sidebarIcon)
            } else {
                Spacer()
                SidebarSettingsButton()
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 38)
    }
}

/// Only mounted when the top URL bar is hidden so `SidebarHeader` never subscribes to `TabManager`
/// during normal browsing.
private struct SidebarHiddenToolbarNavButtons: View {
    let sidebarIcon: String
    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var sidebarManager: SidebarManager

    var body: some View {
        HStack(spacing: 0) {
            if sidebarManager.sidebarPosition == .primary {
                URLBarButton(
                    systemName: sidebarIcon,
                    isEnabled: true,
                    foregroundColor: theme.foreground.opacity(0.7),
                    action: { sidebarManager.toggleSidebar() }
                )
                .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
                Spacer()
            }

            URLBarButton(
                systemName: "chevron.left",
                isEnabled: tabManager.activeTab?.canGoBack ?? false,
                foregroundColor: theme.foreground.opacity(0.7),
                action: {
                    if let activeTab = tabManager.activeTab {
                        activeTab.goBack()
                    }
                }
            )
            .linoShortcutHelp("Go Back", for: KeyboardShortcuts.Navigation.back)

            URLBarButton(
                systemName: "chevron.right",
                isEnabled: tabManager.activeTab?.canGoForward ?? false,
                foregroundColor: theme.foreground.opacity(0.7),
                action: {
                    if let activeTab = tabManager.activeTab {
                        activeTab.goForward()
                    }
                }
            )
            .linoShortcutHelp("Go Forward", for: KeyboardShortcuts.Navigation.forward)

            URLBarButton(
                systemName: "arrow.clockwise",
                isEnabled: tabManager.activeTab != nil,
                foregroundColor: theme.foreground.opacity(0.7),
                action: {
                    if let activeTab = tabManager.activeTab {
                        activeTab.reload()
                    }
                }
            )
            .linoShortcutHelp("Reload This Page", for: KeyboardShortcuts.Navigation.reload)

            if sidebarManager.sidebarPosition == .secondary {
                Spacer()
                SidebarSettingsButton()
                URLBarButton(
                    systemName: sidebarIcon,
                    isEnabled: true,
                    foregroundColor: theme.foreground.opacity(0.7),
                    action: { sidebarManager.toggleSidebar() }
                )
                .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
            } else {
                SidebarSettingsButton()
            }
        }
    }
}

private struct SidebarSettingsButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false

    var body: some View {
        Button {
            openWindow(id: "settings")
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(.secondary)
                .frame(width: 30, height: 30)
                .background(isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.1) : .clear)
                .cornerRadius(8)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .help("Settings")
    }
}
