// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import SwiftUI
import SwiftData
import SwiftSonic

struct RootViewMacOS: View {
    @Environment(\.appContainer) private var container
    @Query(sort: \PinnedItem.sortOrder) private var pinnedItems: [PinnedItem]
    // Local mutable copy for native sidebar drag-to-reorder; synced from @Query on count changes.
    @State private var localPinnedItems: [PinnedItem] = []
    @State private var selection: SidebarDestination? = .section(.home)
    @State private var searchQuery: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isShowingFullPlayer = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var navigationPath = NavigationPath()

    var body: some View {
        commandHandlers(mainContent)
            .background {
                SpacebarPlayPauseMonitorView()
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
    }

    private var mainContent: some View {
        ZStack {
            MainWindowConfigurator(isFullPlayerVisible: isShowingFullPlayer)
                .frame(width: 0, height: 0)

            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarContent
            } detail: {
                detailContent
            }
            .navigationSplitViewStyle(.balanced)
            .overlay(alignment: .bottom) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.6), location: 0.5),
                        .init(color: Color(nsColor: .windowBackgroundColor), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 80)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                BottomPlayerBar(onArtworkTap: { withAnimation { isShowingFullPlayer = true } })
                    .frame(maxWidth: 600)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
            .searchable(text: $searchQuery, placement: .sidebar)
            .searchFocused($isSearchFocused)
            // Move the native split view and its cursor regions out of the window together.
            .visualEffect { content, geometry in
                content.offset(x: isShowingFullPlayer ? -geometry.size.width : 0)
            }
            .animation(nil, value: isShowingFullPlayer)
            .accessibilityHidden(isShowingFullPlayer)

