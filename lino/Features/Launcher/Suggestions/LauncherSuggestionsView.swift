import SwiftUI

struct LauncherSuggestionsView: View {
    @Environment(\.theme) private var theme
    @Binding var text: String
    @Binding var suggestions: [LauncherSuggestion]
    @Binding var focusedElement: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(suggestions) { suggestion in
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
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .transaction { $0.animation = nil }
    }
}
