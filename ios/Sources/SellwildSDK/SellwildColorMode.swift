import UIKit

/// Whether `SellwildFeedView` keeps its header text readable on light and dark
/// screens, and how it knows which one it is on. Off unless the app sets it.
/// Same options as the Android SDK's `SellwildColorMode`.
@frozen public enum SellwildColorMode {
    /// Default. Off: the configured header colors are always used as they are.
    case unspecified
    /// Follow the device's (or the view's own) dark mode, and changes to it.
    case system
    /// The app's screen is light, whatever the device's dark mode says.
    case light
    /// The app's screen is dark, whatever the device's dark mode says.
    case dark

    /// Whether the screen is dark, or `nil` when unknown.
    func isDark(_ style: UIUserInterfaceStyle) -> Bool? {
        switch self {
        case .unspecified: return nil
        case .light: return false
        case .dark: return true
        case .system:
            switch style {
            case .dark: return true
            case .light: return false
            default: return nil
            }
        }
    }
}
