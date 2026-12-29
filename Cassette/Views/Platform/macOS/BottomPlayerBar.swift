// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import SwiftUI
import AVKit
import OSLog
import SwiftSonic

struct BottomPlayerBar: View {
    @Environment(\.appContainer) private var container
    @Environment(ArtworkImageCache.self) private var artworkImageCache

    @State private var isScrubbing = false
    @State private var localScrubPosition: Double = 0
    @State private var artworkIsHovered = false
    @State private var showQueue = false
    @State private var showAddToPlaylist = false
    @State private var isFavorite = false
    @State private var isDownloadedLocally = false
    @AppStorage("cassette.lastVolume") private var localVolume: Double = 0.7
    @State private var showVolumeSlider = false
    @State private var sliderDismissTask: Task<Void, Never>?
    @State private var barWidth: CGFloat = 800

    var onArtworkTap: (() -> Void)? = nil

    private var playerState: PlayerState? { container?.playerState }
    private var currentTrack: DisplayableSong? { playerState?.currentTrack }
    private var isPlaying: Bool { playerState?.playbackState == .playing }
    private var isLoading: Bool { playerState?.playbackState == .loading }
    private var isLiveStream: Bool { playerState?.isLiveStream == true }
    private var noTrack: Bool { currentTrack == nil }
    private var hasContent: Bool { currentTrack != nil || playerState?.currentRadio != nil }
    private var displayTitle: String {
        if let radio = playerState?.currentRadio { return radio.name }
        return currentTrack?.title ?? "No track playing"
    }
    private var displayCoverArtId: String? {
        if let radio = playerState?.currentRadio { return radio.coverArt ?? radio.id }
        return currentTrack?.coverArtId ?? currentTrack?.id
    }
    private var isCompact: Bool { barWidth < 560 }
    private var isNarrow: Bool { barWidth < 400 }
    private var serverId: UUID? { container?.serverState.activeServer?.id }

