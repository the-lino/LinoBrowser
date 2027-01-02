import AppKit
import SwiftUI

struct AppearanceSelector: View {
    @Binding var selection: AppAppearance
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appearanceManager: AppearanceManager
    @State private var isCustomColorPopoverPresented = false
    @State private var hoveredAppearance: AppAppearance?

    // Matches the exact width of the 3 appearance cards (116 * 3 + 16 * 2 = 380).
    private static let blockWidth: CGFloat = 380

    private struct Option: Identifiable {
        let appearance: AppAppearance
        let imageName: String
        let title: String
        var id: AppAppearance { appearance }
    }

    private var options: [Option] {
        [
            .init(appearance: .light, imageName: "appearance-light", title: L10n.string("Light")),
            .init(appearance: .dark, imageName: "appearance-dark", title: L10n.string("Dark")),
            .init(appearance: .system, imageName: "appearance-system", title: L10n.string("Auto"))
        ]
    }

    private var surfaceHairline: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    var body: some View {
        SettingsCard(header: "Appearance") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    ForEach(options) { opt in
                        let isSelected = selection == opt.appearance
                        let isHovered = hoveredAppearance == opt.appearance

                        Button {
                            selection = opt.appearance
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(opt.imageName)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 116, height: 74)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(
                                                isSelected
                                                    ? theme.accent
                                                    : (isHovered ? theme.foreground.opacity(0.24) : surfaceHairline),
                                                lineWidth: isSelected ? 2 : 1
                                            )
                                    )

                                Text(opt.title)
                                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                                    .foregroundStyle(isSelected || isHovered ? theme.foreground : theme.mutedForeground)
                            }
                        }
                        .buttonStyle(SettingsTactileButtonStyle())
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.12)) {
                                hoveredAppearance = hovering ? opt.appearance : (hoveredAppearance == opt.appearance ? nil : hoveredAppearance)
                            }
                        }
                    }
                }
                .frame(width: Self.blockWidth, alignment: .leading)

                themeColorSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var themeColorSection: some View {
        let isCustom = appearanceManager.themePreset == .custom

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.string("Theme color"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.foreground)

                if isCustom {
                    Button(action: openCustomColorPicker) {
                        Text(appearanceManager.customThemeHex)
                            .font(.system(size: 11.5, weight: .medium).monospaced())
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Custom color"))
                } else {
                    Text(appearanceManager.themePreset.displayName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                }

                Spacer(minLength: 8)

                if appearanceManager.themePreset != .default {
                    Button {
                        isCustomColorPopoverPresented = false
                        appearanceManager.resetThemeToDefault()
                    } label: {
                        Text(L10n.string("Reset to Default"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: Self.blockWidth, alignment: .leading)

            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach(ThemePreset.builtInPresets) { preset in
                        let swatch = Theme.swatchColors(for: preset, colorScheme: colorScheme)
                        ThemeSwatchButton(
                            topLeft: swatch.frame,
                            bottomRight: swatch.accent,
                            isSelected: appearanceManager.themePreset == preset,
                            isCustomTrigger: false,
                            selectionRingColor: theme.accent,
                            hoverRingColor: surfaceHairline,
                            mutedBackground: theme.mutedBackground,
                            foreground: theme.foreground,
                            hairline: surfaceHairline,
                            accessibilityLabel: preset.displayName
                        ) {
                            isCustomColorPopoverPresented = false
                            appearanceManager.selectThemePreset(preset)
                        }
                        .help(preset.displayName)
                    }
                }

                Rectangle()
                    .fill(surfaceHairline)
                    .frame(width: 1, height: 16)
                    .padding(.leading, 12)
                    .padding(.trailing, 11)

                customThemeSwatchButton
            }
            .frame(width: Self.blockWidth, alignment: .leading)
        }
    }

    private var customThemeSwatchButton: some View {
        let isCustom = appearanceManager.themePreset == .custom
        let customSwatch = Theme.swatchColors(
            for: .custom,
            customHex: appearanceManager.customThemeHex,
            colorScheme: colorScheme
        )

        return ThemeSwatchButton(
            topLeft: customSwatch.frame,
            bottomRight: customSwatch.accent,
            isSelected: isCustom,
            isCustomTrigger: true,
            selectionRingColor: theme.accent,
            hoverRingColor: surfaceHairline,
            mutedBackground: theme.mutedBackground,
            foreground: theme.foreground,
            hairline: surfaceHairline,
            accessibilityLabel: L10n.string("Custom color"),
            action: openCustomColorPicker
        )
        .help(L10n.string("Custom color"))
        .popover(isPresented: $isCustomColorPopoverPresented, arrowEdge: .bottom) {
            CustomThemeColorPopover(
                appearanceManager: appearanceManager,
                colorScheme: colorScheme
            )
            .withTheme()
        }
    }

    private func openCustomColorPicker() {
        if appearanceManager.themePreset != .custom {
            let seedHex = appearanceManager.themePreset.seedHex ?? appearanceManager.customThemeHex
            appearanceManager.setCustomThemeHex(seedHex)
        }
        isCustomColorPopoverPresented = true
    }
}

private struct DiagonalSwatchDisc: View {
    let topLeft: Color
    let bottomRight: Color
    let size: CGFloat
    let hairline: Color

    var body: some View {
        ZStack {
            bottomRight
            topLeft
                .clipShape(DiagonalHalfShape())
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(hairline, lineWidth: 0.75))
    }
}

private struct DiagonalHalfShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct ThemeSwatchButton: View {
    let topLeft: Color
    let bottomRight: Color
    let isSelected: Bool
    let isCustomTrigger: Bool
    let selectionRingColor: Color
    let hoverRingColor: Color
    let mutedBackground: Color
    let foreground: Color
    let hairline: Color
    let accessibilityLabel: String
    let action: () -> Void

    @State private var isHovered = false

    private static let spectrumGradient = AngularGradient(
        colors: [
            Color(hex: "#FF5E57"),
            Color(hex: "#FFB142"),
            Color(hex: "#33D9B2"),
            Color(hex: "#34ACE0"),
            Color(hex: "#706FD3"),
            Color(hex: "#FF5E57")
        ],
        center: .center
    )

    var body: some View {
        Button(action: action) {
            ZStack {
                if isCustomTrigger && !isSelected {
                    Circle()
                        .fill(mutedBackground.opacity(0.55))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(Self.spectrumGradient, lineWidth: 1.75))
                        .overlay(
                            Image(systemName: "eyedropper")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(foreground.opacity(0.82))
                        )
                } else {
                    DiagonalSwatchDisc(
                        topLeft: topLeft,
                        bottomRight: bottomRight,
                        size: 24,
                        hairline: hairline
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 0.75)

                    if isSelected {
                        Image(systemName: isCustomTrigger ? "eyedropper" : "checkmark")
                            .font(.system(size: isCustomTrigger ? 9.5 : 9, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.45), radius: 2, y: 0.5)
                    }
                }
            }
            .frame(width: 30, height: 30)
            .overlay(
                Circle()
                    .stroke(
                        isSelected ? selectionRingColor : (isHovered ? hoverRingColor : Color.clear),
                        lineWidth: isSelected ? 2 : 1.25
                    )
            )
            .contentShape(Circle())
        }
        .buttonStyle(SettingsTactileButtonStyle())
        .accessibilityLabel(accessibilityLabel)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}

private struct CustomThemeColorPopover: View {
    @ObservedObject var appearanceManager: AppearanceManager
    let colorScheme: ColorScheme
    @Environment(\.theme) private var theme

    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double
    @State private var hexInput: String
    @State private var isHexFocused = false
    @State private var isEyedropperHovered = false

    private static let hueSpectrumColors: [Color] = (0 ... 6).map { step in
        Color(hue: Double(step) / 6.0, saturation: 1, brightness: 1)
    }

    init(appearanceManager: AppearanceManager, colorScheme: ColorScheme) {
        self.appearanceManager = appearanceManager
        self.colorScheme = colorScheme
        let initialHex = appearanceManager.customThemeHex
        let hsb = Self.hsb(fromHex: initialHex)
        _hue = State(initialValue: hsb.hue)
        _saturation = State(initialValue: hsb.saturation)
        _brightness = State(initialValue: hsb.brightness)
        _hexInput = State(initialValue: initialHex)
    }

    private var hairline: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    private var currentSeedColor: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private var currentSwatch: (frame: Color, accent: Color) {
        Theme.swatchColors(for: .custom, customHex: appearanceManager.customThemeHex, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text(L10n.string("Custom color"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Spacer()

                Button(action: sampleColorFromScreen) {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isEyedropperHovered ? theme.foreground : theme.mutedForeground)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.mutedBackground.opacity(isEyedropperHovered ? 0.95 : 0.6))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(hairline, lineWidth: 0.5)
                        )
                }
                .buttonStyle(SettingsTactileButtonStyle())
                .help(L10n.string("Pick color from screen"))
                .onHover { isEyedropperHovered = $0 }
            }

            saturationBrightnessCanvas
            hueSlider
            hexFooterRow
        }
        .padding(14)
        .frame(width: 252)
    }

    private var saturationBrightnessCanvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let knobX = min(max(saturation, 0), 1) * size.width
            let knobY = (1 - min(max(brightness, 0), 1)) * size.height

            ZStack {
                Color(hue: hue, saturation: 1, brightness: 1)
                LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)

                Circle()
                    .fill(currentSeedColor)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(.white, lineWidth: 2.2))
                    .shadow(color: .black.opacity(0.35), radius: 2.5, y: 1)
                    .position(x: knobX, y: knobY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(hairline, lineWidth: 0.75))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    saturation = min(max(value.location.x / max(size.width, 1), 0), 1)
                    brightness = 1 - min(max(value.location.y / max(size.height, 1), 0), 1)
                    applyCurrentHSB()
                }
            )
        }
        .frame(height: 146)
    }

    private var hueSlider: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let knobSize: CGFloat = 16
            let travel = max(width - knobSize, 1)
            let knobX = (knobSize / 2) + min(max(hue, 0), 1) * travel

            ZStack {
                Capsule()
                    .fill(LinearGradient(colors: Self.hueSpectrumColors, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 12)
                    .overlay(Capsule().stroke(hairline, lineWidth: 0.5))

                Circle()
                    .fill(Color(hue: hue, saturation: 1, brightness: 1))
                    .frame(width: knobSize, height: knobSize)
                    .overlay(Circle().stroke(.white, lineWidth: 2.2))
                    .shadow(color: .black.opacity(0.30), radius: 2, y: 1)
                    .position(x: knobX, y: proxy.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    hue = min(max((value.location.x - knobSize / 2) / travel, 0), 1)
                    applyCurrentHSB()
                }
            )
        }
        .frame(height: 18)
    }

    private var hexFooterRow: some View {
        HStack(spacing: 10) {
            DiagonalSwatchDisc(
                topLeft: currentSwatch.frame,
                bottomRight: currentSwatch.accent,
                size: 28,
                hairline: hairline
            )

            HStack(spacing: 6) {
                Text("HEX")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)

                TextField("#4A6FA5", text: $hexInput, onEditingChanged: { editing in
                    isHexFocused = editing
                    if !editing { commitHexInput() }
                }, onCommit: commitHexInput)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium).monospaced())
                .foregroundStyle(theme.foreground)
                .onChange(of: hexInput) { _, newValue in
                    let stripped = newValue
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                    guard stripped.count == 6 else { return }
                    let normalized = Theme.normalizedHex(newValue, fallback: "")
                    guard !normalized.isEmpty, normalized != appearanceManager.customThemeHex else { return }
                    applyHexWithoutOverwritingField(normalized)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.60))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isHexFocused ? theme.accent.opacity(0.85) : hairline, lineWidth: 1)
            )
        }
    }

    private func applyCurrentHSB() {
        let hex = Self.hex(hue: hue, saturation: saturation, brightness: brightness)
        hexInput = hex
        appearanceManager.setCustomThemeHex(hex)
    }

    private func applyHexWithoutOverwritingField(_ hex: String) {
        let hsb = Self.hsb(fromHex: hex)
        hue = hsb.hue
        saturation = hsb.saturation
        brightness = hsb.brightness
        appearanceManager.setCustomThemeHex(hex)
    }

    private func commitHexInput() {
        let normalized = Theme.normalizedHex(hexInput, fallback: appearanceManager.customThemeHex)
        hexInput = normalized
        applyHexWithoutOverwritingField(normalized)
    }

    private func sampleColorFromScreen() {
        NSColorSampler().show { selected in
            guard let selected, let srgb = selected.usingColorSpace(.sRGB) else { return }
            let red = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
            let green = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
            let blue = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
            let hex = String(format: "#%02X%02X%02X", red, green, blue)
            hexInput = hex
            applyHexWithoutOverwritingField(hex)
        }
    }

    private static func hsb(fromHex hex: String) -> (hue: Double, saturation: Double, brightness: Double) {
        let nsColor = NSColor(Color(hex: hex)).usingColorSpace(.sRGB)
            ?? NSColor(srgbRed: 74.0 / 255.0, green: 111.0 / 255.0, blue: 165.0 / 255.0, alpha: 1)
        let red = Double(nsColor.redComponent)
        let green = Double(nsColor.greenComponent)
        let blue = Double(nsColor.blueComponent)
        let maxVal = max(red, max(green, blue))
        let delta = maxVal - min(red, min(green, blue))

        var hueValue = 0.0
        if delta > 0.0001 {
            if maxVal == red {
                hueValue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6.0
            } else if maxVal == green {
                hueValue = (((blue - red) / delta) + 2) / 6.0
            } else {
                hueValue = (((red - green) / delta) + 4) / 6.0
            }
            if hueValue < 0 { hueValue += 1 }
        }
        return (hueValue, maxVal > 0.0001 ? (delta / maxVal) : 0, maxVal)
    }

    private static func hex(hue: Double, saturation: Double, brightness: Double) -> String {
        let hWrapped = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
        let sector = hWrapped * 6.0
        let chroma = brightness * saturation
        let second = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let match = brightness - chroma

        let (rPrime, gPrime, bPrime): (Double, Double, Double)
        switch sector {
        case 0 ..< 1: (rPrime, gPrime, bPrime) = (chroma, second, 0)
        case 1 ..< 2: (rPrime, gPrime, bPrime) = (second, chroma, 0)
        case 2 ..< 3: (rPrime, gPrime, bPrime) = (0, chroma, second)
        case 3 ..< 4: (rPrime, gPrime, bPrime) = (0, second, chroma)
        case 4 ..< 5: (rPrime, gPrime, bPrime) = (second, 0, chroma)
        default: (rPrime, gPrime, bPrime) = (chroma, 0, second)
        }

        let red = min(max(Int(((rPrime + match) * 255).rounded()), 0), 255)
        let green = min(max(Int(((gPrime + match) * 255).rounded()), 0), 255)
        let blue = min(max(Int(((bPrime + match) * 255).rounded()), 0), 255)
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}
