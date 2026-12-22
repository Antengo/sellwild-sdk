import UIKit

/// Keeps the feed header readable on the feed's background. Same rule as the
/// Android SDK's `SellwildTextContrast`.
enum SellwildTextContrast {
    /// WCAG AA for large or bold text. Below this a configured color is replaced.
    static let minimumContrast: CGFloat = 3

    static let lightText = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let darkText = UIColor(red: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)

    /// `preferred` if it is readable on `backdrop`, else light or dark text. A
    /// see-through backdrop hides what is really behind the text, so `preferred`
    /// is kept.
    static func readable(_ preferred: UIColor, on backdrop: UIColor) -> UIColor {
        let back = rgba(backdrop)
        guard back.a >= 1 else { return preferred }
        let text = rgba(preferred)
        func mix(_ top: CGFloat, _ bottom: CGFloat) -> CGFloat { top * text.a + bottom * (1 - text.a) }
        let seen = UIColor(red: mix(text.r, back.r), green: mix(text.g, back.g), blue: mix(text.b, back.b), alpha: 1)
        if contrast(seen, backdrop) >= minimumContrast { return preferred }
        return contrast(lightText, backdrop) >= contrast(darkText, backdrop) ? lightText : darkText
    }

    /// WCAG contrast ratio of two opaque colors, 1 to 21.
    static func contrast(_ a: UIColor, _ b: UIColor) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func luminance(_ color: UIColor) -> CGFloat {
        let c = rgba(color)
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private static func rgba(_ color: UIColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }
}
