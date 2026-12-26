import UIKit

/// Keeps the feed header readable on whatever is behind it. Same rule as the
/// Android SDK's `SellwildTextContrast`.
enum SellwildTextContrast {
    /// WCAG AA for large or bold text. Below this a configured color is replaced.
    static let minimumContrast: CGFloat = 3

    static let lightText = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let darkText = UIColor(red: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)

    /// What we assume is behind a see-through feed.
    private static let darkSurface = UIColor(red: 18 / 255, green: 18 / 255, blue: 18 / 255, alpha: 1)
    private static let lightSurface = UIColor(red: 1, green: 1, blue: 1, alpha: 1)

    /// The color behind the header, or `nil` to leave the header colors alone.
    /// `darkMode` comes from the host's `SellwildColorMode`; `nil` means the host
    /// hasn't opted in. A solid `ownBackground` is the answer; through a
    /// see-through one, `darkMode` stands in for the host's screen.
    static func backdrop(ownBackground: UIColor?, darkMode: Bool?) -> UIColor? {
        guard let dark = darkMode else { return nil }
        return over(ownBackground ?? .clear, dark ? darkSurface : lightSurface)
    }

    /// `preferred` if it is readable on `backdrop` (or there is none), else
    /// light or dark text.
    static func readable(_ preferred: UIColor, on backdrop: UIColor?) -> UIColor {
        guard let backdrop = backdrop,
              contrast(over(preferred, backdrop), backdrop) < minimumContrast else { return preferred }
        return contrast(lightText, backdrop) >= contrast(darkText, backdrop) ? lightText : darkText
    }

    /// WCAG contrast ratio of two opaque colors, 1 to 21.
    static func contrast(_ a: UIColor, _ b: UIColor) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `top` painted over the opaque `bottom`.
    static func over(_ top: UIColor, _ bottom: UIColor) -> UIColor {
        let t = rgba(top), b = rgba(bottom)
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x * t.a + y * (1 - t.a) }
        return UIColor(red: mix(t.r, b.r), green: mix(t.g, b.g), blue: mix(t.b, b.b), alpha: 1)
    }

    private static func luminance(_ color: UIColor) -> CGFloat {
        let c = rgba(color)
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private struct RGBA {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
    }

    private static func rgba(_ color: UIColor) -> RGBA {
        var c = RGBA()
        color.getRed(&c.r, green: &c.g, blue: &c.b, alpha: &c.a)
        return c
    }
}
