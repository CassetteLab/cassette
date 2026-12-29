// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import SwiftUI

/// Identity of the mini-player window, shared by everything that opens, closes or looks for it.
@MainActor
enum MiniPlayerWindow {
    static let id = "mini-player"

    /// Asked of AppKit rather than tracked in state: the window can also be opened from the Window
    /// menu, which tells nobody.
    static var isVisible: Bool {
        NSApp.windows.contains { $0.identifier?.rawValue == id && $0.isVisible }
    }
}

struct MiniPlayerWindowView: View {
    @Environment(\.dismissWindow) private var dismissWindow

    @Environment(\.appContainer) private var container
    @State private var isScrubbing = false
    @State private var localScrubPosition: Double = 0
    @State private var artworkIsHovered = false
    @State private var windowIsHovered = false

    private var playerState: PlayerState? { container?.playerState }
    private var currentTrack: DisplayableSong? { playerState?.currentTrack }
    private var isPlaying: Bool { playerState?.playbackState == .playing }
    private var isLoading: Bool { playerState?.playbackState == .loading }
    private var noTrack: Bool { currentTrack == nil }

    var body: some View {
        ZStack {
            MiniPlayerWindowConfigurator()
                .frame(width: 0, height: 0)

            
            HStack(spacing: 10) {
                artwork
                VStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentTrack?.title ?? "No track playing")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(noTrack ? .secondary : .primary)
                        Text(artistLine)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        
                        scrubber
                    }
                }
                

                Spacer(minLength: 0)

                controls
            }

                

            .padding(.top, 4)
            .padding(.horizontal, 14)
            .padding(.bottom, 4)
        }
        .frame(width: 320, height: 78)
        .background {
            if #available(macOS 26.0, *) {
                RoundedRectangle(cornerRadius: 28)
                    .fill(.clear)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))
            } else {
                RoundedRectangle(cornerRadius: 28)
                    .fill(.ultraThinMaterial)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay(alignment: .topTrailing) { closeButton }
        .onHover { windowIsHovered = $0 }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Subviews

    /// The window hides its traffic lights, so this is its only visible way out. It fades in while
    /// the pointer is over the player and stays in the accessibility tree the rest of the time.
    private var closeButton: some View {
        Button {
            dismissWindow(id: MiniPlayerWindow.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(.quaternary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close")
        .padding(.top, 8)
        .padding(.trailing, 12)
        .opacity(windowIsHovered ? 1 : 0)
        .animation(.easeInOut(duration: 0.15), value: windowIsHovered)
    }

    private var artwork: some View {
        ZStack {
            if let track = currentTrack {
                CoverArtView(id: track.coverArtId ?? track.id, size: 44)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
            }

            if artworkIsHovered {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 44, height: 44)
                Image(systemName: "pip.exit")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: artworkIsHovered)
        .onTapGesture {
            NotificationCenter.default.post(name: .cassetteOpenFullPlayer, object: nil)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                dismissWindow(id: MiniPlayerWindow.id)
            }
        }
        .onHover { hovering in
            artworkIsHovered = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button {
                Task { try? await container?.playerService.skipToPrevious() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(noTrack ? .quaternary : .primary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)

            playPauseButton

            Button {
                Task { try? await container?.playerService.skipToNext() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(noTrack ? .quaternary : .primary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)
        }
    }

    @ViewBuilder
    private var playPauseButton: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(width: 24, height: 24)
        } else {
            Button {
                Task {
                    if isPlaying {
                        await container?.playerService.pause()
                    } else {
                        await container?.playerService.resume()
                    }
                }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(noTrack ? .secondary : .primary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(noTrack)
        }
    }

    private var scrubber: some View {
        ProgressSlider(
            value: Binding(
                get: { isScrubbing ? localScrubPosition : (playerState?.position ?? 0) },
                set: { localScrubPosition = $0 }
            ),
            total: max(1, playerState?.duration ?? 1),
            onEditingChanged: { editing in
                if editing { localScrubPosition = playerState?.position ?? 0 }
                isScrubbing = editing
                if !editing {
                    let pos = localScrubPosition
                    Task { await container?.playerService.seek(to: pos) }
                }
            },
            trackColor: .primary.opacity(0.15),
            fillColor: .primary,
            height: 8,
            trackHeight: 2
        )
        .disabled(noTrack)
        .accessibilityHidden(true)
    }

    // MARK: - Helpers

    private var artistLine: String {
        let parts = [currentTrack?.artist, currentTrack?.albumName].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " — ")
    }
}
#endif