            if isShowingFullPlayer {
                FullPlayerExpandedView(isPresented: $isShowingFullPlayer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .zIndex(1)
                    .toolbar(.hidden, for: .windowToolbar)
            }
        }
        .frame(minWidth: 1100, minHeight: 500)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onAppear { TextEditingKeyPassthrough.installIfNeeded() }
        .onChange(of: isShowingFullPlayer) { _, expanded in
            if expanded { isSearchFocused = false }
        }
        .onChange(of: selection) { _, _ in
            if isShowingFullPlayer { withAnimation { isShowingFullPlayer = false } }
        }
    }

    /// Split out of `body`: with every command handler inline, the chain grew past what the
    /// type checker will solve in reasonable time.
    private func commandHandlers(_ content: some View) -> some View {
        navigationCommandHandlers(playbackCommandHandlers(content))
    }

    private func playbackCommandHandlers(_ content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .cassetteTogglePlayPause)) { _ in
                Task { await handleTogglePlayPause() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteSkipNext)) { _ in
                Task { try? await container?.playerService.skipToNext() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteSkipPrevious)) { _ in
                Task { try? await container?.playerService.skipToPrevious() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteSeekBackward)) { _ in
                Task { await seekRelative(-Self.seekStep) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteSeekForward)) { _ in
                Task { await seekRelative(Self.seekStep) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteFocusSearch)) { _ in
                isSearchFocused = !isShowingFullPlayer
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteToggleShuffle)) { _ in
                Task { await container?.playerService.toggleShuffle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteToggleFavorite)) { _ in
                Task { await toggleCurrentTrackFavorite() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteToggleRepeat)) { _ in
                Task { await handleToggleRepeat() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteOpenFullPlayer)) { _ in
                withAnimation { isShowingFullPlayer = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteOpenFullPlayerLyrics)) { _ in
                withAnimation { isShowingFullPlayer = true }
            }
    }

    private func navigationCommandHandlers(_ content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .cassetteSelectAlbums)) { _ in
                selection = .section(.albums)
            }
            // The three navigate-to handlers push onto the stack on screen, whatever the section, the way a row's
            // own Go to Album does. They used to switch to Home in the same update, and the push was lost when
            // the section had a page pushed: the user landed on Home's root instead.
            .onReceive(NotificationCenter.default.publisher(for: .cassetteNavigateToAlbum)) { note in
                guard let id   = note.userInfo?["albumId"]   as? String,
                      let name = note.userInfo?["albumName"]  as? String else { return }
                let coverArtId = note.userInfo?["coverArtId"] as? String
                withAnimation { isShowingFullPlayer = false }
                navigationPath.append(HomeDestination.albumById(id: id, name: name, subtitle: "", coverArtId: coverArtId, hasZoomSource: false))
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteNavigateToArtist)) { note in
                guard let id   = note.userInfo?["artistId"]   as? String,
                      let name = note.userInfo?["artistName"]  as? String else { return }
                let coverArtId = note.userInfo?["coverArtId"] as? String
                withAnimation { isShowingFullPlayer = false }
                navigationPath.append(HomeDestination.artistById(id: id, name: name, coverArtId: coverArtId))
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteNavigateToPlaylist)) { note in
                guard let id   = note.userInfo?["playlistId"] as? String,
                      let name = note.userInfo?["name"]       as? String else { return }
                let coverArtId = note.userInfo?["coverArtId"] as? String
                withAnimation { isShowingFullPlayer = false }
                navigationPath.append(HomeDestination.playlistById(id: id, name: name, coverArtId: coverArtId, hasZoomSource: false))
            }
            .onReceive(NotificationCenter.default.publisher(for: .cassetteNavigateBack)) { _ in
                guard !isShowingFullPlayer, !navigationPath.isEmpty else { return }
                navigationPath.removeLast()
            }
    }

    // MARK: - Playback

    /// How far the Skip Back / Skip Forward menu commands move.
    private static let seekStep: TimeInterval = 10

    /// Relative seek built on the existing absolute `seek(to:)` — the one chokepoint every
    /// seek caller already goes through. It refuses live streams and non-finite targets on
    /// its own but does not clamp, so the bounds are applied here.
    private func seekRelative(_ delta: TimeInterval) async {
        guard let container else { return }
        let state = container.playerState
        guard state.currentTrack != nil, !state.isLiveStream else { return }
        let duration = state.duration
        guard duration > 0 else { return }
        let target = min(max(state.position + delta, 0), duration)
        await container.playerService.seek(to: target)
    }

    /// The Playback menu's ⌘L. Lives here because the root view is always mounted, where the
    /// player surfaces come and go — and it tells them afterwards rather than letting each one
    /// guess when its own copy of the flag went stale.
    private func toggleCurrentTrackFavorite() async {
        guard let container, let track = container.playerState.currentTrack else { return }
        let isFavorite = container.favoritesService.isFavorite(itemType: .song, itemId: track.id)
        do {
            if isFavorite {
                try await container.favoritesService.unstar(itemType: .song, itemId: track.id)
            } else {
                try await container.favoritesService.star(itemType: .song, itemId: track.id)
            }
            NotificationCenter.default.post(name: .cassetteFavoriteDidChange, object: nil)
        } catch {
            container.toastService.showError(String(localized: "Couldn't update favorites. Please try again."))
        }
    }

    private func handleTogglePlayPause() async {
        guard let container else { return }
        if container.playerState.playbackState == .playing {
            await container.playerService.pause()
        } else {
            await container.playerService.resume()
        }
    }

    private func handleToggleRepeat() async {
        guard let container else { return }
        let nextMode = container.playerState.repeatMode.next
        await container.playerService.setRepeatMode(nextMode)
    }

    // MARK: - Sidebar

    @ViewBuilder
    private var sidebarContent: some View {
        List(selection: $selection) {
            Section {
                sidebarRow(.home)
                sidebarRow(.radio)
                sidebarRow(.freshReleases)
                sidebarRow(.wrapped)
            }

            Section("Library") {
                // Renders nothing unless the server exposes more than one library.
                MusicFolderScopePicker()
                sidebarRow(.albums)
                sidebarRow(.artists)
                sidebarRow(.songs)
                sidebarRow(.playlists)
                sidebarRow(.favorites)
                sidebarRow(.downloads)
            }

            if !localPinnedItems.isEmpty {
                Section("Pinned") {
                    ForEach(localPinnedItems) { item in
                        pinnedRow(item)
                            .tag(SidebarDestination.pinned(item.id))
                    }
                    .onMove { source, destination in
                        // Native macOS List reorder; persist through the same PinService path as the iOS
                        // grid (writes sortOrder + saves) so pinned order is one source of truth across platforms.
                        localPinnedItems.move(fromOffsets: source, toOffset: destination)
                        container?.pinService.reorder(items: localPinnedItems)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            userFooter
        }
        .onAppear { localPinnedItems = pinnedItems }
        .onChange(of: pinnedItems.count) { _, _ in localPinnedItems = pinnedItems }
    }

    private func sidebarRow(_ section: SidebarSection) -> some View {
        Label(section.displayLabel, systemImage: section.systemImage)
            .tag(SidebarDestination.section(section))
    }

    @ViewBuilder
    private func pinnedRow(_ item: PinnedItem) -> some View {
        Label {
            Text(item.displayName)
        } icon: {
            if let coverArtId = item.coverArtId {
                CoverArtView(
                    id: coverArtId,
                    size: 22,
                    cornerRadius: 3,
                    placeholderSystemImage: item.itemType == PinnedItemType.album.rawValue
                        ? "square.stack" : "music.note.list"
                )
                .frame(width: 22, height: 22)
            } else {
                Image(systemName: item.itemType == PinnedItemType.album.rawValue
                    ? "square.stack" : "music.note.list"
                )
            }
        }
        .contextMenu {
            Button {
                selection = .pinned(item.id)
            } label: {
                Label("Open", systemImage: "arrow.up.right")
            }

            Divider()

            Button(role: .destructive) {
                if let type = PinnedItemType(rawValue: item.itemType) {
                    container?.pinService.unpin(itemType: type, itemId: item.itemId)
                }
            } label: {
                Label("Unpin", systemImage: "pin.slash")
            }
        }
    }

    @ViewBuilder
    private var userFooter: some View {
        if let server = container?.serverState.activeServer {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "server.rack")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.displayName)
                            .font(.callout)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text(server.username)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailContent: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if !searchQuery.isEmpty {
                    SearchView(searchQuery: $searchQuery, path: $navigationPath)
                } else {
                    detailView(for: selection ?? .section(.home))
                }
            }
            // Apply clearance to the screen inside the stack: navigation destinations do not
            // inherit a scroll margin or safe-area padding placed outside NavigationStack.
            // Safe-area padding keeps Lists full height while letting their last row scroll
            // above the floating player, including lists nested beneath a fixed detail hero.
            .safeAreaPadding(.bottom, CassetteMacOSLayout.playerBarReservedHeight)
            .navigationDestination(for: HomeDestination.self) { destination in
                Group {
                    switch destination {
                    case .album(let album):
                        AlbumDetailMacOS(albumId: album.id, albumName: album.name, coverArtId: album.coverArt)
                    case .artist(let artist):
                        ArtistDetailMacOS(artistId: artist.id, artistName: artist.name, coverArtId: artist.coverArt)
                    case .playlist(let playlist):
                        PlaylistDetailMacOS(playlistId: playlist.id, name: playlist.name, coverArtId: playlist.coverArt)
                    case .downloadedAlbum(let display):
                        AlbumDetailMacOS(albumId: display.albumId, albumName: display.name, coverArtId: display.coverArtId)
                    case .albumById(let id, let name, _, let coverArtId, _):
                        AlbumDetailMacOS(albumId: id, albumName: name, coverArtId: coverArtId)
                    case .playlistById(let id, let name, let coverArtId, _):
                        PlaylistDetailMacOS(playlistId: id, name: name, coverArtId: coverArtId)
                    case .offlineAlbum(let album):
                        AlbumDetailMacOS(albumId: album.albumId, albumName: album.albumName, coverArtId: album.coverArtId)
                    case .offlineArtist(let artist):
                        OfflineArtistAlbumsView(artist: artist)
                    case .artistById(let id, let name, let coverArtId):
                        ArtistDetailMacOS(artistId: id, artistName: name, coverArtId: coverArtId)
                    case .artistBestOf(let id, let name, let coverArtId):
                        ArtistBestOfView(artistId: id, artistName: name, coverArtId: coverArtId)
                    default:
                        EmptyView()
                    }
                }
                .safeAreaPadding(.bottom, CassetteMacOSLayout.playerBarReservedHeight)
            }
        }
    }

    @ViewBuilder
    private func detailView(for destination: SidebarDestination) -> some View {
        switch destination {
        case .section(let section):
            sectionView(for: section)
        case .pinned(let id):
            pinnedDetail(for: id)
                .id(id)
        }
    }

    @ViewBuilder
    private func sectionView(for section: SidebarSection) -> some View {
        switch section {
        case .home:          HomeView()
        case .radio:         RadioListView()
        case .freshReleases: FreshReleasesSidebarView()
        case .wrapped:       WrappedView()
        case .albums:    AlbumsListView()
        case .artists:   ArtistsListMacOS()
        case .songs:     SongsListView()
        case .playlists: PlaylistListView()
        case .favorites: FavoritesView()
        case .downloads: DownloadedView()
        }
    }

    @ViewBuilder
    private func pinnedDetail(for id: String) -> some View {
        if let item = pinnedItems.first(where: { $0.id == id }) {
            switch PinnedItemType(rawValue: item.itemType) {
            case .album:
                AlbumDetailMacOS(
                    albumId: item.itemId,
                    albumName: item.displayName,
                    coverArtId: item.coverArtId,
                    showBackButton: false
                )
            case .playlist:
                PlaylistDetailMacOS(
                    playlistId: item.itemId,
                    name: item.displayName,
                    coverArtId: item.coverArtId,
                    showBackButton: false
                )
            case .none:
                ContentUnavailableView("Unknown item type", systemImage: "questionmark")
            }
        } else {
            ContentUnavailableView("Item not found", systemImage: "pin.slash")
        }
    }
}

