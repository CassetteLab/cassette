// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AppKit
import SwiftSonic

/// Adds playback controls to the Dock icon's context menu, which SwiftUI has no API for.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the app has launched. Until then the Dock shows its standard menu only.
    var container: AppContainer?

    /// AppKit asks for the menu on every right-click, so it always reflects the current state.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let state = container?.playerState else { return nil }
        let hasTrack = state.currentTrack != nil
        guard hasTrack || state.isLiveStream else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false

        if let title = state.currentTrack?.title ?? state.currentRadio?.name {
            let nowPlaying = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            nowPlaying.isEnabled = false
            menu.addItem(nowPlaying)
        }
        if let artist = state.currentTrack?.artist {
            let subtitle = NSMenuItem(title: artist, action: nil, keyEquivalent: "")
            subtitle.isEnabled = false
            menu.addItem(subtitle)
        }
        menu.addItem(.separator())

        let isPlaying = state.playbackState == .playing
        add(isPlaying ? String(localized: "Pause") : String(localized: "Play"), #selector(togglePlayPause), to: menu)
        add(String(localized: "Next Track"), #selector(skipToNext), to: menu, enabled: hasTrack)
        add(String(localized: "Previous Track"), #selector(skipToPrevious), to: menu, enabled: hasTrack)
        menu.addItem(.separator())
        add(String(localized: "Shuffle"), #selector(toggleShuffle), to: menu, enabled: hasTrack && state.canToggleShuffle, isOn: state.isShuffled)
        add(String(localized: "Repeat"), #selector(cycleRepeat), to: menu, enabled: hasTrack, isOn: state.repeatMode != .off)
        return menu
    }

    private func add(_ title: String, _ action: Selector, to menu: NSMenu, enabled: Bool = true, isOn: Bool = false) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        item.state = isOn ? .on : .off
        menu.addItem(item)
    }

    @objc private func togglePlayPause() {
        perform { await $0.togglePlayPause() }
    }

    @objc private func skipToNext() {
        perform { try? await $0.skipToNext() }
    }

    @objc private func skipToPrevious() {
        perform { try? await $0.skipToPrevious() }
    }

    @objc private func toggleShuffle() {
        perform { await $0.toggleShuffle() }
    }

    @objc private func cycleRepeat() {
        guard let mode = container?.playerState.repeatMode else { return }
        perform { await $0.setRepeatMode(mode.next) }
    }

    /// Talks to the service directly: the window that handles the menu bar's notifications may be closed.
    private func perform(_ action: @escaping (any PlayerServiceProtocol) async -> Void) {
        guard let player = container?.playerService else { return }
        Task { await action(player) }
    }
}
#endif
