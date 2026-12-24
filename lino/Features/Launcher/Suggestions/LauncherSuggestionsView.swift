import SwiftUI

struct LauncherSuggestionsView: View {
    @Environment(\.theme) private var theme
    @Binding var text: String
    @Binding var suggestions: [LauncherSuggestion]
    @Binding var focusedElement: UUID

    private static let maxScrollHeight: CGFloat = 380

    private var distinctNamedSectionCount: Int {
        var seen = Set<LauncherSuggestionSection>()
        for suggestion in suggestions where suggestion.section.displayTitle != nil {
            seen.insert(suggestion.section)
            if seen.count > 1 { return seen.count }
        }
        return seen.count
    }

    private var shouldShowSectionHeaders: Bool {
        distinctNamedSectionCount > 1
    }

    private var estimatedContentHeight: CGFloat {
        var height = CGFloat(suggestions.count) * 40
        if shouldShowSectionHeaders {
            height += CGFloat(sectionHeaderCount) * 24
        }
        return height
    }

    private var sectionHeaderCount: Int {
        var count = 0
        var previous: LauncherSuggestionSection?
        for suggestion in suggestions {
            if suggestion.section != previous, suggestion.section.displayTitle != nil {
                count += 1
            }
            previous = suggestion.section
        }
        return count
    }

    var body: some View {
        Group {
            if estimatedContentHeight > Self.maxScrollHeight {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        rowsContent
                    }
                    .frame(height: Self.maxScrollHeight)
                    .onChange(of: focusedElement) { _, newFocused in
                        proxy.scrollTo(newFocused)
                    }
                }
            } else {
                rowsContent
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .transaction { $0.animation = nil }
    }

    private var rowsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                if shouldShowSectionHeaders,
                   let sectionTitle = suggestion.section.displayTitle,
                   index == 0 || suggestions[index - 1].section != suggestion.section
                {
                    Text(sectionTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.horizontal, 10)
                        .padding(.top, index == 0 ? 4 : 8)
                        .padding(.bottom, 2)
                }

                LauncherSuggestionItem(
                    suggestion: suggestion,
                    isFocused: focusedElement == suggestion.id,
                    query: text,
                    onHoverFocus: {
                        if focusedElement != suggestion.id {
                            focusedElement = suggestion.id
                        }
                    }
                )
                .id(suggestion.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
