import SwiftUI

struct LauncherSuggestionItem: View {
    let suggestion: LauncherSuggestion
    let isFocused: Bool
    var query: String = ""
    let onHoverFocus: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.launcherMouseHasMoved) private var mouseHasMoved
    @EnvironmentObject var appState: AppState

    private var isAIChat: Bool {
        suggestion.type == .aiChat
    }

    private var formattedURL: String? {
        guard let url = suggestion.url else { return nil }
        return LauncherSuggestionRanker.displayURL(for: url)
    }

    private var shouldShowURL: Bool {
        guard let url = suggestion.url, let formatted = formattedURL else { return false }
        if isAIChat || suggestion.type == .suggestedQuery { return false }
        if suggestion.type == .openedTab && !suggestion.isBookmark { return false }
        let urlString = url.absoluteString
        if suggestion.title == urlString
            || suggestion.title.caseInsensitiveCompare(formatted) == .orderedSame
            || urlString.hasSuffix("://\(suggestion.title)")
            || urlString.hasSuffix("://\(suggestion.title)/")
        { return false }
        return true
    }

    private func highlightedText(
        _ text: String,
        fontSize: CGFloat,
        baseWeight: Font.Weight,
        highlightWeight: Font.Weight,
        highlightColor: Color? = nil
    ) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: fontSize, weight: baseWeight)
        let tokens = LauncherSuggestionRanker.tokens(from: query)
        guard !tokens.isEmpty, !isAIChat else { return attributed }

        for token in tokens where !token.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(
                      of: token,
                      options: [.caseInsensitive, .diacriticInsensitive],
                      range: searchStart ..< text.endIndex
                  )
            {
                if let attrRange = Range(range, in: attributed) {
                    attributed[attrRange].font = .system(size: fontSize, weight: highlightWeight)
                    if let highlightColor {
                        attributed[attrRange].foregroundColor = highlightColor
                    }
                }
                searchStart = range.upperBound
            }
        }
        return attributed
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
        let resolvedLocalFile = suggestion.faviconLocalFile
            ?? suggestion.url.flatMap { FaviconService.shared.cachedFaviconFileURL(for: $0) }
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
            .background(theme.foreground.opacity(0.07))
            .clipConditionallyConcentric(cornerRadius: 8, style: .continuous)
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
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                isFocused
                                    ? theme.foreground : theme.foreground.opacity(0.07)
                            )
                    )
                    .foregroundStyle(
                        isFocused ? theme.background : .secondary
                    )
            }
            .clipConditionallyConcentric(cornerRadius: 8, style: .continuous)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            HStack(alignment: .center, spacing: 4) {
                Text(
                    highlightedText(
                        suggestion.title,
                        fontSize: 13.5,
                        baseWeight: .medium,
                        highlightWeight: .semibold,
                        highlightColor: isFocused ? nil : theme.foreground.opacity(0.9)
                    )
                )
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .truncationMode(.tail)

                if shouldShowURL, let formattedURL {
                    Text(
                        highlightedText(
                            " — \(formattedURL)",
                            fontSize: 12.5,
                            baseWeight: .regular,
                            highlightWeight: .semibold,
                            highlightColor: theme.foreground.opacity(0.75)
                        )
                    )
                    .foregroundStyle(Color(.secondaryLabelColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            actionLabel
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor)
        .clipConditionallyConcentric(cornerRadius: 11, style: .continuous)
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            suggestion.action()
            DispatchQueue.main.async {
                appState.showLauncher = false
                appState.isURLBarEditing = false
            }
        }
        .onHover { hover in
            if hover, mouseHasMoved {
                onHoverFocus()
            }
        }
    }
}
