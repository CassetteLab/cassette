// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI
import SwiftData
import SwiftSonic

struct HomeView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(sort: \PinnedItem.sortOrder) private var allPinnedItems: [PinnedItem]
    @Query private var recentDownloadedAlbums: [DownloadedAlbum]
    @Query private var recentDownloadedPlaylists: [DownloadedPlaylist]
    init() {
        var albumDescriptor = FetchDescriptor<DownloadedAlbum>(
            sortBy: [SortDescriptor(\DownloadedAlbum.downloadedAt, order: .reverse)]
        )
        albumDescriptor.fetchLimit = 24
        _recentDownloadedAlbums = Query(albumDescriptor)

        var playlistDescriptor = FetchDescriptor<DownloadedPlaylist>(
            sortBy: [SortDescriptor(\DownloadedPlaylist.downloadedAt, order: .reverse)]
        )
        playlistDescriptor.fetchLimit = 24
        _recentDownloadedPlaylists = Query(playlistDescriptor)
    }

    @Namespace private var pinnedZoomNamespace
    @Namespace private var recentlyAddedZoomNamespace
    @Namespace private var playlistZoomNamespace
    @State private var viewModel: HomeViewModel?
    @State private var showCreatePlaylist = false
    @State private var navigateToSettings = false
    @State private var navigateToAllAlbums = false
    @State private var showCustomizeHome = false
    @AppStorage(HomeLayout.storageKey) private var layout = HomeLayout()
    // Local mutable copy for smooth drag-to-reorder; synced from @Query on count changes.
    @State private var localPinnedItems: [PinnedItem] = []
    @State private var dropTargetId: String?
    private let recentColumns = [
        GridItem(.adaptive(minimum: 140, maximum: 180), spacing: CassetteSpacing.m)
    ]
    private var pinnedColumns: [GridItem] {
        horizontalSizeClass == .regular
            ? [GridItem(.adaptive(minimum: CassetteLayout.pinnedCoverMinimum,
                                 maximum: CassetteLayout.pinnedCoverMaximum), spacing: CassetteSpacing.m)]
            : Array(repeating: GridItem(.flexible()), count: 3)
    }

    private var isOnline: Bool { container?.serverState.isOnline == true }

    private var recentDownloadedItems: [DownloadedItem] {
        let albumItems = recentDownloadedAlbums.map {
            DownloadedItem(
                id: "album:\($0.albumId)",
                itemId: $0.albumId,
                type: .album,
                name: $0.name,
                subtitle: $0.artist ?? "",
                coverArtId: $0.coverArtId,
                downloadedAt: $0.downloadedAt
            )
        }
        let playlistItems = recentDownloadedPlaylists.map {
            DownloadedItem(
                id: "playlist:\($0.playlistId)",
                itemId: $0.playlistId,
                type: .playlist,
                name: $0.name,
                subtitle: "",
                coverArtId: $0.coverArtId,
                downloadedAt: $0.downloadedAt
            )
        }
        return (albumItems + playlistItems)
            .sorted { $0.downloadedAt > $1.downloadedAt }
            .prefix(24)
            .map { $0 }
    }

    private var visiblePinnedItems: [PinnedItem] {
        guard container?.serverState.isOnline != true else { return localPinnedItems }
        return localPinnedItems.filter { isAvailableOffline($0) }
    }

    private func isAvailableOffline(_ item: PinnedItem) -> Bool {
        let itemId = item.itemId
        switch PinnedItemType(rawValue: item.itemType) {
        case .album:
            let descriptor = FetchDescriptor<DownloadedAlbum>(
                predicate: #Predicate { $0.albumId == itemId }
            )
            return (try? modelContext.fetch(descriptor).first) != nil
        case .playlist:
            let descriptor = FetchDescriptor<DownloadedPlaylist>(
                predicate: #Predicate { $0.playlistId == itemId }
            )
            return (try? modelContext.fetch(descriptor).first) != nil
        case .none:
            return false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CassetteSpacing.xl) {
                #if os(macOS)
                macOSCarousels
                #else
                ForEach(layout.visible) { section in
                    homeSection(section)
                }
                if isOnline {
                    loadError
                } else {
                    recentlyDownloadedSection
                }
                #endif
            }
            .padding(.horizontal, CassetteSpacing.l)
            .padding(.top, CassetteSpacing.m)
            .padding(.bottom, CassetteSpacing.xl)
        }
        .miniPlayerBottomMargin()
        .navigationTitle("Home")
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .automatic) {
                Button { showCustomizeHome = true } label: {
                    Label("Customize Home", systemImage: "slider.horizontal.3")
                }
            }
            #else
            // Renders nothing unless the server exposes more than one library.
            ToolbarItem(placement: .automatic) {
                MusicFolderScopePicker()
            }
            ToolbarItem(placement: .automatic) {
                Menu {
                    Button { showCreatePlaylist = true } label: {
                        Label("New Playlist", systemImage: "plus")
                    }
                    .disabled(!isOnline)
                    Button { showCustomizeHome = true } label: {
                        Label("Customize Home", systemImage: "slider.horizontal.3")
                    }
                    Button { navigateToSettings = true } label: {
                        Label("Settings", systemImage: "gear")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
            }
            #endif
        }
        .sheet(isPresented: $showCreatePlaylist) { CreatePlaylistSheet { _ in } }
        .sheet(isPresented: $showCustomizeHome) { CustomizeHomeSheet() }
        .navigationDestination(isPresented: $navigateToSettings) { SettingsView() }
        #if os(macOS)
        .navigationDestination(isPresented: $navigateToAllAlbums) { AlbumsListView() }
        #endif
        #if os(iOS)
        .navigationDestination(for: HomeDestination.self) { destination in
            HomeDestinationView(
                destination: destination,
                pinnedZoomNamespace: pinnedZoomNamespace,
                recentlyAddedZoomNamespace: recentlyAddedZoomNamespace,
                playlistZoomNamespace: playlistZoomNamespace
            )
        }
        #endif
        .onAppear { localPinnedItems = allPinnedItems }
        .onChange(of: allPinnedItems.count) { _, _ in localPinnedItems = allPinnedItems }
        .task(id: LoadKey(library: container?.serverState.libraryLoadKey, sections: Set(albumSections))) {
            guard let svc = container?.libraryService else { return }
            if viewModel == nil { viewModel = HomeViewModel(libraryService: svc) }
            guard container?.serverState.isOnline == true else { return }
            await viewModel?.load(albumSections)
        }
        #if !os(macOS)
        .refreshable {
            guard isOnline else { return }
            // In a task of its own: SwiftUI cancels this one when the error message goes away.
            await Task { await viewModel?.load(albumSections) }.value
        }
        #endif
    }

    /// Moving a section reads nothing again; showing one does.
    private struct LoadKey: Equatable {
        let library: LibraryLoadKey?
        let sections: Set<HomeSection>
    }

    private var albumSections: [HomeSection] { layout.visible.filter(\.isAlbumList) }

    // MARK: - macOS carousels

    #if os(macOS)
    @ViewBuilder
    private var macOSCarousels: some View {
        VStack(alignment: .leading, spacing: 32) {
            if isOnline {
                smartShuffleCard
            }
            if let vm = viewModel {
                if vm.isLoading && vm.isEmpty(albumSections) {
                    ProgressView("Loading your library...")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else if let error = vm.error, vm.isEmpty(albumSections) {
                    EmptyStateView(
                        systemImage: "exclamationmark.triangle",
                        title: "Unable to Load",
                        subtitle: LocalizedStringKey(error.displayMessage),
                        action: error.retryAction { Task { await vm.load(albumSections) } }
                    )
                } else if !albumSections.isEmpty && !vm.isLoading && vm.isEmpty(albumSections) {
                    EmptyStateView(
                        systemImage: "music.note.list",
                        title: "No music yet",
                        subtitle: "Add some music to your server to get started"
                    )
                } else {
                    VStack(alignment: .leading, spacing: 32) {
                        ForEach(albumSections) { section in
                            if let albums = vm.albums[section], !albums.isEmpty {
                                CarouselSection(title: section.title, onSeeAll: seeAllAction(for: section)) {
                                    ForEach(albums) { album in
                                        CarouselAlbumCard(album: album)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func seeAllAction(for section: HomeSection) -> (() -> Void)? {
        guard section == .recentlyAdded else { return nil }
        return { NotificationCenter.default.post(name: .cassetteSelectAlbums, object: nil) }
    }

    private var isSmartShuffleActive: Bool { container?.playerState.isSmartShuffleActive == true }

    private var smartShuffleCard: some View {
        Button {
            Task { await SmartShuffleControl.toggle(container) }
        } label: {
            HStack(spacing: CassetteSpacing.s) {
                Image(systemName: isSmartShuffleActive ? "sparkles" : "shuffle.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.cassetteAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSmartShuffleActive ? "Exit Smart Shuffle" : "Smart Shuffle")
                        .font(.cassetteCellTitle)
                    Text("A random mix from your library")
                        .font(.cassetteCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: isSmartShuffleActive ? "stop.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.cassetteAccent)
            }
            .padding(CassetteSpacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cassetteAccent.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: CassetteCornerRadius.standard, style: .continuous))
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }
    #endif

    // MARK: - Pinned section

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.s) {
            Text("Pinned")
                .font(.cassetteSectionTitle)
            LazyVGrid(columns: pinnedColumns, spacing: CassetteSpacing.m) {
                ForEach(visiblePinnedItems) { item in
                    HomePinnedCard(item: item, namespace: pinnedZoomNamespace)
                        .scaleEffect(dropTargetId == item.id ? 1.05 : 1.0)
                        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: dropTargetId)
                        .draggable(item.id)
                        .dropDestination(for: String.self) { droppedIds, _ in
                            guard let sourceId = droppedIds.first,
                                  sourceId != item.id,
                                  let sourceIdx = localPinnedItems.firstIndex(where: { $0.id == sourceId }),
                                  let destIdx = localPinnedItems.firstIndex(where: { $0.id == item.id })
                            else { return false }
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                localPinnedItems.move(
                                    fromOffsets: IndexSet(integer: sourceIdx),
                                    toOffset: destIdx > sourceIdx ? destIdx + 1 : destIdx
                                )
                            }
                            container?.pinService.reorder(items: localPinnedItems)
                            return true
                        } isTargeted: { targeted in
                            dropTargetId = targeted ? item.id : nil
                        }
                }
            }
        }
    }

    // MARK: - Library section

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.s) {
            Text("Library")
                .font(.cassetteSectionTitle)
            VStack(spacing: 0) {
                NavigationLink(value: HomeDestination.libraryPlaylists) {
                    HomeLibraryRowLabel(title: "Playlists", systemImage: "music.note.list")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)
                NavigationLink(value: HomeDestination.libraryAlbums) {
                    HomeLibraryRowLabel(title: "Albums", systemImage: "square.stack")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)
                NavigationLink(value: HomeDestination.libraryArtists) {
                    HomeLibraryRowLabel(title: "Artists", systemImage: "music.mic")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)
                NavigationLink(value: HomeDestination.librarySongs) {
                    HomeLibraryRowLabel(title: "Songs", systemImage: "music.note")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)
                NavigationLink(value: HomeDestination.libraryFavorites) {
                    HomeLibraryRowLabel(title: "Favorites", systemImage: "star.fill")
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)
                NavigationLink(value: HomeDestination.libraryDownloads) {
                    HomeLibraryRowLabel(title: "Downloads", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Sections

    #if !os(macOS)
    @ViewBuilder
    private func homeSection(_ section: HomeSection) -> some View {
        switch section {
        case .pinned:
            if !visiblePinnedItems.isEmpty {
                pinnedSection
            }
        case .library:
            // The sidebar's Library section stands in for this one, and only an iPad has the
            // sidebar. A wide iPhone (an unfolded iPhone Duo, a Pro Max in landscape) reports a
            // regular width too, and without this section it would have no way into the library.
            if !MainTabView.usesSidebarLayout || horizontalSizeClass != .regular {
                librarySection
            }
        case .recentlyAdded, .recentlyPlayed, .mostPlayed, .favorites:
            if isOnline, let vm = viewModel {
                let albums = vm.albums[section, default: []]
                if !albums.isEmpty || vm.isLoading {
                    VStack(alignment: .leading, spacing: CassetteSpacing.s) {
                        Text(section.title)
                            .font(.cassetteSectionTitle)
                        // The last section can go on for as long as it likes. Above another one, a
                        // long grid would push it out of reach.
                        if section == layout.visible.last {
                            albumGrid(albums)
                        } else {
                            albumRow(albums)
                        }
                    }
                }
            }
        }
    }

    /// Says why there is no album, rather than leaving their place blank.
    @ViewBuilder
    private var loadError: some View {
        if let vm = viewModel, let error = vm.error, !vm.isLoading, vm.isEmpty(albumSections) {
            EmptyStateView(
                systemImage: "exclamationmark.triangle",
                title: "Unable to Load",
                subtitle: LocalizedStringKey(error.displayMessage),
                action: error.retryAction { Task { await vm.load(albumSections) } }
            )
        }
    }

    private func albumGrid(_ albums: [AlbumID3]) -> some View {
        LazyVGrid(columns: recentColumns, spacing: CassetteSpacing.m) {
            if albums.isEmpty {
                ForEach(0..<6, id: \.self) { _ in SkeletonAlbumCard() }
            } else {
                ForEach(albums) { album in
                    NavigationLink(value: HomeDestination.album(album)) {
                        HomeAlbumCell(album: album, namespace: recentlyAddedZoomNamespace)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func albumRow(_ albums: [AlbumID3]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: CassetteSpacing.m) {
                if albums.isEmpty {
                    ForEach(0..<4, id: \.self) { _ in
                        SkeletonAlbumCard().frame(width: Self.rowCoverSize)
                    }
                } else {
                    ForEach(albums) { album in
                        // Without the zoom: the same album can be on screen in two sections, and a
                        // zoom needs a single source.
                        NavigationLink(value: HomeDestination.albumById(
                            id: album.id, name: album.name, subtitle: album.artist ?? "",
                            coverArtId: album.coverArt, hasZoomSource: false
                        )) {
                            HomeAlbumCell(album: album, namespace: nil)
                                .frame(width: Self.rowCoverSize)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, CassetteSpacing.l, for: .scrollContent)
        .padding(.horizontal, -CassetteSpacing.l)
    }

    private static let rowCoverSize: CGFloat = 150

    private var recentlyDownloadedSection: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.s) {
            Text("Recently Downloaded")
                .font(.cassetteSectionTitle)
            if recentDownloadedItems.isEmpty {
                EmptyStateView(
                    systemImage: "arrow.down.circle",
                    title: "No downloads yet",
                    subtitle: "Albums and playlists you download will appear here"
                )
            } else {
                LazyVGrid(columns: recentColumns, spacing: CassetteSpacing.m) {
                    ForEach(recentDownloadedItems) { item in
                        let dest: HomeDestination = item.type == .album
                            ? .albumById(id: item.itemId, name: item.name, subtitle: item.subtitle, coverArtId: item.coverArtId, hasZoomSource: false)
                            : .playlistById(id: item.itemId, name: item.name, coverArtId: item.coverArtId, hasZoomSource: false)
                        HomeDownloadedItemCard(item: item, destination: dest)
                    }
                }
            }
        }
    }
    #endif
}

// MARK: - HomePinnedCard

private struct HomePinnedCard: View {
    let item: PinnedItem
    let namespace: Namespace.ID
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext
    @Environment(ArtworkImageCache.self) private var artworkImageCache
    @Environment(DominantColorExtractor.self) private var colorExtractor
    @State private var coverImage: PlatformImage?

    private var homeNavDestination: HomeDestination {
        switch PinnedItemType(rawValue: item.itemType) {
        case .album:
            .albumById(id: item.itemId, name: item.displayName, subtitle: item.displaySubtitle, coverArtId: item.coverArtId, hasZoomSource: true)
        case .playlist:
            .playlistById(id: item.itemId, name: item.displayName, coverArtId: item.coverArtId, hasZoomSource: true)
        case .none:
            .albumById(id: item.itemId, name: item.displayName, subtitle: item.displaySubtitle, coverArtId: item.coverArtId, hasZoomSource: true)
        }
    }

    var body: some View {
        NavigationLink(value: homeNavDestination) {
            VStack(alignment: .leading, spacing: CassetteSpacing.xs) {
                GeometryReader { geo in
                    if PinnedItemType(rawValue: item.itemType) == .playlist {
                        PlaylistCoverThumbnail(playlistId: item.itemId, serverId: item.serverId, coverArtId: item.coverArtId ?? item.itemId, title: item.displayName, size: geo.size.width)
                    } else {
                        CoverArtView(id: item.coverArtId ?? item.itemId, size: Int(geo.size.width * 2))
                            .frame(width: geo.size.width, height: geo.size.width)
                            .cassetteCoverStyle(cornerRadius: CassetteCornerRadius.standard)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .cassetteMatchedTransitionSource(id: item.itemId, in: namespace)
                Text(item.displayName)
                    .font(.cassetteCaption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.displaySubtitle.isEmpty {
                    Text(item.displaySubtitle)
                        .font(.cassetteCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .onAppear {
            Task { coverImage = await artworkImageCache.load(coverArtId: item.coverArtId ?? item.itemId) }
        }
        .lazyCollectionContextMenu(
            itemType: PinnedItemType(rawValue: item.itemType) ?? .album,
            itemId: item.itemId,
            displayName: item.displayName,
            displaySubtitle: item.displaySubtitle,
            coverArtId: item.coverArtId,
            coverImage: coverImage,
            favoriteType: item.itemType == PinnedItemType.album.rawValue ? .album : nil
        ) {
            let itemId = item.itemId
            switch PinnedItemType(rawValue: item.itemType) {
            case .album:
                if container?.serverState.isOnline == true,
                   let detail = try? await container?.libraryService.album(id: itemId) {
                    return detail.song?.map { DisplayableSong(from: $0) } ?? []
                }
                let tracks = (try? modelContext.fetch(
                    FetchDescriptor<DownloadedTrack>(
                        predicate: #Predicate { $0.albumId == itemId }
                    )
                )) ?? []
                return tracks
                    .sorted { ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max) }
                    .map { DisplayableSong(from: $0) }
            case .playlist:
                if container?.serverState.isOnline == true,
                   let detail = try? await container?.libraryService.playlist(id: itemId) {
                    return (detail.entry ?? []).map { DisplayableSong(from: $0) }
                }
                let playlists = (try? modelContext.fetch(
                    FetchDescriptor<DownloadedPlaylist>(
                        predicate: #Predicate { $0.playlistId == itemId }
                    )
                )) ?? []
                let songIds = playlists.first?.songIds ?? []
                let allTracks = (try? modelContext.fetch(FetchDescriptor<DownloadedTrack>())) ?? []
                let trackBySongId = Dictionary(
                    allTracks.map { ($0.songId, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                return songIds.compactMap { trackBySongId[$0] }.map { DisplayableSong(from: $0) }
            case .none:
                return []
            }
        }
    }
}

// MARK: - HomeLibraryRowLabel

private struct HomeLibraryRowLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        HStack(spacing: CassetteSpacing.m) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.cassetteAccent)
                    .frame(width: 30, height: 30)
                Image(systemName: systemImage)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
            }
            Text(title)
                .font(.cassetteCellTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, CassetteSpacing.m)
        .padding(.vertical, CassetteSpacing.m)
        .contentShape(Rectangle())
    }
}

// MARK: - HomeDownloadedItemCard

private struct HomeDownloadedItemCard: View {
    let item: DownloadedItem
    let destination: HomeDestination
    @Environment(\.modelContext) private var modelContext
    @Environment(ArtworkImageCache.self) private var artworkImageCache
    @State private var coverImage: PlatformImage?

    var body: some View {
        NavigationLink(value: destination) {
            VStack(alignment: .leading, spacing: CassetteSpacing.xs) {
                GeometryReader { geo in
                    if item.type == .playlist {
                        PlaylistCoverThumbnail(playlistId: item.itemId, serverId: nil, coverArtId: item.coverArtId ?? item.itemId, title: item.name, size: geo.size.width)
                    } else {
                        CoverArtView(id: item.coverArtId ?? item.itemId, size: Int(geo.size.width * 2))
                            .frame(width: geo.size.width, height: geo.size.width)
                            .cassetteCoverStyle(cornerRadius: CassetteCornerRadius.standard)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                Text(item.name)
                    .font(.cassetteCaption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.cassetteCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .onAppear {
            Task { coverImage = await artworkImageCache.load(coverArtId: item.coverArtId ?? item.itemId) }
        }
        .lazyCollectionContextMenu(
            itemType: item.type == .album ? .album : .playlist,
            itemId: item.itemId,
            displayName: item.name,
            displaySubtitle: item.subtitle,
            coverArtId: item.coverArtId,
            coverImage: coverImage,
            favoriteType: item.type == .album ? .album : nil
        ) {
            switch item.type {
            case .album:
                let aid = item.itemId
                let tracks = (try? modelContext.fetch(
                    FetchDescriptor<DownloadedTrack>(
                        predicate: #Predicate { $0.albumId == aid }
                    )
                )) ?? []
                return tracks
                    .sorted { ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max) }
                    .map { DisplayableSong(from: $0) }
            case .playlist:
                let pid = item.itemId
                let playlists = (try? modelContext.fetch(
                    FetchDescriptor<DownloadedPlaylist>(
                        predicate: #Predicate { $0.playlistId == pid }
                    )
                )) ?? []
                let songIds = playlists.first?.songIds ?? []
                let allTracks = (try? modelContext.fetch(FetchDescriptor<DownloadedTrack>())) ?? []
                let trackBySongId = Dictionary(
                    allTracks.map { ($0.songId, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                return songIds.compactMap { trackBySongId[$0] }.map { DisplayableSong(from: $0) }
            }
        }
    }
}

// MARK: - DownloadedItem

private nonisolated struct DownloadedItem: Identifiable, Sendable {
    nonisolated enum ItemType: Sendable {
        case album
        case playlist
    }
    let id: String
    let itemId: String
    let type: ItemType
    let name: String
    let subtitle: String
    let coverArtId: String?
    let downloadedAt: Date
}

// MARK: - HomeAlbumCell

private struct HomeAlbumCell: View {
    let album: AlbumID3
    /// Set when opening the album zooms from this cover.
    let namespace: Namespace.ID?

    @Environment(\.appContainer) private var container
    @Environment(ArtworkImageCache.self) private var artworkImageCache
    @State private var coverImage: PlatformImage?

    var body: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.xs) {
            GeometryReader { geo in
                CoverArtView(id: album.coverArt ?? album.id, size: Int(geo.size.width * 2))
                    .frame(width: geo.size.width, height: geo.size.width)
                    .cassetteCoverStyle(cornerRadius: CassetteCornerRadius.standard)
            }
            .aspectRatio(1, contentMode: .fit)
            .cassetteMatchedTransitionSource(id: album.id, in: namespace)
            Text(album.name)
                .font(.cassetteCaption)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let artist = album.artist {
                Text(artist)
                    .font(.cassetteCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .task(id: album.id) {
            coverImage = await artworkImageCache.load(coverArtId: album.coverArt ?? album.id)
        }
        .lazyCollectionContextMenu(
            itemType: .album,
            itemId: album.id,
            displayName: album.name,
            displaySubtitle: album.artist ?? "",
            coverArtId: album.coverArt,
            coverImage: coverImage,
            favoriteType: .album
        ) {
            let detail = try await container?.libraryService.album(id: album.id)
            return (detail?.song ?? []).map { DisplayableSong(from: $0) }
        }
    }
}
