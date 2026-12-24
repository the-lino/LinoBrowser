import AppKit
import Combine
import SwiftUI

enum LocalFavIconCache {
    static let shared: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 1000
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static let didUpdate = PassthroughSubject<URL, Never>()

    private static let missingLock = NSLock()
    private static var missingURLs: Set<URL> = []

    static func isKnownMissing(_ url: URL) -> Bool {
        missingLock.lock()
        defer { missingLock.unlock() }
        return missingURLs.contains(url)
    }

    static func markMissing(_ url: URL) {
        missingLock.lock()
        if missingURLs.count >= 1024 {
            missingURLs.removeAll(keepingCapacity: false)
        }
        missingURLs.insert(url)
        missingLock.unlock()
    }

    static func clearMemoryCaches() {
        shared.removeAllObjects()
        missingLock.lock()
        missingURLs.removeAll(keepingCapacity: false)
        missingLock.unlock()
    }

    static func invalidate(_ url: URL) {
        missingLock.lock()
        missingURLs.remove(url)
        missingLock.unlock()
        shared.removeObject(forKey: url as NSURL)
    }

    static func notifyUpdated(_ url: URL) {
        invalidate(url)
        if Thread.isMainThread {
            didUpdate.send(url)
        } else {
            DispatchQueue.main.async {
                didUpdate.send(url)
            }
        }
    }
}

/// Non-publishing scroll gate shared between `ContainerView`'s `ScrollView` and `TabItem` rows
/// so scrolling over dozens/hundreds of tabs triggers zero SwiftUI hover invalidations.
final class SidebarScrollGate {
    var isScrolling = false
}

struct LocalFavIcon: View {
    let faviconLocalFile: URL?
    let textColor: Color

    @State private var image: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let resolved = currentImage {
                Image(nsImage: resolved)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .cornerRadius(4)
            } else {
                Image(systemName: "globe")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundColor(textColor)
            }
        }
        .onAppear {
            loadFaviconIfNeeded(for: faviconLocalFile)
        }
        .onChange(of: faviconLocalFile) { _, newURL in
            loadFaviconIfNeeded(for: newURL)
        }
        .onReceive(LocalFavIconCache.didUpdate) { updatedURL in
            guard updatedURL == faviconLocalFile else { return }
            loadedURL = nil
            image = nil
            loadFaviconIfNeeded(for: updatedURL)
        }
    }

    private var currentImage: NSImage? {
        if let localURL = faviconLocalFile {
            if let cached = LocalFavIconCache.shared.object(forKey: localURL as NSURL) {
                return cached
            }
            if loadedURL == localURL {
                return image
            }
        }
        return nil
    }

    private func loadFaviconIfNeeded(for localURL: URL?) {
        guard let localURL else {
            if loadedURL != nil || image != nil {
                loadedURL = nil
                image = nil
            }
            return
        }
        // `currentImage` already reads `LocalFavIconCache.shared` synchronously; avoid redundant @State writes.
        if LocalFavIconCache.shared.object(forKey: localURL as NSURL) != nil {
            return
        }
        if LocalFavIconCache.isKnownMissing(localURL) {
            return
        }
        if loadedURL == localURL, image != nil {
            return
        }

        // Loading may block briefly, so read off the main thread
        DispatchQueue.global(qos: .utility).async {
            guard FileManager.default.fileExists(atPath: localURL.path),
                  let loadedImage = NSImage(contentsOfFile: localURL.path)
            else {
                LocalFavIconCache.markMissing(localURL)
                return
            }
            LocalFavIconCache.shared.setObject(loadedImage, forKey: localURL as NSURL)
            DispatchQueue.main.async {
                guard self.faviconLocalFile == localURL else { return }
                self.loadedURL = localURL
                self.image = loadedImage
            }
        }
    }
}

struct FavIcon: View {
    let isWebViewReady: Bool
    let favicon: URL?
    let faviconLocalFile: URL?
    let textColor: Color
    var isPlayingMedia: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let faviconLocalFile {
                LocalFavIcon(
                    faviconLocalFile: faviconLocalFile,
                    textColor: textColor
                )
            } else if let favicon, isWebViewReady, FaviconService.isLikelyDirectIconURL(favicon) {
                AsyncImage(
                    url: favicon
                ) { image in
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                } placeholder: {
                    LocalFavIcon(
                        faviconLocalFile: faviconLocalFile,
                        textColor: textColor
                    )
                }
            } else {
                LocalFavIcon(
                    faviconLocalFile: faviconLocalFile,
                    textColor: textColor
                )
            }

