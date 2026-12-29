// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import SwiftUI
import AppKit
import OSLog
import UniformTypeIdentifiers

private enum RightPanel { case lyrics, queue }

struct FullPlayerExpandedView: View {
    @Binding var isPresented: Bool

    @Environment(\.appContainer) private var container
    @Environment(DominantColorExtractor.self) private var colorExtractor
    @Environment(ArtworkImageCache.self) private var artworkCache
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme

    @State private var isScrubbing = false
    @State private var localScrubPosition: Double = 0
    @State private var artworkImage: PlatformImage? = nil
    @State private var isFavorite = false
    @State private var selectedPanel: RightPanel = {
        UserDefaults.standard.bool(forKey: "cassette.fullPlayerLastPanel") ? .lyrics : .queue
    }()
    @State private var lyricsViewModel: LyricsViewModel?
    @State private var isMuted = false
    @State private var volumeBeforeMute: Double = 0.7
    @State private var showVolumeSlider = false
    @State private var showAddToPlaylist = false
    @State private var draggedQueueIndex: Int?
    @State private var dropTargetGap: Int?
    @AppStorage("cassette.lastVolume") private var localVolume: Double = 0.7

    private var playerState: PlayerState? { container?.playerState }
    private var currentTrack: DisplayableSong? { playerState?.currentTrack }
    private var isPlaying: Bool { playerState?.playbackState == .playing }
    private var isLoading: Bool { playerState?.playbackState == .loading }
    private var isLiveStream: Bool { playerState?.isLiveStream == true }
    private var noTrack: Bool { currentTrack == nil }
    private var queue: [DisplayableSong] { playerState?.queue ?? [] }
    private var currentIndex: Int { playerState?.currentIndex ?? 0 }
    private var isOnline: Bool { container?.serverState.isOnline == true }

    private var dominantColor: Color {
        colorExtractor.dominantColor(for: currentTrack?.coverArtId, image: artworkImage)
    }

    /// Contrast-correct accent for the player chrome (active toggles, playing indicator, queue insertion line).
    /// The rendered background is ALWAYS dark — `generatePalette` caps brightness and the view forces a dark
    /// colorScheme — so the accent must be measured against THAT dark background, not the raw cover. Measuring
    /// against the raw cover made a light cover resolve to the dark accent variant, which then vanished on the
    /// dark mesh (the "black/color mix" break). Same `ColorContrastUtils` source as iOS; only the background
    /// argument is corrected, so the accent stays legible on light and dark covers alike.
    private var playerAccent: Color {
        CassetteColors.accentForeground(on: generatePalette(from: dominantColor).dark)
    }

    private var volumeIconName: String {
        if localVolume == 0 || isMuted { return "speaker.slash.fill" }
        if localVolume < 0.33 { return "speaker.fill" }
        if localVolume < 0.66 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    var body: some View {
        ZStack {
            meshGradientBackground
                .ignoresSafeArea()

            GeometryReader { geo in
                // The reader starts below the hidden title bar. Put the drag region above it.
                let titleBarHeight = geo.safeAreaInsets.top
                Color.clear
                    .frame(height: titleBarHeight)
                    .contentShape(.interaction, Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents()
                    .offset(y: -titleBarHeight)
            }

            GeometryReader { geo in
                contentLayout(geo)
            }
        }
        // Cross-fade the dominant-color-derived chrome (mesh background + accent) when the track changes,
        // like Apple Music. Scoped to dominantColor so it never animates the mesh's per-frame wave motion.
        // Separable from the contrast fix — drop this one modifier if the transition isn't wanted.
        .animation(.easeInOut(duration: 0.5), value: dominantColor)
        .overlay(alignment: .topLeading) {
            topLeadingButtons
        }
        .task(id: currentTrack?.id) {
            colorExtractor.invalidate(for: currentTrack?.coverArtId)
            artworkImage = nil
            artworkImage = await artworkCache.load(coverArtId: currentTrack?.coverArtId, tier: .hero)
            await refreshFavorite()
        }
        .task(id: currentTrack?.id) {
            guard let track = currentTrack,
                  let serverId = container?.serverState.activeServer?.id,
                  let lyricsService = container?.lyricsService,
                  let pService = container?.playerService,
                  let pState = playerState else {
                lyricsViewModel = nil
                return
            }
            let newVM = LyricsViewModel(
                songId: track.id,
                serverId: serverId,
                lyricsService: lyricsService,
                playerService: pService,
                playerState: pState
            )
            lyricsViewModel = newVM
            await newVM.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cassetteFavoriteDidChange)) { _ in
            Task { await refreshFavorite() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cassetteOpenFullPlayerLyrics)) { _ in
            selectedPanel = .lyrics
        }
        .onChange(of: selectedPanel) { _, newPanel in
            UserDefaults.standard.set(newPanel == .lyrics, forKey: "cassette.fullPlayerLastPanel")
        }
        .onAppear {
            let remembered = UserDefaults.standard.bool(forKey: "cassette.fullPlayerLastPanel")
            selectedPanel = remembered ? .lyrics : .queue
        }
        .environment(\.colorScheme, .dark)
        .environment(\.cassettePlayingAccent, playerAccent)
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = currentTrack {
                AddToPlaylistSheet(song: track)
                    .environment(artworkCache)
            }
        }
    }

