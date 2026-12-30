import UIKit

/// Calls back once when a view has been on screen for a second: half of it, or,
/// for a view bigger than the screen, half the screen covered by it. The web
/// widget's `widget_seen` rule.
///
/// Checks twice a second while the view is in a window. It sees scroll views and
/// clipping parents, but not another view drawn on top. Main thread only.
final class SellwildSeenWatch {
    static let ratio: CGFloat = 0.5
    static let interval: TimeInterval = 0.5
    /// Checks in a row that must pass: at 0, 0.5 and 1 second.
    static let checksNeeded = 3

    /// Whether the app is in front. Tests replace it.
    static var isAppActive = appIsActive
    static let appIsActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    private weak var view: UIView?
    private var onSeen: (() -> Void)?
    private var timer: Timer?
    private var passed = 0

    deinit { timer?.invalidate() }

    /// Start over for `view`. Waits by itself until the view is in a window, if
    /// the owner calls `windowChanged()`.
    func start(_ view: UIView, onSeen: @escaping () -> Void) {
        stop()
        self.view = view
        self.onSeen = onSeen
        windowChanged()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        onSeen = nil
        passed = 0
    }

    /// The view moved to a window or left it: no checks while it is in none.
    func windowChanged() {
        timer?.invalidate()
        timer = nil
        passed = 0
        guard onSeen != nil, view?.window != nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    private func check() {
        guard let view, let window = view.window else { return windowChanged() }
        let visible = Self.isAppActive() ? Self.visibleSize(of: view) : .zero
        passed = Self.isSeen(visible: visible, view: view.bounds.size, screen: window.bounds.size) ? passed + 1 : 0
        guard passed >= Self.checksNeeded, let onSeen else { return }
        stop()
        onSeen()
    }

    static func isSeen(visible: CGSize, view: CGSize, screen: CGSize) -> Bool {
        let shown = visible.width * visible.height
        guard shown > 0 else { return false }
        return shown >= min(view.width * view.height, screen.width * screen.height) * ratio
    }

    /// The part of `view` inside its window and every parent that clips.
    static func visibleSize(of view: UIView) -> CGSize {
        var rect = view.bounds
        var current = view
        while true {
            if current.isHidden || current.alpha < 0.01 { return .zero }
            guard let parent = current.superview else { break }
            rect = current.convert(rect, to: parent)
            if parent.clipsToBounds || parent is UIWindow { rect = rect.intersection(parent.bounds) }
            if rect.isNull || rect.isEmpty { return .zero }
            current = parent
        }
        return rect.size
    }
}
