// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AppKit

/// Decides whether a two-finger scroll was a "swipe back". Holds no reference to AppKit events, so it can be tested.
struct BackSwipeTracker {
    /// Points the fingers must cover before the gesture counts.
    static let threshold: CGFloat = 60

    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var isTracking = false

    /// - Parameter canSwipe: `false` when the gesture already means something else where it starts, such as
    ///   scrolling a row of covers, or when the user turned off swiping between pages.
    mutating func begin(canSwipe: Bool) {
        x = 0
        y = 0
        isTracking = canSwipe
    }

    mutating func move(deltaX: CGFloat, deltaY: CGFloat) {
        guard isTracking else { return }
        x += deltaX
        y += deltaY
    }

    /// Ends the gesture and returns whether it was a swipe back.
    mutating func end() -> Bool {
        defer { begin(canSwipe: false) }
        return isTracking && x > Self.threshold && x > abs(y) * 2
    }
}

/// Mouse and trackpad gestures of the main window that SwiftUI does not provide with a hidden title bar.
@MainActor
final class MainWindowGestures {
    /// Height of the strip that behaves like a title bar.
    private static let titleBarHeight: CGFloat = 52

    weak var window: NSWindow?
    /// The expanded player has its own controls, and nothing to go back to.
    var isFullPlayerVisible = false

    private var monitors: [Any] = []
    private var backSwipe = BackSwipeTracker()

    func install() {
        guard monitors.isEmpty else { return }
        // Mouse software such as Logi Options+ sends its "Back" button as a swipe event.
        add(.swipe) { gestures, event in
            guard event.deltaX > 0 else { return event }
            NotificationCenter.default.post(name: .cassetteNavigateBack, object: nil)
            return nil
        }
        // The two-finger swipe between pages arrives as scrolling. The event is never consumed, so lists still scroll.
        add(.scrollWheel) { gestures, event in
            gestures.trackBackSwipe(event)
            return event
        }
        add(.leftMouseDown) { gestures, event in
            guard event.clickCount == 2, gestures.isOnEmptyTitleBar(event) else { return event }
            return gestures.performTitleBarDoubleClick() ? nil : event
        }
    }

    func uninstall() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    private func add(_ mask: NSEvent.EventTypeMask, handler: @escaping (MainWindowGestures, NSEvent) -> NSEvent?) {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, !self.isFullPlayerVisible, let window = self.window, event.window === window else {
                return event
            }
            return handler(self, event)
        }
        if let monitor { monitors.append(monitor) }
    }

    // MARK: - Swipe back

    private func trackBackSwipe(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        switch event.phase {
        case .began:
            backSwipe.begin(
                canSwipe: NSEvent.isSwipeTrackingFromScrollEventsEnabled && !Self.scrollsHorizontally(under: event)
            )
            backSwipe.move(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        case .changed:
            backSwipe.move(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        case .ended:
            if backSwipe.end() {
                NotificationCenter.default.post(name: .cassetteNavigateBack, object: nil)
            }
        case .cancelled:
            backSwipe.begin(canSwipe: false)
        default:
            break
        }
    }

    /// Whether the content under the pointer scrolls sideways, such as a row of covers.
    private static func scrollsHorizontally(under event: NSEvent) -> Bool {
        guard let content = event.window?.contentView else { return false }
        return scrollsHorizontally(in: content, at: event.locationInWindow)
    }

    /// Looks at every scroll view containing the point rather than at the view AppKit would hit: SwiftUI answers
    /// for its own content, and the scroll view behind it would be missed.
    static func scrollsHorizontally(in root: NSView, at windowPoint: NSPoint) -> Bool {
        guard !root.isHidden else { return false }
        if let scrollView = root as? NSScrollView {
            // `bounds`, not `visibleRect`: AppKit views do not clip by default, so the latter can reach past the edges.
            guard scrollView.bounds.contains(scrollView.convert(windowPoint, from: nil)) else { return false }
            if let document = scrollView.documentView,
               document.frame.width > scrollView.contentView.bounds.width + 1 {
                return true
            }
        }
        return root.subviews.contains { scrollsHorizontally(in: $0, at: windowPoint) }
    }

    // MARK: - Double-click on the title bar

    private func isOnEmptyTitleBar(_ event: NSEvent) -> Bool {
        guard let window, event.locationInWindow.y > window.frame.height - Self.titleBarHeight else { return false }
        // Clicking a toolbar button twice in a row must press it twice, not zoom the window.
        let isOnToolbarItem = window.toolbar?.items.contains { item in
            guard let view = item.view, view.window === window else { return false }
            return view.convert(view.bounds, to: nil).contains(event.locationInWindow)
        } ?? false
        return !isOnToolbarItem
    }

    /// Follows "Double-click a window's title bar to" in System Settings. Returns `false` when it is off.
    private func performTitleBarDoubleClick() -> Bool {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": return false
        case "Minimize": window?.miniaturize(nil)
        default: window?.zoom(nil)
        }
        return true
    }
}
#endif