    // MARK: - Layout

    @ViewBuilder
    private func contentLayout(_ geo: GeometryProxy) -> some View {
        if geo.size.width >= 900 {
            wideLayout(geo)
        } else {
            narrowLayout(geo)
        }
    }

    private var topLeadingButtons: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.3)) { isPresented = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close")

                Button {
                    if MiniPlayerWindow.isVisible {
                        dismissWindow(id: MiniPlayerWindow.id)
                    } else {
                        withAnimation(.easeInOut(duration: 0.3)) { isPresented = false }
                        openWindow(id: MiniPlayerWindow.id)
                    }
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 14, weight: .semibold))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Mini Player")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                if #available(macOS 26.0, *) {
                    Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .clipShape(Capsule())

            HStack(spacing: 8) {
                AirPlayButton()
                    .frame(width: 20, height: 20)

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        showVolumeSlider.toggle()
                    }
                } label: {
                    Image(systemName: volumeIconName)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showVolumeSlider {
                    Slider(value: Binding(
                        get: { localVolume },
                        set: { newVal in
                            localVolume = newVal
                            isMuted = newVal == 0
                            Task { await container?.playerService.setVolume(Float(newVal)) }
                        }
                    ), in: 0...1)
                    .frame(width: 80)
                    .tint(.white)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                if #available(macOS 26.0, *) {
                    Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .clipShape(Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.top, -38)
    }

    private func wideLayout(_ geo: GeometryProxy) -> some View {
        HStack(spacing: 0) {
            playerColumn(
                artworkSize: artworkSize(for: geo, isWide: true),
                maxWidth: geo.size.width >= 1200 ? 480 : 380
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            .padding(.bottom, 40)

            Divider()
                .opacity(0.3)

            rightPanelColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func artworkSize(for geo: GeometryProxy, isWide: Bool) -> CGFloat {
        if isWide {
            let available = geo.size.height - 80
            let cap: CGFloat = geo.size.width >= 1200 ? 360 : 300
            return max(160, min(cap, available - 244))
        } else {
            return max(100, min(260, geo.size.height * 0.55 - 220))
        }
    }

    private func narrowLayout(_ geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            playerColumn(artworkSize: artworkSize(for: geo, isWide: false))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(40)
                .frame(height: geo.size.height * 0.55)

            rightPanelColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Mesh Gradient Background

    private struct ColorPalette {
        let dark: Color
        let mid: Color
        let bright: Color
    }

    private func generatePalette(from base: Color) -> ColorPalette {
        guard base != .clear else {
            return ColorPalette(dark: Color(white: 0.10), mid: Color(white: 0.22), bright: Color(white: 0.38))
        }
        guard let nsBase = NSColor(base).usingColorSpace(.sRGB) else {
            return ColorPalette(dark: base.opacity(0.3), mid: base.opacity(0.6), bright: base.opacity(0.9))
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        nsBase.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let sat = Double(s) * 0.7
        return ColorPalette(
            dark:   Color(hue: Double(h), saturation: sat, brightness: min(max(Double(b) * 0.25, 0.15), 0.20)),
            mid:    Color(hue: Double(h), saturation: sat, brightness: min(max(Double(b) * 0.50, 0.30), 0.35)),
            bright: Color(hue: Double(h), saturation: sat, brightness: min(max(Double(b) * 0.85, 0.50), 0.50))
        )
    }

    private var meshGradientBackground: some View {
        let palette = generatePalette(from: dominantColor)

        return TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 12.0) / 12.0)
            let wave  = sin(t * .pi * 2)
            let wave2 = sin(t * .pi * 2 + 1.0)

            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    SIMD2<Float>(0.0, 0.0),
                    SIMD2<Float>(0.5 + wave  * 0.05, 0.0),
                    SIMD2<Float>(1.0, 0.0),

                    SIMD2<Float>(0.0, 0.5 + wave2 * 0.04),
                    SIMD2<Float>(0.5, 0.5),
                    SIMD2<Float>(1.0, 0.5 - wave2 * 0.04),

                    SIMD2<Float>(0.0, 1.0),
                    SIMD2<Float>(0.5 - wave  * 0.05, 1.0),
                    SIMD2<Float>(1.0, 1.0)
                ],
                colors: [
                    palette.dark,   palette.mid,    palette.dark,
                    palette.mid,    palette.bright, palette.mid,
                    palette.dark,   palette.mid,    palette.dark
                ]
            )
        }
    }

    // MARK: - Player Column

    private func playerColumn(artworkSize: CGFloat = 300, maxWidth: CGFloat = 380) -> some View {
        VStack(spacing: 0) {
            Spacer()

            artworkView(size: artworkSize)
                .padding(.bottom, 28)

            trackInfo
                .padding(.bottom, 20)

            if isLiveStream {
                liveBadge
                    .padding(.bottom, 20)
            } else {
                scrubber
                    .padding(.bottom, 24)
            }

            playbackControls
                .padding(.bottom, 20)

            Spacer()
        }
        .frame(maxWidth: maxWidth)
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func artworkView(size: CGFloat = 300) -> some View {
        let shadowColor = dominantColor == .clear ? Color.black : dominantColor
        ZStack {
            if let track = currentTrack {
                CoverArtView(id: track.coverArtId ?? track.id, size: Int(size), tier: .hero)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 72))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .shadow(color: shadowColor.opacity(0.4), radius: 32, y: 12)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.smooth(duration: 0.3)) { selectedPanel = .lyrics }
        }
    }

    private var trackInfo: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(currentTrack?.title ?? "")
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(1)
                    .foregroundStyle(noTrack ? .secondary : .primary)

                HStack(spacing: 6) {
                    if let artist = currentTrack?.artist {
                        Text(artist)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        if let album = currentTrack?.albumName {
                            Text("·")
                                .foregroundStyle(.secondary)
                            Text(album)
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .lineLimit(1)

                if let format = currentTrack?.audioFormat {
                    HStack(spacing: 6) {
                        AudioFormatBadge(format: format, color: .white.opacity(0.7))
                        Text(format)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 14) {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .foregroundStyle(isFavorite ? .white : .white.opacity(0.55))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(noTrack)

                trackOptionsMenu
            }
        }
        .frame(maxWidth: 340)
    }

    private var trackOptionsMenu: some View {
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
            Button("Add to Playlist…") { showAddToPlaylist = true }
                .disabled(!isOnline)
            if let track = currentTrack {
                Divider()
                SongShareButton(song: track, showsIcon: false)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.8))
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .foregroundStyle(Color.white.opacity(0.8))
        .tint(Color.white)
        .fixedSize()
        .frame(width: 18, height: 18)
        .disabled(noTrack)
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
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
                trackColor: .white.opacity(0.15),
                fillColor: .white
            )
            .disabled(noTrack)

            HStack {
                Text(timeString(isScrubbing ? localScrubPosition : (playerState?.position ?? 0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(timeString(playerState?.duration ?? 0))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 340)
    }

    private var liveBadge: some View {
        Text("LIVE")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.red)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.red.opacity(0.15), in: Capsule())
    }

    private var playbackControls: some View {
        HStack(spacing: 32) {
            Button {
                Task { await container?.playerService.toggleShuffle() }
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(playerState?.isShuffled == true ? playerAccent : Color.white.opacity(0.5))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack || playerState?.canToggleShuffle == false)
            .opacity(playerState?.canToggleShuffle == false ? 0.4 : 1)

            Button {
                Task { try? await container?.playerService.skipToPrevious() }
            } label: {
                Image(systemName: "backward.fill")
                    .foregroundStyle(noTrack ? .quaternary : .primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)

            expandedPlayPauseButton

            Button {
                Task { try? await container?.playerService.skipToNext() }
            } label: {
                Image(systemName: "forward.fill")
                    .foregroundStyle(noTrack ? .quaternary : .primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)

            Button {
                Task {
                    if let mode = playerState?.repeatMode {
                        await container?.playerService.setRepeatMode(mode.next)
                    }
                }
            } label: {
                Image(systemName: playerState?.repeatMode.systemImage ?? "repeat")
                    .foregroundStyle(playerState?.repeatMode != .off ? playerAccent : Color.white.opacity(0.5))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(noTrack)
        }
        .font(.title2)
    }

    @ViewBuilder
    private var expandedPlayPauseButton: some View {
        if isLoading {
            ProgressView()
                .frame(width: 52, height: 52)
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
                    .font(.system(size: 38))
                    .foregroundStyle(noTrack ? .secondary : .primary)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(noTrack)
        }
    }

    // MARK: - Right Panel

    private var rightPanelColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text(selectedPanel == .lyrics ? "Lyrics" : "Up Next")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if selectedPanel == .queue, let ps = playerState {
                    let isAutoExtend = ps.isAutoExtendEnabled
                    Button {
                        Task { await container?.playerService.setAutoExtendEnabled(!isAutoExtend) }
                    } label: {
                        Image(systemName: "infinity")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isAutoExtend ? playerAccent : Color.white.opacity(0.6))
                            .padding(6)
                            .background(isAutoExtend ? CassetteColors.accentBackground : .clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Auto-extend with Smart Shuffle")
                    .accessibilityValue(isAutoExtend ? "Enabled" : "Disabled")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()
                .opacity(0.3)

            Group {
                switch selectedPanel {
                case .lyrics:
                    if let lyricsVM = lyricsViewModel {
                        LyricsView(viewModel: lyricsVM)
                    } else {
                        ContentUnavailableView("No lyrics available", systemImage: "quote.bubble")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .queue:
                    queueContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .opacity(0.3)

            HStack(spacing: 24) {
                Button {
                    withAnimation(.smooth(duration: 0.3)) { selectedPanel = .lyrics }
                } label: {
                    Image(systemName: "quote.bubble")
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(selectedPanel == .lyrics ? CassetteColors.accentBackground : .clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(noTrack || isLiveStream)

                Button {
                    withAnimation(.smooth(duration: 0.3)) { selectedPanel = .queue }
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(selectedPanel == .queue ? CassetteColors.accentBackground : .clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 14))
            .padding(16)

            Color.clear.frame(height: 12)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipped()
    }

    @ViewBuilder
    private var queueContent: some View {
        let upNext = Array(queue.dropFirst(currentIndex + 1))

        if queue.isEmpty {
            ContentUnavailableView("No tracks in queue", systemImage: "list.bullet.indent")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if let current = currentTrack {
                    Section("Now Playing") {
                        ExpandedQueueRow(track: current, isCurrent: true)
                    }
                }

                if !upNext.isEmpty {
                    Section("Up Next") {
                        ForEach(Array(upNext.enumerated()), id: \.offset) { offset, track in
                            let absoluteIndex = currentIndex + 1 + offset
                            ExpandedQueueRow(track: track, isCurrent: false)
                                .contentShape(Rectangle())
                                .overlay(alignment: .top) {
                                    if dropTargetGap == absoluteIndex { queueInsertionLine }
                                }
                                .overlay(alignment: .bottom) {
                                    if offset == upNext.count - 1 && dropTargetGap == absoluteIndex + 1 { queueInsertionLine }
                                }
                                .onTapGesture {
                                    Task { try? await container?.playerService.play(tracks: queue, startIndex: absoluteIndex) }
                                }
                                .onDrag {
                                    // Positional payload — the delegate resolves by position, never song id.
                                    draggedQueueIndex = absoluteIndex
                                    return NSItemProvider(object: "\(absoluteIndex)" as NSString)
                                }
                                .onDrop(of: [UTType.text], delegate: QueueReorderDropDelegate(
                                    targetIndex: absoluteIndex,
                                    draggedIndex: $draggedQueueIndex,
                                    dropTargetGap: $dropTargetGap,
                                    move: { from, toOffset in
                                        Task { await container?.playerService.moveInQueue(fromIndex: from, toIndex: toOffset) }
                                    }
                                ))
                        }
                        .onDelete { indexSet in
                            let absoluteIndices = indexSet.sorted(by: >).map { currentIndex + 1 + $0 }
                            Task {
                                for absoluteIndex in absoluteIndices {
                                    await container?.playerService.removeFromQueue(at: absoluteIndex)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    /// Thin accent line drawn between rows at the current drop gap (drag-reorder feedback).
    private var queueInsertionLine: some View {
        Rectangle()
            .fill(playerAccent)
            .frame(height: 2)
            .padding(.horizontal, 16)
    }

    // MARK: - Helpers

    private func timeString(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func refreshFavorite() async {
        guard let track = currentTrack, let container else {
            isFavorite = false
            return
        }
        isFavorite = container.favoritesService.isFavorite(itemType: .song, itemId: track.id)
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
            Logger.ui.error("FullPlayerExpandedView: toggleFavorite failed — \(error)")
        }
    }
}

// MARK: - Queue Row

private struct ExpandedQueueRow: View {
    let track: DisplayableSong
    let isCurrent: Bool

    @Environment(\.appContainer) private var container
    @Environment(\.cassettePlayingAccent) private var playingAccent

    private var isPlaying: Bool { container?.playerState.playbackState == .playing }

    var body: some View {
        HStack(spacing: 10) {
            CoverArtView(id: track.coverArtId ?? track.id, size: 36)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? playingAccent : .primary)
                    .lineLimit(1)
                if let artist = track.artist {
                    Text(artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Spacer()

            if isCurrent {
                NowPlayingBarsIndicator(isPlaying: isPlaying)
            } else {
                ReorderIndicator()
            }
        }
        .padding(.vertical, 2)
    }
}
#endif
