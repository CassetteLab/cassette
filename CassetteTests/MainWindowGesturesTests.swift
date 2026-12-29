// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AppKit
import Testing
@testable import Cassette

@Suite("Main window gestures")
@MainActor
struct MainWindowGesturesTests {

    private func isBack(canSwipe: Bool = true, _ moves: [(CGFloat, CGFloat)]) -> Bool {
        var tracker = BackSwipeTracker()
        tracker.begin(canSwipe: canSwipe)
        for (x, y) in moves { tracker.move(deltaX: x, deltaY: y) }
        return tracker.end()
    }

    @Test("a long swipe to the right goes back")
    func swipeRight() {
        #expect(isBack([(40, 2), (40, -3)]))
    }

    @Test("short, leftward and diagonal scrolls do not go back")
    func otherScrolls() {
        #expect(!isBack([(30, 0)]))
        #expect(!isBack([(-90, 0)]))
        #expect(!isBack([(80, 60)]))
        #expect(!isBack(canSwipe: false, [(200, 0)]))
    }

    @Test("a gesture does not leak into the next one")
    func reset() {
        var tracker = BackSwipeTracker()
        tracker.begin(canSwipe: true)
        tracker.move(deltaX: 100, deltaY: 0)
        let first = tracker.end()
        let second = tracker.end()
        #expect(first)
        #expect(!second)
    }

    @Test("only content wider than its scroll view scrolls sideways")
    func horizontalContent() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let row = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        row.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 100))
        let list = NSScrollView(frame: NSRect(x: 0, y: 100, width: 400, height: 100))
        list.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 900))
        root.addSubview(row)
        root.addSubview(list)
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = root

        #expect(MainWindowGestures.scrollsHorizontally(in: root, at: NSPoint(x: 50, y: 50)))
        #expect(!MainWindowGestures.scrollsHorizontally(in: root, at: NSPoint(x: 50, y: 150)))
    }
}
#endif
