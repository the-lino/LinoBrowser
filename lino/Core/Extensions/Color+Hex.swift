import SwiftUI

// swiftlint:disable identifier_name
extension Color {
    init(hex: String) {
        let utf8 = hex.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        @inline(__always)
        func isAlnumASCII(_ byte: UInt8) -> Bool {
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
        }
        while start < end, !isAlnumASCII(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isAlnumASCII(utf8[prev]) { break }
            end = prev
        }

        let count = utf8.distance(from: start, to: end)
        var int: UInt64 = 0
        var idx = start
        while idx < end {
            let b = utf8[idx]
            let digit: UInt64
            if b >= 48 && b <= 57 {
                digit = UInt64(b - 48)
            } else if b >= 65 && b <= 70 {
                digit = UInt64(b - 55)
            } else if b >= 97 && b <= 102 {
                digit = UInt64(b - 87)
            } else {
                break
            }
            int = (int << 4) | digit
            utf8.formIndex(after: &idx)
        }

        let a: UInt64, r: UInt64, g: UInt64, b: UInt64
        switch count {
        case 3:  // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:  // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:  // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }

    /// Converts the Color to a hex string in `#RRGGBB` or `#RRGGBBAA` format
    func toHex(includeAlpha: Bool = false) -> String? {
        let nsColor = NSColor(self)
        guard let rgbColor = nsColor.usingColorSpace(.sRGB) else {
            return nil
        }

        let r = Int((rgbColor.redComponent * 255).rounded())
        let g = Int((rgbColor.greenComponent * 255).rounded())
        let b = Int((rgbColor.blueComponent * 255).rounded())
        let a = Int((rgbColor.alphaComponent * 255).rounded())

        return includeAlpha
            ? String(format: "#%02X%02X%02X%02X", r, g, b, a)
            : String(format: "#%02X%02X%02X", r, g, b)
    }
}
