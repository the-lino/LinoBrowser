import SwiftUI

struct LauncherMain: View {
    @Binding var text: String
    @Binding var match: LauncherMatch?
    var isFocused: FocusState<Bool>.Binding
    var autoFocus: Bool = false
    var splitTargetAxis: SplitViewAxis? = nil
    let onTabPress: () -> Void
    let onSubmit: (String?) -> Void
    @ObservedObject var viewModel: LauncherViewModel

    @Environment(\.theme) private var theme
    @State private var isDeletingInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let splitTargetAxis {
                HStack(spacing: 6) {
                    Image(systemName: splitTargetAxis == .horizontal ? "rectangle.split.2x1" : "rectangle.split.1x2")
                        .font(.system(size: 11, weight: .semibold))
                    Text(L10n.string("Open in Split View"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(theme.foreground.opacity(0.72))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.foreground.opacity(0.08))
                )
                .padding(.horizontal, 6)
                .padding(.top, 2)
            }

            HStack(alignment: .center, spacing: 10) {
                if match == nil {
                    Image(systemName: getIconName(match: match, text: text))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color(.placeholderTextColor))
                }

                if match != nil {
                    SearchEngineCapsule(
                        text: match?.text ?? "",
                        color: match?.color ?? .blue,
                        foregroundColor: match?.foregroundColor ?? .white,
                        icon: match?.icon ?? ""
                    )
                    .layoutPriority(1)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
                LauncherTextField(
                    text: $text,
                    font: NSFont.systemFont(ofSize: 16, weight: .medium),
                    onTab: onTabPress,
                    onSubmit: {
                        if match != nil {
                            onSubmit(text)
                        } else {
                            viewModel.executeCommand()
                        }
                    },
                    onDelete: {
                        if text.isEmpty, let currentMatch = match {
                            text = currentMatch.originalAlias
                            match = nil
                            return true
                        }
                        return false
                    },
                    onMoveUp: {
                        viewModel.moveFocusedElement(.up)
                    },
                    onMoveDown: {
                        viewModel.moveFocusedElement(.down)
                    },
                    cursorColor: match?.color ?? theme.foreground,
                    placeholder: getPlaceholder(match: match),
                    shouldFocus: autoFocus || isFocused.wrappedValue,
                    onFocusChange: { focused in
                        if focused, !isFocused.wrappedValue {
                            isFocused.wrappedValue = true
                        }
                    },
                    inlineCompletion: match == nil ? viewModel.inlineCompletion : nil,
                    onDeletingChange: { isDeleting in
                        isDeletingInput = isDeleting
                    },
                    onClearInlineCompletion: {
                        viewModel.clearInlineCompletion()
                    }
                )
                .onChange(of: text) { _, newValue in
                    viewModel.currentText = newValue
                    // Avoid refill-on-clear while collapsing (unfocused).
                    guard isFocused.wrappedValue else { return }
                    viewModel.searchHandler(newValue, isDeleting: isDeletingInput)
                    isDeletingInput = false
                }
                .textFieldStyle(PlainTextFieldStyle())
                .focused(isFocused)
            }
            .animation(.easeOut(duration: 0.14), value: match?.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            if match == nil, isFocused.wrappedValue, !viewModel.suggestions.isEmpty {
                LauncherSuggestionsView(
                    suggestions: viewModel.suggestions,
                    focusState: viewModel.focusState,
                    onHoverFocus: { id in
                        viewModel.focusSuggestionFromHover(id)
                    },
                    onSelect: { suggestion in
                        viewModel.executeSuggestion(suggestion)
                    }
                )
            }
        }
        .padding(8)
        .frame(minWidth: 320, maxWidth: 814, alignment: .leading)
        .background {
            ZStack {
                BlurEffectView(material: .popover, blendingMode: .withinWindow)
                theme.launcherMainBackground
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(
                color: (match?.color ?? Color.black).opacity(match == nil ? 0.12 : 0.18),
                radius: 24, x: 0, y: 12
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    Color(match?.color ?? theme.foreground)
                        .opacity(match == nil ? 0.06 : 0.16),
                    lineWidth: 1
                )
                .padding(0.25)
                .allowsHitTesting(false)
        )
    }

    private func getPlaceholder(match: LauncherMatch?) -> String {
        guard let match else {
            if splitTargetAxis != nil {
                return L10n.string("Search or choose a tab to open in Split View...")
            }
            return L10n.string("Search the web or enter url...")
        }

        if let engine = viewModel.searchEngineService.getSearchEngine(byName: match.text) {
            return engine.isAIChat
                ? L10n.format("Ask %@", engine.name)
                : L10n.format("Search on %@", engine.name)
        }

        return L10n.format("Search on %@", match.text)
    }

    private func getIconName(match: LauncherMatch?, text: String) -> String {
        if match != nil {
            return "magnifyingglass"
        }
        return (isValidURL(text) || viewModel.inlineCompletion != nil) ? "globe" : "magnifyingglass"
    }
}