// MARK: - Fresh Releases sidebar wrapper

private struct FreshReleasesSidebarView: View {
    @Environment(\.appContainer) private var container
    @State private var vm: AllFreshReleasesViewModel?

    var body: some View {
        Group {
            if let vm {
                AllFreshReleasesView(vm: vm)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: container?.serverState.activeServer?.id) {
            guard let container else { return }
            if vm == nil {
                vm = AllFreshReleasesViewModel(recommendationService: container.recommendationService)
            }
            await vm?.loadReleases()
        }
    }
}

// MARK: - Window configurator

private struct MainWindowConfigurator: NSViewRepresentable {
    let isFullPlayerVisible: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var window: NSWindow?
        var eventMonitor: Any?
        var navigationMonitors: [Any] = []
        var scrollAccumX: CGFloat = 0
        var scrollAccumY: CGFloat = 0

        deinit {
            if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
            navigationMonitors.forEach { NSEvent.removeMonitor($0) }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            coordinator.window = window
            window.setFrameAutosaveName("CassetteMainWindow")
        }
        // Logi Options+ "Back" and similar mouse software send NSEvent.EventType.swipe
        // rather than otherMouseDown. deltaX > 0 is a rightward (back) swipe.
        let swipeBackMonitor = NSEvent.addLocalMonitorForEvents(matching: .swipe) { event in
            guard event.deltaX > 0 else { return event }
            NotificationCenter.default.post(name: .cassetteNavigateBack, object: nil)
            return nil
        }
        // The 2-finger "swipe between pages" trackpad gesture arrives as scrollWheel events,
        // not NSEvent.EventType.swipe (which is 3-finger only in most configurations).
        // We track accumulated horizontal delta during a gesture and fire when the motion
        // is primarily rightward (back), never consuming the event so lists scroll normally.
        let scrollBackMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak coordinator] event in
            guard let window = event.window, window === coordinator?.window else { return event }
            guard event.hasPreciseScrollingDeltas else { return event }
            switch event.phase {
            case .began:
                coordinator?.scrollAccumX = 0
                coordinator?.scrollAccumY = 0
            case .changed:
                coordinator?.scrollAccumX += event.scrollingDeltaX
                coordinator?.scrollAccumY += event.scrollingDeltaY
            case .ended:
                let x = coordinator?.scrollAccumX ?? 0
                let dy = abs(coordinator?.scrollAccumY ?? 0)
                coordinator?.scrollAccumX = 0
                coordinator?.scrollAccumY = 0
                if x > 60, x > dy * 2 {
                    NotificationCenter.default.post(name: .cassetteNavigateBack, object: nil)
                }
            default: break
            }
            return event
        }
        coordinator.navigationMonitors = [swipeBackMonitor, scrollBackMonitor].compactMap { $0 }

        coordinator.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak coordinator] event in
            guard event.clickCount == 2,
                  let window = event.window,
                  window === coordinator?.window else { return event }
            guard event.locationInWindow.y > window.frame.height - 52 else { return event }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "None": return event
            case "Minimize": window.miniaturize(nil)
            case "Fill":
                if window.responds(to: Selector(("_zoomFill:"))) {
                    window.perform(Selector(("_zoomFill:")), with: nil)
                } else {
                    window.zoom(nil)
                }
            default: window.zoom(nil)
            }
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            // titlebarAppearsTransparent must be true unconditionally: on macOS 26 (Liquid Glass)
            // the titlebar material bleeds a frosted-glass overlay into scrolled content when
            // this is false, and no SwiftUI modifier can suppress it. The full-player overlay
            // sets it to true anyway, so keeping it true at all times is consistent.
            window.titlebarAppearsTransparent = true
            // The expanded player handles dragging in its own title bar region.
            window.isMovable = !isFullPlayerVisible
            window.isMovableByWindowBackground = false
        }
    }
}
#endif

