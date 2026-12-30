import AppKit
import SwiftUI

private final class ExtensionAnchorBox {
    weak var view: NSView?
}

struct URLBarExtensionsButton: View {
    @ObservedObject var tab: Tab
    let foregroundColor: Color

    @ObservedObject private var store = WebExtensionStore.shared
    @ObservedObject private var userscriptStore = UserscriptStore.shared
    @State private var isHovering = false
    @State private var isPopoverPresented = false
    @State private var anchorBox = ExtensionAnchorBox()

    private var enabledExtensions: [WebExtensionRecord] {
        guard #available(macOS 15.4, *) else { return [] }
        _ = store.versionToken
        return store.enabledExtensions(for: tab.container.id, isPrivate: tab.isPrivate)
    }

    private var hasUserscripts: Bool {
        !tab.isPrivate && (!userscriptStore.scripts.isEmpty || !tab.userscriptMenuCommands.isEmpty)
    }

    private var shouldShowButton: Bool {
        !enabledExtensions.isEmpty || hasUserscripts
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 10
        } else {
            return 6
        }
    }

    var body: some View {
        if shouldShowButton {
            Button {
                isPopoverPresented.toggle()
            } label: {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(
                        isHovering || isPopoverPresented
                            ? foregroundColor
                            : foregroundColor.opacity(0.7)
                    )
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                isHovering || isPopoverPresented
                                    ? foregroundColor.opacity(0.1)
                                    : Color.clear
                            )
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .onHover { isHovering = $0 }
            .help(L10n.string("Extensions"))
            .background(
                ExtensionAnchorSourceView(
                    spaceID: tab.container.id,
                    isPrivate: tab.isPrivate
                ) { view in
                    anchorBox.view = view
                    if #available(macOS 15.4, *) {
                        WebExtensionManager.shared.registerToolbarAnchorView(
                            view,
                            spaceID: tab.container.id,
                            isPrivate: tab.isPrivate
                        )
                    }
                }
            )
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                URLBarExtensionsPopover(
                    tab: tab,
                    extensions: enabledExtensions,
                    anchorView: anchorBox.view,
                    onClose: { isPopoverPresented = false }
                )
                .environment(\.locale, LocalizationManager.shared.locale)
                .withTheme()
            }
        }
    }
}

private struct URLBarExtensionsPopover: View {
    @ObservedObject var tab: Tab
    let extensions: [WebExtensionRecord]
    let anchorView: NSView?
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @ObservedObject private var userscriptStore = UserscriptStore.shared
    @State private var didToggleUserscript = false
    @State private var isManageHovered = false

    private var matchingScripts: [UserscriptRecord] {
        guard !tab.isPrivate else { return [] }
        return userscriptStore.scripts.filter {
            UserscriptURLMatcher.matches(metadata: $0.metadata, url: tab.url)
        }
    }

    private var otherScripts: [UserscriptRecord] {
        guard !tab.isPrivate else { return [] }
        return userscriptStore.scripts.filter {
            !UserscriptURLMatcher.matches(metadata: $0.metadata, url: tab.url)
        }
    }

    private var hasUserscriptsSection: Bool {
        !tab.isPrivate && (!userscriptStore.scripts.isEmpty || !tab.userscriptMenuCommands.isEmpty)
    }

    private var totalItemCount: Int {
        let activeScripts = matchingScripts.filter { $0.isEnabled(in: tab.container.id) }.count
        return extensions.count + activeScripts
    }

    private var totalRowCount: Int {
        extensions.count + tab.userscriptMenuCommands.count + userscriptStore.scripts.count
    }

    private var subtleDivider: some View {
        Rectangle()
            .fill(theme.foreground.opacity(0.08))
            .frame(height: 1)
            .padding(.vertical, 4)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(L10n.string(title))
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(theme.mutedForeground.opacity(0.8))
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)

                Text(L10n.string("Extensions"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Spacer()

                if totalItemCount > 0 {
                    Text("\(totalItemCount)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(theme.foreground.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)

            subtleDivider

            if totalRowCount > 6 {
                ScrollView(.vertical, showsIndicators: false) {
                    combinedList
                }
                .frame(maxHeight: 300)
            } else {
                combinedList
            }

            if didToggleUserscript {
                Button {
                    tab.reload()
                    onClose()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.string("Reload page to apply"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(theme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.accent.opacity(0.12))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            subtleDivider

            Button {
                onClose()
                if extensions.isEmpty && hasUserscriptsSection {
                    openUserscriptsSettings()
                } else {
                    openWebExtensionsSettings()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isManageHovered ? theme.foreground : theme.mutedForeground)
                        .frame(width: 16)

                    Text(L10n.string("Manage Extensions..."))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(theme.foreground)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground.opacity(0.6))
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isManageHovered ? theme.foreground.opacity(0.06) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isManageHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isManageHovered)
        }
        .padding(8)
        .frame(width: 288)
    }

    private var combinedList: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !extensions.isEmpty {
                if hasUserscriptsSection {
                    sectionLabel("Extensions")
                }
                ForEach(extensions) { ext in
                    URLBarExtensionRow(
                        ext: ext,
                        hasOptionsPage: WebExtensionStore.shared.hasOptionsPage(for: ext),
                        onOpenPopup: {
                            onClose()
                            if #available(macOS 15.4, *) {
                                let anchor = anchorView
                                let isPrivate = tab.isPrivate
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 120_000_000)
                                    await WebExtensionManager.shared.openPopup(
                                        for: ext,
                                        isPrivate: isPrivate,
                                        relativeTo: anchor
                                    )
                                }
                            }
                        },
                        onOpenOptions: {
                            onClose()
                            if #available(macOS 15.4, *) {
                                let isPrivate = tab.isPrivate
                                Task { @MainActor in
                                    await WebExtensionManager.shared.openOptionsPage(for: ext, isPrivate: isPrivate)
                                }
                            }
                        }
                    )
                }
            }

