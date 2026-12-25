import SwiftUI

/// Non-publishing scroll gate shared between `LauncherSuggestionsView`'s `ScrollView` and rows
/// so trackpad scrolling over suggestions never triggers hover focus changes or scroll fighting.
final class SuggestionsScrollGate {
    var isScrolling = false
}

struct LauncherSuggestionsView: View {
    let suggestions: [LauncherSuggestion]
    @ObservedObject var focusState: LauncherFocusState
    let onHoverFocus: (UUID) -> Void
    let onSelect: (LauncherSuggestion) -> Void

    @State private var scrollGate = SuggestionsScrollGate()

    private static let rowHeight: CGFloat = 38
    private static let rowSpacing: CGFloat = 2
    private static let maxScrollHeight: CGFloat = 380

    private var estimatedContentHeight: CGFloat {
        guard !suggestions.isEmpty else { return 0 }
        return CGFloat(suggestions.count) * Self.rowHeight
            + CGFloat(max(0, suggestions.count - 1)) * Self.rowSpacing
    }

    var body: some View {
        let contentHeight = estimatedContentHeight
        let clampedHeight = min(contentHeight, Self.maxScrollHeight)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: contentHeight > Self.maxScrollHeight) {
                LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(suggestions) { suggestion in
                        LauncherSuggestionItem(
                            suggestion: suggestion,
                            isFocused: focusState.focusedID == suggestion.id,
                            scrollGate: scrollGate,
                            onHoverFocus: {
                                onHoverFocus(suggestion.id)
                            },
                            onSelect: {
                                onSelect(suggestion)
                            }
                        )
                        .equatable()
                        .id(suggestion.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: clampedHeight)
            .onScrollPhaseChange { _, newPhase in
                scrollGate.isScrolling = (newPhase != .idle)
            }
            .onChange(of: focusState.keyboardScrollRevision) { _, _ in
                proxy.scrollTo(focusState.focusedID)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .transaction { $0.animation = nil }
    }
}
