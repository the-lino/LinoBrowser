import AppKit
import SwiftData
import SwiftUI

struct FavTabItem: View, Equatable {
    let tab: Tab
    let isSelected: Bool
    let isDragging: Bool
    var isAgentActive: Bool = false
    let onTap: () -> Void
    let onRestoreActive: () -> Void
    let onFavoriteToggle: () -> Void
    let onClose: () -> Void
    let onDuplicate: () -> Void
    let onMoveToContainer: (TabContainer) -> Void

    private let tabID: UUID
    private let tabFavicon: URL?
    private let tabFaviconLocalFile: URL?
    private let tabFaviconVersion: Int
    private let tabIsWebViewReady: Bool
    private let tabIsPlayingMedia: Bool

    @Environment(\.theme) private var theme

    @State private var isHovering = false

    init(
        tab: Tab,
        isSelected: Bool,
        isDragging: Bool,
        isAgentActive: Bool = false,
        onTap: @escaping () -> Void,
        onRestoreActive: @escaping () -> Void,
        onFavoriteToggle: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onDuplicate: @escaping () -> Void,
        onMoveToContainer: @escaping (TabContainer) -> Void
    ) {
        self.tab = tab
        self.isSelected = isSelected
        self.isDragging = isDragging
        self.isAgentActive = isAgentActive
        self.onTap = onTap
        self.onRestoreActive = onRestoreActive
        self.onFavoriteToggle = onFavoriteToggle
        self.onClose = onClose
        self.onDuplicate = onDuplicate
        self.onMoveToContainer = onMoveToContainer
        self.tabID = tab.id
        self.tabFavicon = tab.favicon
        self.tabFaviconLocalFile = tab.faviconLocalFile
        self.tabFaviconVersion = tab.faviconVersion
        self.tabIsWebViewReady = tab.isWebViewReady
        self.tabIsPlayingMedia = tab.isPlayingMedia
    }

    static func == (lhs: FavTabItem, rhs: FavTabItem) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.tabFavicon == rhs.tabFavicon
            && lhs.tabFaviconLocalFile == rhs.tabFaviconLocalFile
            && lhs.tabFaviconVersion == rhs.tabFaviconVersion
            && lhs.tabIsWebViewReady == rhs.tabIsWebViewReady
            && lhs.tabIsPlayingMedia == rhs.tabIsPlayingMedia
            && lhs.isSelected == rhs.isSelected
            && lhs.isDragging == rhs.isDragging
            && lhs.isAgentActive == rhs.isAgentActive
    }

    var body: some View {
        ZStack {
            if let localFile = tab.faviconLocalFile {
                LocalFavIcon(
                    faviconLocalFile: localFile,
                    textColor: Color(.white)
                )
            } else if let favicon = tab.favicon, tab.isWebViewReady, FaviconService.isLikelyDirectIconURL(favicon) {
                AsyncImage(
                    url: favicon
                ) { image in
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                } placeholder: {
                    LocalFavIcon(
                        faviconLocalFile: tab.faviconLocalFile,
                        textColor: Color(.white)
                    )
                }
            } else {
                LocalFavIcon(
                    faviconLocalFile: tab.faviconLocalFile,
                    textColor: Color(.white)
                )
            }

            if tab.isPlayingMedia {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: "speaker.wave.2.fill")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 8, height: 8)
                            .foregroundColor(.white.opacity(0.9))
                            .background(
                                Circle()
                                    .fill(Color.black.opacity(0.6))
                                    .frame(width: 12, height: 12)
                            )
                    }
                }
                .padding(2)
            }
        }
        .opacity((!tab.isWebViewReady && !isSelected && !isHovering && !isDragging) ? 0.72 : 1.0)
        .onAppear {
            if isSelected {
                onRestoreActive()
            }
        }
        .foregroundColor(theme.foreground)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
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
            } else {
                ZStack {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(
                                theme.invertedSolidWindowBackgroundColor,
                                lineWidth: 1
                            )
                    }
                    if isAgentActive {
                        TabAgentRainbowShimmer(tabID: tab.id, isSelected: isSelected, cornerRadius: 10)
                    }
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onTap()
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(action: onFavoriteToggle) {
                Label("Remove from Favorites", systemImage: "star.slash")
            }

            Button(action: onDuplicate) {
                Label("Duplicate Tab", systemImage: "doc.on.doc")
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

            // Divider()

            //      Menu("Move to Container") {
            //        ForEach(containers) { container in
            //            if container.id != tabManager.activeContainer?.id {
            //            Button(action: { onMoveToContainer(container) }) {
            //              Label(container.title, systemImage: container.icon)
            //            }
            //          }
            //        }
            //      }

            Divider()

            Button(role: .destructive, action: onClose) {
                Label("Close Tab", systemImage: "xmark")
            }
        }
    }

    private var backgroundColor: Color {
        if isDragging {
            return theme.activeTabBackground.opacity(0.1)
        } else if isSelected {
            return theme.invertedSolidWindowBackgroundColor.opacity(0.3)
        } else if isHovering {
            return theme.activeTabBackground.opacity(0.3)
        }
        return theme.mutedBackground
    }
}