    private var artistAlbumLine: String {
        guard !isLiveStream else { return " " }
        let parts = [currentTrack?.artist, currentTrack?.albumName].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " — ")
    }

    var body: some View {
        HStack(spacing: 0) {
            playbackControls
                .padding(.horizontal, 16)

            centerBlock
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)

            if !isCompact {
                secondaryActions
                    .padding(.horizontal, 16)
            }
        }
        .frame(height: 50)
        .background {
            if #available(macOS 26.0, *) {
                Capsule()
                    .fill(.clear)
                    .glassEffect(.regular, in: Capsule())
            } else {
                Capsule()
                    .fill(.ultraThinMaterial)
            }
        }
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.15), radius: 10, y: 2)
        // The glass/material capsule is drawn as a background, which SwiftUI does not hit-test,
        // and the gaps between the controls are empty. Without an explicit shape a click there
        // fell through to whatever scrolled underneath the bar — a song row, which then played.
        // The whole capsule must swallow clicks; the controls inside still get theirs first.
        .contentShape(Capsule())
        .onTapGesture { }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .onChange(of: isCompact) { _, compact in
            if compact && showVolumeSlider {
                withAnimation(.easeInOut(duration: 0.2)) { showVolumeSlider = false }
                sliderDismissTask?.cancel()
                sliderDismissTask = nil
            }
        }
        .task(id: currentTrack?.id) {
            await refreshFavorite()
            await refreshDownloadState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cassetteFavoriteDidChange)) { _ in
            Task { await refreshFavorite() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cassetteToggleQueue)) { _ in
            showQueue.toggle()
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = currentTrack {
                AddToPlaylistSheet(song: track)
                    .environment(artworkImageCache)
            }
        }
    }

    // MARK: - Center Block

    @ViewBuilder
    private var centerBlock: some View {
        VStack(spacing: 3) {
            HStack(alignment: .center, spacing: 10) {
                artworkThumbnail

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(!hasContent ? .secondary : .primary)
                    if isLiveStream {
                        liveIndicator
                    } else {
                        Text(artistAlbumLine)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary.opacity(0.6))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                if !noTrack {
                    ellipsisMenu
                }
            }

            if !isLiveStream {
                thinScrubber
            }
        }
    }

    // MARK: - Artwork

    @ViewBuilder
    private var artworkThumbnail: some View {
        Group {
            if hasContent {
                CoverArtView(id: displayCoverArtId ?? "", size: 32)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .scaleEffect(artworkIsHovered ? 1.05 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: artworkIsHovered)
        .onHover { hovering in
            artworkIsHovered = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onTapGesture { onArtworkTap?() }
    }

    // MARK: - Scrubber

    private var thinScrubber: some View {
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
            trackColor: .primary.opacity(0.12),
            fillColor: .primary,
            height: 8,
            trackHeight: 2
        )
        .disabled(noTrack)
        .accessibilityHidden(true)
    }

    private var liveIndicator: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.red).frame(width: 5, height: 5)
            Text("LIVE")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.red)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    // MARK: - Ellipsis Menu

    private var ellipsisMenu: some View {
        Menu {
            Button("Go to Album") {
                if let t = currentTrack { postNavigateToAlbum(track: t) }
            }
            .disabled(currentTrack?.albumId == nil)
            GoToArtistMenuItem(song: currentTrack, showsIcon: false) {
                if let t = currentTrack { postNavigateToArtist(track: t) }
            }
            .disabled(currentTrack?.artistId == nil)
            Divider()
            Button("Add to Playlist…") {
                showAddToPlaylist = true
            }
            .disabled(noTrack || container?.serverState.isOnline != true)
            if let track = currentTrack {
                Divider()
                SongShareButton(song: track, showsIcon: false)
            }
            Divider()
            Button(isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                Task { await toggleFavorite() }
            }
            .disabled(noTrack || container?.serverState.isOnline != true)
            Divider()
            // TODO(v1.9): Download requires Song type from library — only remove is available in mini bar
            Button(isDownloadedLocally ? "Remove Download" : "Download") {
                Task { await toggleDownload() }
            }
            .disabled(noTrack || !isDownloadedLocally)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 18, height: 18)
        .disabled(noTrack)
    }

    // MARK: - Playback Controls

    private var playbackControls: some View {
        HStack(spacing: 8) {
            if !isNarrow {
                Button {
                    Task { await container?.playerService.toggleShuffle() }
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 12))
                        .foregroundStyle(playerState?.isShuffled == true ? Color.cassetteAccent : .secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(noTrack || playerState?.canToggleShuffle == false)
                .opacity(playerState?.canToggleShuffle == false ? 0.4 : 1)
            }

            Button {
                Task { try? await container?.playerService.skipToPrevious() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(!hasContent ? .quaternary : .primary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasContent)

            playPauseButton

            Button {
                Task { try? await container?.playerService.skipToNext() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(!hasContent ? .quaternary : .primary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasContent)

            if !isNarrow {
                Button {
                    Task {
                        if let mode = playerState?.repeatMode {
                            await container?.playerService.setRepeatMode(mode.next)
                        }
                    }
                } label: {
                    Image(systemName: playerState?.repeatMode.systemImage ?? "repeat")
                        .font(.system(size: 12))
                        .foregroundStyle(playerState?.repeatMode != .off ? Color.cassetteAccent : .secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(noTrack)
            }
        }
    }

    @ViewBuilder
    private var playPauseButton: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(width: 26, height: 26)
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
                    .font(.system(size: 18))
                    .foregroundStyle(!hasContent ? .secondary : .primary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(!hasContent)
        }
    }

    // MARK: - Volume Slider

    private var volumeSliderPanel: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)

            Slider(
                value: Binding(
                    get: { localVolume },
                    set: { newValue in
                        localVolume = newValue
                        Task { await container?.playerService.setVolume(Float(newValue)) }
                        scheduleSliderDismiss()
                    }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .tint(.secondary)
            .frame(minWidth: 80)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
        }
    }

    private var volumeIcon: String {
        if localVolume == 0 { return "speaker.slash.fill" }
        if localVolume < 0.33 { return "speaker.fill" }
        if localVolume < 0.66 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    // MARK: - Secondary Actions

    private var secondaryActions: some View {
        HStack(spacing: 8) {
            // Swap between icons and volume slider; volume button stays anchored on the right.
            ZStack {
                secondaryIconsGroup
                    .opacity(showVolumeSlider ? 0 : 1)
                    .allowsHitTesting(!showVolumeSlider)
                volumeSliderPanel
                    .opacity(showVolumeSlider ? 1 : 0)
                    .allowsHitTesting(showVolumeSlider)
            }
            .animation(.easeInOut(duration: 0.2), value: showVolumeSlider)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showVolumeSlider.toggle()
                }
                if showVolumeSlider {
                    scheduleSliderDismiss()
                } else {
                    sliderDismissTask?.cancel()
                    sliderDismissTask = nil
                }
            } label: {
                Image(systemName: volumeIcon)
                    .font(.system(size: 12))
                    .foregroundStyle(showVolumeSlider ? Color.cassetteAccent : .primary.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var secondaryIconsGroup: some View {
        HStack(spacing: 12) {
            // Favouriting what is playing was two clicks into the … menu; ⌘L and this star are
            // the same action, reachable without aiming.
            Button {
                Task { await toggleFavorite() }
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 12))
                    .foregroundStyle(isFavorite ? Color.cassetteAccent : .primary.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack || container?.serverState.isOnline != true)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")

            Button {
                UserDefaults.standard.set(true, forKey: "cassette.fullPlayerLastPanel")
                NotificationCenter.default.post(name: .cassetteOpenFullPlayerLyrics, object: nil)
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.8))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)

            Button {
                showQueue.toggle()
            } label: {
                Image(systemName: "list.bullet.indent")
                    .font(.system(size: 12))
                    .foregroundStyle(showQueue ? Color.cassetteAccent : .primary.opacity(0.8))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQueue, arrowEdge: .top) {
                QueueView()
                    .frame(width: 400, height: 600)
            }

            AirPlayButton()
                .frame(width: 20, height: 20)
        }
    }

    // MARK: - Helpers

    private func refreshFavorite() async {
        guard let track = currentTrack, let container else {
            isFavorite = false
            return
        }
        isFavorite = container.favoritesService.isFavorite(itemType: .song, itemId: track.id)
    }

    private func refreshDownloadState() async {
        guard let track = currentTrack, let container, let sid = serverId else {
            isDownloadedLocally = false
            return
        }
        isDownloadedLocally = await container.downloadService.isDownloaded(songId: track.id, serverId: sid)
    }

    private func toggleFavorite() async {
        guard let track = currentTrack, let container else { return }
        do {
            if isFavorite {
                try await container.favoritesService.unstar(itemType: .song, itemId: track.id)
            } else {
                try await container.favoritesService.star(itemType: .song, itemId: track.id)
            }
            isFavorite.toggle()
        } catch {
            Logger.ui.error("BottomPlayerBar: toggleFavorite failed — \(error)")
        }
    }

    private func toggleDownload() async {
        guard let track = currentTrack, let container, let sid = serverId else { return }
        if isDownloadedLocally {
            try? await container.downloadService.remove(songId: track.id, serverId: sid)
            isDownloadedLocally = false
        }
    }

    private func scheduleSliderDismiss() {
        sliderDismissTask?.cancel()
        sliderDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showVolumeSlider = false
            }
        }
    }
}

struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(NSColor.controlAccentColor, for: .active)
        picker.setRoutePickerButtonColor(NSColor.secondaryLabelColor, for: .normal)
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        nsView.setRoutePickerButtonColor(NSColor.controlAccentColor, for: .active)
        nsView.setRoutePickerButtonColor(NSColor.secondaryLabelColor, for: .normal)
    }
}
#endif
