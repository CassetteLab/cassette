// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AppKit

/// Keeps Space, ← and → working as text keys while text is being edited.
///
/// The Playback menu binds ← / → (next / previous track), ⌥← / ⌥→ (seek) and Space (play /
/// pause) without ⌘. AppKit offers every key-down to the menu's key equivalents before the
/// focused view sees it, and a text field does not claim plain arrows as key equivalents. So
/// while renaming a playlist, typing in Search or in a Settings field, ← skipped to the
/// previous song instead of moving the caret.
///
/// A local event monitor sees the key before the menu does. When the key window's first
/// responder is a text editor (the field editor behind every text field, or a text view), the
/// monitor hands the key straight to it and consumes the event, so the menu never fires.
/// Anywhere else the key goes its usual way and the menu shortcuts work as before.
enum TextEditingKeyPassthrough {
    /// App-wide and installed once: the menu it guards against is app-wide too.
    private static var monitor: Any?

    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Local monitors run on the main thread, inside event dispatch; the event never
            // leaves it, so handing it into the main-actor closure is safe.
            nonisolated(unsafe) let mainThreadEvent = event
            let consumed = MainActor.assumeIsolated { deliverToTextEditor(mainThreadEvent) }
            return consumed ? nil : event
        }
    }

    /// kVK_Space, kVK_LeftArrow, kVK_RightArrow: the keys the Playback menu binds without ⌘.
    static let menuBoundTextKeys: Set<UInt16> = [49, 123, 124]

    /// Sends `event` to the text editor that has focus in its window, if it is one of the
    /// menu-bound text keys. Returns whether it did, i.e. whether the event is consumed.
    @MainActor
    static func deliverToTextEditor(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, menuBoundTextKeys.contains(event.keyCode) else { return false }
        // ⇧ and ⌥ are text editing (select, move by word, non-breaking space); ⌘ and ⌃ are
        // commands and system shortcuts, so those still go their usual way.
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard modifiers.isSubset(of: [.shift, .option]) else { return false }
        // The field editor behind every text field is an NSTextView, an NSText subclass.
        guard let editor = event.window?.firstResponder as? NSText else { return false }
        editor.keyDown(with: event)
        return true
    }
}
#endif
