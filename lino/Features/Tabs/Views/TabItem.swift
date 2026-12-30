import AppKit
import Combine
import ImageIO
import SwiftUI

enum LocalFavIconCache {
    static let shared: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 1000
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// Decodes and downscales a disk favicon to Retina sidebar/launcher dimensions off the main thread
    /// with `ShouldCacheImmediately` so CoreAnimation never stalls the main thread decoding a 512px PNG on scroll.
    static func decodeThumbnail(at url: URL, maxPixelSize: Int = 40) -> (image: NSImage, costBytes: Int)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) {
            // Fast path: most web favicons are already <= 64px; decode directly without Lanczos resampling.
            var alreadySmall = false
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let pw = props[kCGImagePropertyPixelWidth] as? Int,
               let ph = props[kCGImagePropertyPixelHeight] as? Int,
               pw > 0, ph > 0, max(pw, ph) <= maxPixelSize
            {
                alreadySmall = true
            }
            let cgImage: CGImage?
            if alreadySmall {
                let directOpts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
                cgImage = CGImageSourceCreateImageAtIndex(source, 0, directOpts as CFDictionary)
            } else {
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                ]
                cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            }
            if let cgImage, cgImage.width > 0, cgImage.height > 0 {
                let cost = cgImage.bytesPerRow * cgImage.height
                setDarkMonochrome(detectDarkMonochromeTemplate(cgImage), for: url)
                let image = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: CGFloat(cgImage.width) / 2.0, height: CGFloat(cgImage.height) / 2.0)
                )
                return (image, cost)
            }
        }
        guard let fallback = NSImage(contentsOfFile: url.path) else { return nil }
        if let cgImage = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            setDarkMonochrome(detectDarkMonochromeTemplate(cgImage), for: url)
        }
        let pxW = max(1, Int(fallback.size.width * 2))
        let pxH = max(1, Int(fallback.size.height * 2))
        return (fallback, pxW * pxH * 4)
    }

    static func detectDarkMonochromeTemplate(_ cgImage: CGImage) -> Bool {
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        let totalPixels = size * size
        var transparentCount = 0
        var visibleCount = 0
        var brightCount = 0
        var lumSum = 0.0
        var chromaSum = 0.0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let aByte = pixels[i + 3]
            if aByte < 32 {
                transparentCount += 1
                continue
            }
            visibleCount += 1
            let a = Double(aByte)
            let r = min(1.0, Double(pixels[i]) / a)
            let g = min(1.0, Double(pixels[i + 1]) / a)
            let b = min(1.0, Double(pixels[i + 2]) / a)
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let chroma = max(r, g, b) - min(r, g, b)
            lumSum += lum
            chromaSum += chroma
            if lum > 0.50 {
                brightCount += 1
            }
        }

        guard visibleCount > 0 else { return false }
        let transparentRatio = Double(transparentCount) / Double(totalPixels)
        let avgLum = lumSum / Double(visibleCount)
        let avgChroma = chromaSum / Double(visibleCount)
        let brightRatio = Double(brightCount) / Double(visibleCount)
        return transparentRatio >= 0.12 && avgLum < 0.34 && avgChroma < 0.14 && brightRatio < 0.06
    }

    static let didUpdate = PassthroughSubject<URL, Never>()

    private static let missingLock = NSLock()
    private static var missingURLs: Set<URL> = []
    private static var darkMonochromeURLs: Set<URL> = []

    static func isDarkMonochrome(_ url: URL) -> Bool {
        missingLock.lock()
        defer { missingLock.unlock() }
        return darkMonochromeURLs.contains(url)
    }

    static func setDarkMonochrome(_ isDark: Bool, for url: URL) {
        missingLock.lock()
        if isDark {
            if darkMonochromeURLs.count >= 2048 {
                darkMonochromeURLs.removeAll(keepingCapacity: false)
            }
            darkMonochromeURLs.insert(url)
        } else {
            darkMonochromeURLs.remove(url)
        }
        missingLock.unlock()
    }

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
        darkMonochromeURLs.removeAll(keepingCapacity: false)
        missingLock.unlock()
    }

    static func clearMissing(_ url: URL) {
        missingLock.lock()
        missingURLs.remove(url)
        missingLock.unlock()
    }

    static func invalidate(_ url: URL) {
        missingLock.lock()
        missingURLs.remove(url)
        darkMonochromeURLs.remove(url)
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
    var adaptDarkGlyphForDarkBackground: Bool = false

    @State private var image: NSImage?
    @State private var loadedURL: URL?
    @State private var isDarkMonochrome: Bool = false

    init(faviconLocalFile: URL?, textColor: Color, adaptDarkGlyphForDarkBackground: Bool = false) {
        self.faviconLocalFile = faviconLocalFile
        self.textColor = textColor
        self.adaptDarkGlyphForDarkBackground = adaptDarkGlyphForDarkBackground
        let cached = faviconLocalFile.flatMap { LocalFavIconCache.shared.object(forKey: $0 as NSURL) }
        _image = State(initialValue: cached)
        _loadedURL = State(initialValue: cached != nil ? faviconLocalFile : nil)
        _isDarkMonochrome = State(initialValue: cached != nil ? (faviconLocalFile.map(LocalFavIconCache.isDarkMonochrome) ?? false) : false)
    }

    private var shouldRenderAsLightTemplate: Bool {
        adaptDarkGlyphForDarkBackground && isDarkMonochrome
    }

    var body: some View {
        Group {
            if let resolved = currentImage {
                if shouldRenderAsLightTemplate {
                    Image(nsImage: resolved)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundColor(textColor.opacity(0.92))
                        .frame(width: 16, height: 16)
                        .cornerRadius(4)
                } else {
                    Image(nsImage: resolved)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .cornerRadius(4)
                }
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
        // Mirror cache hits into @State so mounted rows survive NSCache eviction and memory-pressure clears.
        if let cached = LocalFavIconCache.shared.object(forKey: localURL as NSURL) {
            if loadedURL != localURL || image !== cached {
                loadedURL = localURL
                image = cached
                isDarkMonochrome = LocalFavIconCache.isDarkMonochrome(localURL)
            }
            return
        }
        if LocalFavIconCache.isKnownMissing(localURL) {
            return
        }
        if loadedURL == localURL, image != nil {
            return
        }

        // Loading and ImageIO thumbnail decoding happen off the main thread with eager bitmap decode.
        DispatchQueue.global(qos: .utility).async {
            guard FileManager.default.fileExists(atPath: localURL.path),
                  let decoded = LocalFavIconCache.decodeThumbnail(at: localURL)
            else {
                LocalFavIconCache.markMissing(localURL)
                return
            }
            LocalFavIconCache.shared.setObject(decoded.image, forKey: localURL as NSURL, cost: decoded.costBytes)
            let darkMonochrome = LocalFavIconCache.isDarkMonochrome(localURL)
            DispatchQueue.main.async {
                guard self.faviconLocalFile == localURL else { return }
                self.loadedURL = localURL
                self.image = decoded.image
                self.isDarkMonochrome = darkMonochrome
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
    var adaptDarkGlyphForDarkBackground: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let faviconLocalFile {
                LocalFavIcon(
                    faviconLocalFile: faviconLocalFile,
                    textColor: textColor,
                    adaptDarkGlyphForDarkBackground: adaptDarkGlyphForDarkBackground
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
                        textColor: textColor,
                        adaptDarkGlyphForDarkBackground: adaptDarkGlyphForDarkBackground
                    )
                }
            } else {
                LocalFavIcon(
                    faviconLocalFile: faviconLocalFile,
                    textColor: textColor,
                    adaptDarkGlyphForDarkBackground: adaptDarkGlyphForDarkBackground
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
    var canSplitWithActive: Bool = false
    var onSplitWithActive: ((SplitViewAxis) -> Void)? = nil
    var onStartNewSplit: ((SplitViewAxis) -> Void)? = nil
    var isMultiSelected: Bool = false
    var multiSelectedCount: Int = 0
    var onTileSelected: ((SplitLayoutPreset) -> Void)? = nil
    var onClearMultiSelection: (() -> Void)? = nil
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
        onCreateFolderWithTab: (() -> Void)? = nil,
        canSplitWithActive: Bool = false,
        onSplitWithActive: ((SplitViewAxis) -> Void)? = nil,
        onStartNewSplit: ((SplitViewAxis) -> Void)? = nil,
        isMultiSelected: Bool = false,
        multiSelectedCount: Int = 0,
        onTileSelected: ((SplitLayoutPreset) -> Void)? = nil,
        onClearMultiSelection: (() -> Void)? = nil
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
        self.canSplitWithActive = canSplitWithActive
        self.onSplitWithActive = onSplitWithActive
        self.onStartNewSplit = onStartNewSplit
        self.isMultiSelected = isMultiSelected
        self.multiSelectedCount = multiSelectedCount
        self.onTileSelected = onTileSelected
        self.onClearMultiSelection = onClearMultiSelection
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
            && lhs.canSplitWithActive == rhs.canSplitWithActive
            && lhs.isMultiSelected == rhs.isMultiSelected
            && lhs.multiSelectedCount == rhs.multiSelectedCount
    }

    var body: some View {
        HStack {
            FavIcon(
                isWebViewReady: tab.isWebViewReady,
                favicon: tab.favicon,
                faviconLocalFile: tab.faviconLocalFile,
                textColor: textColor,
                isPlayingMedia: tab.isPlayingMedia,
                adaptDarkGlyphForDarkBackground: isSelected || colorScheme == .dark
            )
            .id(tab.faviconVersion)
            tabTitle
            Spacer(minLength: 4)
            if isHovering, !isDragging {
                actionButton
            }
        }
        .opacity((!tab.isWebViewReady && !isSelected && !isHovering && !isDragging) ? 0.65 : 1.0)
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
            } else if isMultiSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected
                            ? Color.white.opacity(colorScheme == .dark ? 0.55 : 0.72)
                            : theme.activeTabBackground.opacity(colorScheme == .dark ? 0.72 : 0.55),
                        lineWidth: 1.25
                    )
                    .allowsHitTesting(false)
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
        } else if isMultiSelected {
            return theme.activeTabBackground.opacity(colorScheme == .dark ? 0.28 : 0.16)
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
        if isMultiSelected, multiSelectedCount >= 2 {
            if multiSelectedCount <= SplitViewGroup.maxPanes, let onTileSelected {
                Button {
                    onTileSelected(.horizontal)
                } label: {
                    Label(
                        L10n.format("Tile %lld Tabs Horizontally", multiSelectedCount),
                        systemImage: multiSelectedCount >= 3 ? "rectangle.split.3x1" : "rectangle.split.2x1"
                    )
                }

                Button {
                    onTileSelected(.vertical)
                } label: {
                    Label(
                        L10n.format("Tile %lld Tabs Vertically", multiSelectedCount),
                        systemImage: "rectangle.split.1x2"
                    )
                }

                if multiSelectedCount >= 3 {
                    Button {
                        onTileSelected(.grid)
                    } label: {
                        Label(
                            L10n.format("Tile %lld Tabs in Grid", multiSelectedCount),
                            systemImage: "rectangle.split.2x2"
                        )
                    }
                }
            } else {
                Button {} label: {
                    Label(L10n.string("Select up to 4 tabs to tile"), systemImage: "rectangle.split.2x2")
                }
                .disabled(true)
            }

            if let onClearMultiSelection {
                Button {
                    onClearMultiSelection()
                } label: {
                    Label(L10n.string("Clear Selection"), systemImage: "xmark.circle")
                }
            }

            Divider()
        } else if canSplitWithActive, let onSplitWithActive {
            Button {
                onSplitWithActive(.horizontal)
            } label: {
                Label(L10n.string("Split with Current Tab"), systemImage: "rectangle.split.2x1")
            }

            Button {
                onSplitWithActive(.vertical)
            } label: {
                Label(L10n.string("Split Vertically with Current Tab"), systemImage: "rectangle.split.1x2")
            }

            Divider()
        } else if isSelected, let onStartNewSplit {
            Button {
                onStartNewSplit(.horizontal)
            } label: {
                Label(L10n.string("New Split View"), systemImage: "rectangle.split.2x1")
            }

            Button {
                onStartNewSplit(.vertical)
            } label: {
                Label(L10n.string("Split Vertically"), systemImage: "rectangle.split.1x2")
            }

            Divider()
        }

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

        if let host = SettingsStore.normalizedKeepAliveHost(from: tab.url) {
            let isAlwaysActive = SettingsStore.shared.isAlwaysActiveDomain(for: tab.url)
            Button {
                let added = SettingsStore.shared.toggleAlwaysActiveDomain(for: tab.url)
                if added {
                    tab.browserPage?.resumePageIfNeeded()
                    ToastManager.shared.show(
                        L10n.format("Keeping %@ active", host),
                        icon: .system("bolt.fill")
                    )
                } else {
                    ToastManager.shared.show(
                        L10n.format("Allowing %@ to sleep", host),
                        icon: .system("moon.zzz")
                    )
                }
            } label: {
                Label(
                    isAlwaysActive ? L10n.string("Allow Site to Sleep") : L10n.string("Keep Site Active"),
                    systemImage: isAlwaysActive ? "moon.zzz" : "bolt.fill"
                )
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