            if isPlayingMedia {
                Image(systemName: "speaker.wave.2.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 8, height: 8)
                    .foregroundColor(textColor.opacity(0.8))
            }
        }
        .frame(width: isPlayingMedia ? 28 : 16, height: 16)
    }
}

struct TabItem: View, Equatable {
    let tab: Tab
    let isSelected: Bool
    let isDragging: Bool
    var isAgentActive: Bool = false
    var scrollGate: SidebarScrollGate?
    let onTap: () -> Void
    let onRestoreActive: () -> Void
    let onPinToggle: () -> Void
    let onFavoriteToggle: () -> Void
    let onClose: () -> Void
    let onDuplicate: () -> Void
    let onMoveToContainer: (TabContainer) -> Void
    var pinnedFolders: [PinnedFolder] = []
    var currentFolderID: UUID? = nil
    var onMoveToFolder: ((UUID?) -> Void)? = nil
    var onCreateFolderWithTab: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    let availableContainers: [TabContainer]

    private let tabID: UUID
    private let tabTitleText: String
    private let tabFavicon: URL?
    private let tabFaviconLocalFile: URL?
    private let tabFaviconVersion: Int
    private let tabIsWebViewReady: Bool
    private let tabIsPlayingMedia: Bool
    private let tabType: TabType

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    init(
        tab: Tab,
        isSelected: Bool,
        isDragging: Bool,
        isAgentActive: Bool = false,
        scrollGate: SidebarScrollGate? = nil,
        onTap: @escaping () -> Void,
        onRestoreActive: @escaping () -> Void,
        onPinToggle: @escaping () -> Void,
        onFavoriteToggle: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onDuplicate: @escaping () -> Void,
        onMoveToContainer: @escaping (TabContainer) -> Void,
        availableContainers: [TabContainer],
        pinnedFolders: [PinnedFolder] = [],
        currentFolderID: UUID? = nil,
        onMoveToFolder: ((UUID?) -> Void)? = nil,
        onCreateFolderWithTab: (() -> Void)? = nil
    ) {
        self.tab = tab
        self.isSelected = isSelected
        self.isDragging = isDragging
        self.isAgentActive = isAgentActive
        self.scrollGate = scrollGate
        self.onTap = onTap
        self.onRestoreActive = onRestoreActive
        self.onPinToggle = onPinToggle
        self.onFavoriteToggle = onFavoriteToggle
        self.onClose = onClose
        self.onDuplicate = onDuplicate
        self.onMoveToContainer = onMoveToContainer
        self.availableContainers = availableContainers
        self.pinnedFolders = pinnedFolders
        self.currentFolderID = currentFolderID
        self.onMoveToFolder = onMoveToFolder
        self.onCreateFolderWithTab = onCreateFolderWithTab
        self.tabID = tab.id
        self.tabTitleText = tab.title
        self.tabFavicon = tab.favicon
        self.tabFaviconLocalFile = tab.faviconLocalFile
        self.tabFaviconVersion = tab.faviconVersion
        self.tabIsWebViewReady = tab.isWebViewReady
        self.tabIsPlayingMedia = tab.isPlayingMedia
        self.tabType = tab.type
    }

