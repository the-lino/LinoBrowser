import AppKit
import SwiftUI

// swiftlint:disable identifier_name
struct Theme: Equatable {
    static let light = Theme(precomputed: .light)
    static let dark = Theme(precomputed: .dark)

    let colorScheme: ColorScheme
    let primary: Color
    let primaryDark: Color
    let accent: Color
    let background: Color
    let foreground: Color
    let subtleWindowBackgroundColor: Color
    let solidWindowBackgroundColor: Color
    let invertedSolidWindowBackgroundColor: Color
    let activeTabBackground: Color
    let mutedBackground: Color
    let popoverBackground: Color
    let popoverMutedBackground: Color
    let mutedForeground: Color
    let disabledBackground: Color
    let disabledForeground: Color
    let launcherMainBackground: Color
    let placeholder: Color
    let border: Color
    let destructive: Color
    let success: Color
    let warning: Color
    let info: Color

    /// Search engine colors
    let grok: Color
    let claude: Color
    let openai: Color
    let t3chat: Color
    let perplexity: Color
    let reddit: Color
    let x: Color
    let google: Color
    let youtube: Color
    let github: Color

    init(colorScheme: ColorScheme) {
        self = (colorScheme == .dark) ? Self.dark : Self.light
    }

    private init(precomputed colorScheme: ColorScheme) {
        let isDark = (colorScheme == .dark)
        let primary = Color(hex: "#f3e5d6")
        let primaryDark = Color(hex: "#141414")
        let popoverBg = isDark ? Color(hex: "#242424") : .white

        self.colorScheme = colorScheme
        self.primary = primary
        self.primaryDark = primaryDark
        self.accent = isDark ? Color(hex: "#6289BF") : Color(hex: "#4A6FA5")
        self.background = isDark ? Color(hex: "#0F0E0E") : .white
        self.foreground = isDark ? .white : .black
        self.subtleWindowBackgroundColor = isDark ? primaryDark.opacity(0.3) : primary.opacity(0.3)
        self.solidWindowBackgroundColor = isDark ? primaryDark : primary
        self.invertedSolidWindowBackgroundColor = isDark ? primary : primaryDark
        self.activeTabBackground = isDark ? .white.opacity(0.15) : primaryDark.opacity(0.8)
        self.mutedBackground = isDark ? .white.opacity(0.17) : primaryDark.opacity(0.1)
        self.popoverBackground = popoverBg
        self.popoverMutedBackground = isDark ? Color(hex: "#1d1d1d") : primaryDark.opacity(0.1)
        self.mutedForeground = .secondary
        self.disabledBackground = isDark ? .white.opacity(0.20) : primaryDark.opacity(0.16)
        self.disabledForeground = isDark ? .white.opacity(0.3) : Color(.disabledControlTextColor)
        self.launcherMainBackground = isDark ? popoverBg.opacity(0.75) : .white.opacity(0.8)
        self.placeholder = Color(.placeholderTextColor)
        self.border = Color(.separatorColor)
        self.destructive = Color(hex: "#FF6969")
        self.success = Color(hex: "#93DA97")
        self.warning = Color(hex: "#FFBF78")
        self.info = Color(hex: "#799EFF")
        self.grok = isDark ? .white : .black
        self.claude = Color(hex: "#d97757")
        self.openai = isDark ? .white : .black
        self.t3chat = Color(hex: "#960971")
        self.perplexity = Color(hex: "#20808D")
        self.reddit = Color(hex: "#FF4500")
        self.x = isDark ? .white : .black
        self.google = .blue
        self.youtube = Color(hex: "#FC0D1B")
        self.github = isDark ? .white : Color(hex: "#181717")
    }

    static func == (lhs: Theme, rhs: Theme) -> Bool {
        lhs.colorScheme == rhs.colorScheme
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.light
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

struct ThemeProvider: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.environment(\.theme, colorScheme == .dark ? Theme.dark : Theme.light)
    }
}
