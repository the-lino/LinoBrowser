import AppKit
import SwiftUI

struct PasswordAutofillOverlayView: View {
    let overlay: PasswordAutofillOverlayState
    let tab: Tab

    private let overlayWidth: CGFloat = 300
    private let cornerRadius: CGFloat = 12
    @Environment(\.colorScheme) private var colorScheme
    @State private var isManagePasswordsHovered = false

    private var theme: Theme { Theme(colorScheme: colorScheme) }

    private var scaledFocusRect: CGRect {
        let zoom = max(tab.browserPage?.pageZoom ?? 1.0, 0.01)
        let rect = overlay.focus.rect.cgRect
        return CGRect(
            x: rect.origin.x * zoom,
            y: rect.origin.y * zoom,
            width: rect.size.width * zoom,
            height: rect.size.height * zoom
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let estimatedHeight: CGFloat = CGFloat(max(1, overlay.suggestions.count)) * 34 + 52
            let clampedX = min(
                max(12, scaledFocusRect.minX),
                max(12, proxy.size.width - overlayWidth - 12)
            )
            let belowY = scaledFocusRect.maxY + 6
            let aboveY = max(12, scaledFocusRect.minY - estimatedHeight - 6)
            let clampedY = (belowY + estimatedHeight <= proxy.size.height - 12) ? belowY : aboveY

            content
                .frame(width: overlayWidth)
                .background {
                    ZStack {
                        InteractiveHitRegion()
                        theme.popoverBackground
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 16, x: 0, y: 6)
                .offset(x: clampedX, y: clampedY)
                .allowsHitTesting(true)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            if overlay.suggestions.isEmpty {
                Text("No autofill suggestions available.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                    .padding(8)
            } else {
                ForEach(Array(overlay.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    PasswordSuggestionButton(
                        host: suggestion.host,
                        isSelected: overlay.selectedSuggestionIndex == index,
                        theme: theme
                    ) {
                        activate(suggestion)
                    } onHoverChanged: { isHovering in
                        if isHovering {
                            tab.passwordCoordinator?.updateSelection(to: index, for: overlay)
                        }
                    } content: {
                        suggestionContent(for: suggestion)
                    }
                }
            }

            Divider()
                .opacity(0.45)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

            Button {
                tab.passwordCoordinator?.openPasswordsManager()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.foreground.opacity(0.75))
                        .frame(width: 16, alignment: .center)
                    Text("Manage Passwords")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.foreground)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.foreground.opacity(isManagePasswordsHovered ? 0.08 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isManagePasswordsHovered = $0 }
        }
        .padding(6)
    }

    @ViewBuilder
    private func suggestionContent(for suggestion: PasswordAutofillSuggestion) -> some View {
        switch suggestion {
        case let .generatedPassword(_, password):
            suggestionText(
                title: Text("Use Strong Password"),
                subtitle: Text(password).font(.system(size: 11, design: .monospaced))
            )
        case let .savedCredential(entry):
            // Only repeat the host when it differs from the page, e.g. a credential saved on a sibling subdomain.
            suggestionText(
                title: Text(entry.displayUsername),
                subtitle: entry.host == overlay.focus.hostname ? nil : Text(entry.host)
            )
        case let .email(suggestion):
            suggestionText(
                title: Text(suggestion.email),
                subtitle: Text(L10n.format("Use email from %@", suggestion.host))
            )
        }
    }

    private func suggestionText(title: Text, subtitle: Text?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            title
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            if let subtitle {
                subtitle
                    .font(.system(size: 11))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
            }
        }
    }

    private func activate(_ suggestion: PasswordAutofillSuggestion) {
        switch suggestion {
        case .generatedPassword:
            tab.passwordCoordinator?.fillGeneratedPassword(for: overlay)
        case let .savedCredential(entry):
            tab.passwordCoordinator?.autofill(entry, for: overlay)
        case let .email(emailSuggestion):
            tab.passwordCoordinator?.fillEmailSuggestion(emailSuggestion, for: overlay)
        }
    }
}

struct PasswordAutofillTriggerView: View {
    let overlay: PasswordAutofillOverlayState
    let tab: Tab

    private let buttonSize: CGFloat = 24
    private let fieldInset: CGFloat = 9
    private let cornerRadius: CGFloat = 6

    @State private var isHovering = false

    var body: some View {
        GeometryReader { proxy in
            Button {
                tab.passwordCoordinator?.presentTriggerOverlay()
            } label: {
                Image(systemName: "key.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#4A4A4A"))
                    .frame(width: buttonSize, height: buttonSize)
                    .background {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                Color(hex: "#EFEFEF")
                                    .opacity(isHovering ? 1 : 0.7)
                            )
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.8)
                            .fill(Color.white.opacity(isHovering ? 0.08 : 0))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .background(InteractiveHitRegion())
            .onHover { isHovering = $0 }
            .offset(
                x: triggerX(in: proxy.size),
                y: triggerY(in: proxy.size)
            )
        }
    }

    private var scaledFocusRect: CGRect {
        let zoom = max(tab.browserPage?.pageZoom ?? 1.0, 0.01)
        let rect = overlay.focus.rect.cgRect
        return CGRect(
            x: rect.origin.x * zoom,
            y: rect.origin.y * zoom,
            width: rect.size.width * zoom,
            height: rect.size.height * zoom
        )
    }

    private func triggerX(in size: CGSize) -> CGFloat {
        let rect = scaledFocusRect
        let preferred = rect.maxX - buttonSize - fieldInset
        return min(max(8, preferred), max(8, size.width - buttonSize - 8))
    }

    private func triggerY(in size: CGSize) -> CGFloat {
        let rect = scaledFocusRect
        let preferred = rect.midY - (buttonSize / 2)
        return min(max(8, preferred), max(8, size.height - buttonSize - 8))
    }
}

private struct PasswordSuggestionButton<Content: View>: View {
    let host: String
    let isSelected: Bool
    let theme: Theme
    let action: () -> Void
    let onHoverChanged: (Bool) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SiteFaviconView(host: host, size: 16, cornerRadius: 4)
                content()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(isSelected ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { onHoverChanged($0) }
    }
}

struct SiteFaviconView: View {
    let host: String
    var size: CGFloat = 24
    var cornerRadius: CGFloat = 6

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.white)
                    )
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .clear))
                    .overlay {
                        Image(systemName: "globe")
                            .resizable()
                            .scaledToFit()
                            .padding(2)
                            .frame(width: size, height: size)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear(perform: loadFavicon)
        .onChange(of: host) {
            loadFavicon()
        }
    }

    private func loadFavicon() {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else {
            image = nil
            return
        }

        FaviconService.shared.fetchFaviconSync(for: "https://\(normalizedHost)") { favicon in
            DispatchQueue.main.async {
                self.image = favicon
            }
        }
    }
}
