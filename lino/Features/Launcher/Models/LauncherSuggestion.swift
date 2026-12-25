import SwiftUI

enum LauncherSuggestionType {
    case bookmark, openedTab, suggestedQuery, suggestedLink, aiChat
}

enum LauncherSuggestionSection: String, Hashable {
    case topHit
    case bookmarks
    case openTabs
    case history
    case search
    case ai

    var displayTitle: String? {
        switch self {
        case .topHit:
            return nil
        case .bookmarks:
            return L10n.string("Bookmarks")
        case .openTabs:
            return L10n.string("Open Tabs")
        case .history:
            return L10n.string("History")
        case .search:
            return L10n.string("Search")
        case .ai:
            return L10n.string("AI")
        }
    }
}

@MainActor
final class LauncherFocusState: ObservableObject {
    @Published var focusedID: UUID = UUID()
    @Published var keyboardScrollRevision: Int = 0
}

struct LauncherSuggestion: Identifiable {
    let id: UUID
    let type: LauncherSuggestionType
    let section: LauncherSuggestionSection
    let title: String
    let name: String?
    let url: URL?
    let icon: String?
    let color: Color?
    let engineForegroundColor: Color?
    let faviconURL: URL?
    let faviconLocalFile: URL?
    let isFavoriteBookmark: Bool
    let displayURL: String?
    let resolvedFaviconLocalFile: URL?
    let highlightKey: String
    let highlightedTitle: AttributedString?
    let highlightedURL: AttributedString?
    let action: () -> Void

    init(
        id: UUID = UUID(),
        type: LauncherSuggestionType,
        section: LauncherSuggestionSection? = nil,
        title: String,
        name: String? = nil,
        url: URL? = nil,
        icon: String? = nil,
        color: Color? = nil,
        engineForegroundColor: Color? = nil,
        faviconURL: URL? = nil,
        faviconLocalFile: URL? = nil,
        isFavoriteBookmark: Bool = false,
        queryTokens: [String] = [],
        action: @escaping () -> Void
    ) {
        self.id = id
        self.type = type
        self.section = section ?? Self.defaultSection(for: type)
        self.title = title
        self.name = name
        self.url = url
        self.icon = icon
        self.color = color
        self.engineForegroundColor = engineForegroundColor
        self.faviconURL = faviconURL
        self.faviconLocalFile = faviconLocalFile
        self.isFavoriteBookmark = isFavoriteBookmark
        let visibleURL = Self.visibleDisplayURL(for: type, title: title, url: url)
        self.displayURL = visibleURL
        self.resolvedFaviconLocalFile = faviconLocalFile
            ?? url.flatMap { FaviconService.shared.cachedFaviconFileURL(for: $0) }
        if queryTokens.isEmpty || type == .aiChat {
            self.highlightKey = ""
            self.highlightedTitle = nil
            self.highlightedURL = nil
        } else {
            self.highlightKey = queryTokens.joined(separator: "\u{1F}")
            self.highlightedTitle = LauncherSuggestionRanker.highlightedAttributedString(
                title,
                tokens: queryTokens,
                fontSize: 13.5,
                baseWeight: .medium,
                highlightWeight: .semibold,
                highlightColor: .primary
            )
            self.highlightedURL = visibleURL.map {
                LauncherSuggestionRanker.highlightedAttributedString(
                    " — \($0)",
                    tokens: queryTokens,
                    fontSize: 12.5,
                    baseWeight: .regular,
                    highlightWeight: .semibold,
                    highlightColor: Color.primary.opacity(0.75)
                )
            }
        }
        self.action = action
    }

    private static func visibleDisplayURL(
        for type: LauncherSuggestionType,
        title: String,
        url: URL?
    ) -> String? {
        guard let url, type != .aiChat, type != .suggestedQuery, type != .openedTab else {
            return nil
        }
        let formatted = LauncherSuggestionRanker.displayURL(for: url)
        let urlString = url.absoluteString
        if title == urlString
            || title.caseInsensitiveCompare(formatted) == .orderedSame
            || urlString.hasSuffix("://\(title)")
            || urlString.hasSuffix("://\(title)/")
        {
            return nil
        }
        return formatted
    }

    private static func defaultSection(for type: LauncherSuggestionType) -> LauncherSuggestionSection {
        switch type {
        case .bookmark: return .bookmarks
        case .openedTab: return .openTabs
        case .suggestedLink: return .history
        case .suggestedQuery: return .search
        case .aiChat: return .ai
        }
    }

    static func stableID(namespace: String, key: String) -> UUID {
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for byte in namespace.utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 0x100000001b3
        }
        h1 ^= 0xff
        h1 &*= 0x100000001b3
        for byte in key.utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 0x100000001b3
            h2 ^= UInt64(byte) &+ 0x9e3779b97f4a7c15
            h2 = (h2 &<< 7) | (h2 &>> 57)
            h2 &*= 0xbf58476d1ce4e5b9
        }
        let b0 = UInt8((h1 >> 56) & 0xff)
        let b1 = UInt8((h1 >> 48) & 0xff)
        let b2 = UInt8((h1 >> 40) & 0xff)
        let b3 = UInt8((h1 >> 32) & 0xff)
        let b4 = UInt8((h1 >> 24) & 0xff)
        let b5 = UInt8((h1 >> 16) & 0xff)
        let b6 = UInt8(((h1 >> 8) & 0x0f) | 0x40)
        let b7 = UInt8(h1 & 0xff)
        let b8 = UInt8(((h2 >> 56) & 0x3f) | 0x80)
        let b9 = UInt8((h2 >> 48) & 0xff)
        let b10 = UInt8((h2 >> 40) & 0xff)
        let b11 = UInt8((h2 >> 32) & 0xff)
        let b12 = UInt8((h2 >> 24) & 0xff)
        let b13 = UInt8((h2 >> 16) & 0xff)
        let b14 = UInt8((h2 >> 8) & 0xff)
        let b15 = UInt8(h2 & 0xff)
        return UUID(uuid: (b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15))
    }
}
