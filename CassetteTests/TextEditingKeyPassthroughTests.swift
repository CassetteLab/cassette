// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AppKit
import Testing
@testable import Cassette

/// Space and the arrows reach a focused text editor instead of the Playback menu.
@MainActor
@Suite("Text editing key passthrough")
struct TextEditingKeyPassthroughTests {
    private static let leftArrow: UInt16 = 123
    private static let rightArrow: UInt16 = 124
    private static let space: UInt16 = 49

    /// A window whose first responder is a text view holding "hello", caret at the end.
    private func makeEditingWindow() -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let textView = NSTextView(frame: window.contentView!.bounds)
        textView.string = "hello"
        window.contentView!.addSubview(textView)
        window.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        return (window, textView)
    }

    private func keyDown(_ keyCode: UInt16, _ characters: String,
                         modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: keyCode)!
    }

    private var leftArrowCharacters: String { String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!) }

    @Test("← moves the caret in a focused text editor and never reaches the menu")
    func leftArrowMovesCaret() {
        let (window, textView) = makeEditingWindow()
        defer { window.close() }
        let event = keyDown(Self.leftArrow, leftArrowCharacters,
                            modifiers: [.numericPad, .function], in: window)

        #expect(TextEditingKeyPassthrough.deliverToTextEditor(event))
        #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
    }

    @Test("Space types a space in a focused text editor")
    func spaceTypesSpace() {
        let (window, textView) = makeEditingWindow()
        defer { window.close() }

        #expect(TextEditingKeyPassthrough.deliverToTextEditor(keyDown(Self.space, " ", in: window)))
        #expect(textView.string == "hello ")
    }

    @Test("⌥← is passed through too: it is word movement, not seeking, while editing")
    func optionArrowPassesThrough() {
        let (window, _) = makeEditingWindow()
        defer { window.close() }
        let event = keyDown(Self.leftArrow, leftArrowCharacters,
                            modifiers: [.option, .numericPad, .function], in: window)

        #expect(TextEditingKeyPassthrough.deliverToTextEditor(event))
    }

    @Test("⌘← and other keys are left alone")
    func commandAndOtherKeysUntouched() {
        let (window, textView) = makeEditingWindow()
        defer { window.close() }

        let commandArrow = keyDown(Self.leftArrow, leftArrowCharacters,
                                   modifiers: [.command, .numericPad, .function], in: window)
        #expect(!TextEditingKeyPassthrough.deliverToTextEditor(commandArrow))
        #expect(!TextEditingKeyPassthrough.deliverToTextEditor(keyDown(0, "a", in: window)))
        #expect(textView.string == "hello")
    }

    @Test("Without a text editor in focus, the arrows go to the menu as before")
    func noTextEditorNoPassthrough() {
        let (window, _) = makeEditingWindow()
        defer { window.close() }
        window.makeFirstResponder(nil)
        let event = keyDown(Self.rightArrow, String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!),
                            modifiers: [.numericPad, .function], in: window)

        #expect(!TextEditingKeyPassthrough.deliverToTextEditor(event))
    }
}
#endif
