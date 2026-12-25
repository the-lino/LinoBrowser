import SwiftUI

struct LauncherSuggestionItem: View, Equatable {
    let suggestion: LauncherSuggestion
    let isFocused: Bool
    let scrollGate: SuggestionsScrollGate
    let onHoverFocus: () -> Void
    let onSelect: () -> Void

    static func == (lhs: LauncherSuggestionItem, rhs: LauncherSuggestionItem) -> Bool {
        lhs.isFocused == rhs.isFocused
            && lhs.suggestion.id == rhs.suggestion.id
            && lhs.suggestion.title == rhs.suggestion.title
            && lhs.suggestion.displayURL == rhs.suggestion.displayURL
            && lhs.suggestion.highlightKey == rhs.suggestion.highlightKey
            && lhs.suggestion.faviconURL == rhs.suggestion.faviconURL
            && lhs.suggestion.resolvedFaviconLocalFile == rhs.suggestion.resolvedFaviconLocalFile
            && lhs.suggestion.isFavoriteBookmark == rhs.suggestion.isFavoriteBookmark
    }

    @Environment(\.theme) private var theme
    @Environment(\.launcherMouseHasMoved) private var mouseHasMoved

    private var isAIChat: Bool {
        suggestion.type == .aiChat
    }

    private var foregroundColor: Color {
        isFocused ? theme.foreground : .secondary
    }

    private var backgroundColor: Color {
        guard isFocused else { return .clear }
        return isAIChat ? theme.background : theme.foreground.opacity(0.1)
    }

    @ViewBuilder
    var icon: some View {
        let resolvedLocalFile = suggestion.resolvedFaviconLocalFile
        if isAIChat, let suggestionIcon = suggestion.icon, !suggestionIcon.isEmpty {
            Image(suggestionIcon)
                .resizable()
                .frame(width: 14, height: 14)
        } else if resolvedLocalFile != nil || suggestion.faviconURL != nil {
            FavIcon(
                isWebViewReady: true,
                favicon: suggestion.faviconURL,
                faviconLocalFile: resolvedLocalFile,
                textColor: Color(.secondaryLabelColor)
            )
        } else {
            Image(systemName: suggestion.type == .suggestedLink || suggestion.type == .bookmark ? "globe" : "magnifyingglass")
                .resizable()
                .frame(width: 14, height: 14)
                .foregroundStyle(
                    isFocused ? theme.foreground : .secondary
                )
        }
    }

    @ViewBuilder
    var actionLabel: some View {
        if isAIChat {
            HStack(alignment: .center, spacing: 10) {
                Text("Ask \(suggestion.name ?? "")  ↩")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        isFocused ? theme.foreground : .secondary
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme.foreground.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if suggestion.type == .bookmark {
            Image(systemName: suggestion.isFavoriteBookmark ? "star.fill" : "pin.fill")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isFocused ? theme.foreground.opacity(0.7) : .secondary.opacity(0.6))
                .padding(.trailing, 4)
        } else if suggestion.type == .openedTab {
            HStack(alignment: .center, spacing: 8) {
                Text("Switch to tab ")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        isFocused ? theme.foreground : .secondary
                    )

                Image(systemName: "arrow.right")
                    .resizable()
                    .frame(width: 12, height: 12)
                    .padding(6)
                    .background(
                        isFocused ? theme.foreground : theme.foreground.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .foregroundStyle(
                        isFocused ? theme.background : .secondary
                    )
            }
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            HStack(alignment: .center, spacing: 4) {
                if let highlightedTitle = suggestion.highlightedTitle {
                    Text(highlightedTitle)
                        .foregroundStyle(foregroundColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(suggestion.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(foregroundColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let displayURL = suggestion.displayURL {
                    if let highlightedURL = suggestion.highlightedURL {
                        Text(highlightedURL)
                            .foregroundStyle(Color(.secondaryLabelColor))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text(" — \(displayURL)")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(Color(.secondaryLabelColor))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            actionLabel
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onSelect()
        }
        .onHover { hover in
            guard hover, mouseHasMoved, !scrollGate.isScrolling else { return }
            onHoverFocus()
        }
    }
}