    static func == (lhs: TabItem, rhs: TabItem) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.tabTitleText == rhs.tabTitleText
            && lhs.tabFaviconLocalFile == rhs.tabFaviconLocalFile
            && lhs.tabFavicon == rhs.tabFavicon
            && lhs.tabFaviconVersion == rhs.tabFaviconVersion
            && lhs.tabIsWebViewReady == rhs.tabIsWebViewReady
            && lhs.tabIsPlayingMedia == rhs.tabIsPlayingMedia
            && lhs.tabType == rhs.tabType
            && lhs.isSelected == rhs.isSelected
            && lhs.isDragging == rhs.isDragging
            && lhs.isAgentActive == rhs.isAgentActive
            && lhs.availableContainers.count == rhs.availableContainers.count
            && lhs.pinnedFolders == rhs.pinnedFolders
            && lhs.currentFolderID == rhs.currentFolderID
    }

    var body: some View {
        HStack {
            FavIcon(
                isWebViewReady: tab.isWebViewReady,
                favicon: tab.favicon,
                faviconLocalFile: tab.faviconLocalFile,
                textColor: textColor,
                isPlayingMedia: tab.isPlayingMedia
            )
            .id(tab.faviconVersion)
            tabTitle
            Spacer(minLength: 4)
            if isHovering, !isDragging {
                actionButton
            }
        }
        .onAppear {
            if isSelected {
                onRestoreActive()
            }
            if tab.faviconLocalFile == nil, !tab.isWebViewReady, !tab.isPrivate {
                tab.setFavicon(allowNetworkFetch: true)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .opacity(isDragging ? 0.22 : 1.0)
        .background(
            isDragging
                ? theme.invertedSolidWindowBackgroundColor.opacity(0.06)
                : backgroundColor,
            in: .rect(cornerRadius: 10)
        )
        .overlay {
            if isDragging {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        theme.invertedSolidWindowBackgroundColor.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
            } else if isAgentActive {
                TabAgentRainbowShimmer(tabID: tab.id, isSelected: isSelected, cornerRadius: 10)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onTap()
        }
        .onHover { hovering in
            if scrollGate?.isScrolling == true {
                if isHovering {
                    isHovering = false
                }
                return
            }
            if isHovering != hovering {
                isHovering = hovering
            }
        }
        .contextMenu { contextMenuItems }
    }

    private var tabTitle: some View {
        Text(tab.title)
            .font(.system(size: 13))
            .foregroundColor(textColor)
            .lineLimit(1)
    }

    private var backgroundColor: Color {
        if isDragging {
            return theme.activeTabBackground.opacity(0.1)
        } else if isSelected {
            return theme.activeTabBackground
        } else if isHovering {
            if colorScheme == .dark {
                return theme.activeTabBackground.opacity(0.3)
            } else {
                return theme.activeTabBackground.opacity(0.1)
            }
        }
        return .clear
    }

    private var textColor: Color {
        isSelected ? .white : theme.foreground
    }

    @ViewBuilder
    private var actionButton: some View {
        let isUnpinButton = tab.type == .pinned && !tab.isWebViewReady
        ActionButton(
            icon: isUnpinButton ? "pin.slash" : "xmark",
            color: textColor,
            action: isUnpinButton ? onPinToggle : onClose
        )
        .help(isUnpinButton ? L10n.string("Unpin Tab") : L10n.string("Close Tab"))
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button(action: onPinToggle) {
            Label(
                tab.type == .pinned ? L10n.string("Unpin Tab") : L10n.string("Pin Tab"),
                systemImage: tab.type == .pinned ? "pin.slash" : "pin"
            )
        }

        Button(action: onFavoriteToggle) {
            Label(
                tab.type == .fav ? L10n.string("Remove from Favorites") : L10n.string("Add to Favorites"),
                systemImage: tab.type == .fav ? "star.slash" : "star"
            )
        }

        Button(action: onDuplicate) {
            Label("Duplicate Tab", systemImage: "doc.on.doc")
        }
        .disabled(!tab.isWebViewReady)

        if tab.type == .pinned, let onMoveToFolder {
            Menu {
                ForEach(pinnedFolders) { folder in
                    Button(action: { onMoveToFolder(folder.id) }) {
                        if currentFolderID == folder.id {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Label(folder.name, systemImage: "folder")
                        }
                    }
                }
                if currentFolderID != nil {
                    if !pinnedFolders.isEmpty {
                        Divider()
                    }
                    Button(action: { onMoveToFolder(nil) }) {
                        Label("Remove from Folder", systemImage: "folder.badge.minus")
                    }
                }
                if let onCreateFolderWithTab {
                    if !pinnedFolders.isEmpty || currentFolderID != nil {
                        Divider()
                    }
                    Button(action: onCreateFolderWithTab) {
                        Label("New Folder...", systemImage: "folder.badge.plus")
                    }
                }
            } label: {
                Label("Move to Folder", systemImage: "folder")
            }
        }

        Divider()

        if availableContainers.count > 1 {
            Divider()

            Menu("Move to Container") {
                ForEach(availableContainers) { container in
                    if tab.container.id != container.id {
                        Button(action: { onMoveToContainer(container) }) {
                            Text(container.emoji.isEmpty ? container.name : "\(container.emoji) \(container.name)")
                        }
                    }
                }
            }

            Divider()
        }

        Button(role: .destructive, action: onClose) {
            Label("Close Tab", systemImage: "xmark")
        }
    }
}

struct ActionButton: View {
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 12, height: 12)
                .foregroundColor(color)
                .fontWeight(.semibold)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