            if hasUserscriptsSection {
                if !extensions.isEmpty {
                    subtleDivider
                }

                if !tab.userscriptMenuCommands.isEmpty {
                    sectionLabel("Page Commands")
                    ForEach(tab.userscriptMenuCommands) { command in
                        URLBarUserscriptCommandRow(
                            caption: command.caption,
                            scriptName: command.scriptName
                        ) {
                            tab.invokeUserscriptMenuCommand(command)
                            onClose()
                        }
                    }
                }

                if !matchingScripts.isEmpty {
                    sectionLabel(extensions.isEmpty ? "On This Page" : "Userscripts · On This Page")
                    ForEach(matchingScripts) { script in
                        userscriptRow(script, isMatchingPage: true)
                    }
                }

                if !otherScripts.isEmpty {
                    sectionLabel(matchingScripts.isEmpty ? "Userscripts" : "Other Scripts")
                    ForEach(otherScripts) { script in
                        userscriptRow(script, isMatchingPage: false)
                    }
                }
            }
        }
    }

    private func userscriptRow(_ script: UserscriptRecord, isMatchingPage: Bool) -> some View {
        let isOn = script.isEnabled(in: tab.container.id)
        return URLBarUserscriptRow(
            title: script.metadata.name,
            isEnabled: isOn,
            isMatchingPage: isMatchingPage
        ) { newValue in
            userscriptStore.setEnabled(newValue, scriptID: script.id, spaceID: tab.container.id)
            didToggleUserscript = true
        }
    }
}

private struct URLBarExtensionRow: View {
    let ext: WebExtensionRecord
    let hasOptionsPage: Bool
    let onOpenPopup: () -> Void
    let onOpenOptions: () -> Void

    @Environment(\.theme) private var theme
    @State private var isRowHovered = false
    @State private var isOptionsHovered = false

    private var iconImage: NSImage? {
        WebExtensionStore.shared.iconImage(for: ext)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpenPopup) {
                HStack(spacing: 10) {
                    extensionIcon

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(ext.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(theme.foreground)
                                .lineLimit(1)

                            Text("v\(ext.version)")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(theme.mutedForeground.opacity(0.75))
                                .lineLimit(1)
                        }

                        if let desc = ext.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !desc.isEmpty,
                           !desc.hasPrefix("__MSG_")
                        {
                            Text(desc)
                                .font(.system(size: 11))
                                .foregroundStyle(theme.mutedForeground)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hasOptionsPage {
                Button(action: onOpenOptions) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isOptionsHovered ? theme.foreground : theme.mutedForeground)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isOptionsHovered ? theme.foreground.opacity(0.08) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.string("Extension Options"))
                .onHover { isOptionsHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isOptionsHovered)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isRowHovered ? theme.foreground.opacity(0.055) : Color.clear)
        )
        .onHover { isRowHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isRowHovered)
    }

    @ViewBuilder
    private var extensionIcon: some View {
        if let iconImage {
            Image(nsImage: iconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            theme.colorScheme == .dark
                                ? Color.white.opacity(0.10)
                                : Color.black.opacity(0.08),
                            lineWidth: 0.5
                        )
                )
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.accent)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.accent.opacity(theme.colorScheme == .dark ? 0.18 : 0.12))
                )
        }
    }
}

private struct URLBarUserscriptRow: View {
    let title: String
    let isEnabled: Bool
    let isMatchingPage: Bool
    let onToggle: (Bool) -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(
                    isEnabled
                        ? theme.accent
                        : theme.foreground.opacity(isMatchingPage ? 0.65 : 0.42)
                )
                .frame(width: 16, alignment: .center)

            Text(title)
                .font(.system(size: 12.5, weight: isEnabled ? .medium : .regular))
                .foregroundStyle(isEnabled ? theme.foreground : theme.foreground.opacity(0.8))
                .lineLimit(1)

            Spacer(minLength: 8)

            Toggle("", isOn: Binding(
                get: { isEnabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(theme.accent)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.foreground.opacity(isHovering ? 0.06 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onToggle(!isEnabled)
        }
        .onHover { isHovering = $0 }
    }
}

private struct URLBarUserscriptCommandRow: View {
    let caption: String
    let scriptName: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "bolt")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 16, alignment: .center)

                Text(caption)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if !scriptName.isEmpty {
                    Text(scriptName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(theme.foreground.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(isHovering ? 0.06 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct ExtensionAnchorSourceView: NSViewRepresentable {
    let spaceID: UUID
    let isPrivate: Bool
    let onViewCreated: (NSView) -> Void

    final class Coordinator {
        weak var lastRegisteredView: NSView?
        weak var lastRegisteredWindow: NSWindow?
        var lastSpaceID: UUID?
        var lastIsPrivate: Bool?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        context.coordinator.lastRegisteredView = view
        context.coordinator.lastRegisteredWindow = view.window
        context.coordinator.lastSpaceID = spaceID
        context.coordinator.lastIsPrivate = isPrivate
        DispatchQueue.main.async {
            onViewCreated(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let c = context.coordinator
        guard c.lastRegisteredView !== nsView
            || c.lastRegisteredWindow !== nsView.window
            || c.lastSpaceID != spaceID
            || c.lastIsPrivate != isPrivate
        else { return }
        c.lastRegisteredView = nsView
        c.lastRegisteredWindow = nsView.window
        c.lastSpaceID = spaceID
        c.lastIsPrivate = isPrivate
        DispatchQueue.main.async {
            onViewCreated(nsView)
        }
    }
}
