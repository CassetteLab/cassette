// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI
import SwiftData
import SwiftSonic
import OSLog

/// Library-wide "All Songs" list. Pages the whole library (search3's empty-query wildcard) with a live
/// progress count, sorts off-main, and shows a Play/Shuffle-all header, a persisted sort control, and an
/// A–Z jump bar when sorted by title.
struct SongsListView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: SongsListViewModel?
    /// Persisted sort — Title by default, plus Artist / Recently Added / Release Date.
    @AppStorage("cassette.songSort") private var songSort: SongSort = .title
    @AppStorage("cassette.songSortReversed") private var isReversed = false
    @State private var filter = SongFilter()
    @State private var showBPMFilter = false
    @State private var showDownloadWarning = false
    /// Count quoted by the warning — captured at tap time so the dialog can't show a stale number.
    @State private var downloadWarningCount = 0

    var body: some View {
        Group {
            if let vm = viewModel {
                content(vm)
            } else {
                LoadingStateView()
            }
        }
        #if os(iOS)
        .cassetteContentWidth()
        #endif
        .navigationTitle("Songs")
        #if os(iOS)
        .searchable(
            text: $filter.text,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Filter songs"
        )
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showBPMFilter = true } label: {
                    Label("Filter by BPM", systemImage: filter.bpmRange == nil ? "metronome" : "metronome.fill")
                }
                .tint(Color.cassetteAccent)
                SongSortMenu(
                    sort: $songSort,
                    isReversed: $isReversed,
                    options: SongSort.available(hasServerMetadata: viewModel?.isOffline != true)
                )
            }
        }
        .sheet(isPresented: $showBPMFilter) { BPMFilterView(range: $filter.bpmRange) }
        .task(id: container?.serverState.libraryLoadKey) {
            guard let container else { return }
            if viewModel == nil {
                viewModel = SongsListViewModel(
                    libraryService: container.libraryService,
                    downloadService: container.downloadService,
                    toastService: container.toastService,
                    serverState: container.serverState
                )
            }
            await viewModel?.load(sort: songSort, reversed: isReversed)
        }
        .onChange(of: songSort) { _, newSort in
            Task { await viewModel?.changeSort(newSort, reversed: isReversed) }
        }
        .onChange(of: isReversed) { _, reversed in
            Task { await viewModel?.changeSort(songSort, reversed: reversed) }
        }
        .onChange(of: filter) { _, newFilter in
            Task { await viewModel?.changeFilter(newFilter) }
        }
    }

    @ViewBuilder
    private func content(_ vm: SongsListViewModel) -> some View {
        if vm.isLoading && vm.displaySongs.isEmpty {
            loadingProgress(vm)
        } else if vm.filter.isActive && vm.loadedCount > 0 && vm.displaySongs.isEmpty {
            EmptyStateView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "No Matching Songs",
                subtitle: "Try a different filter."
            )
        } else if vm.isOffline && vm.displaySongs.isEmpty {
            EmptyStateView(
                systemImage: "wifi.slash",
                title: "You're Offline",
                subtitle: "Downloaded songs appear here when you are offline."
            )
        } else if let error = vm.error, vm.displaySongs.isEmpty {
            EmptyStateView(
                systemImage: "exclamationmark.triangle",
                title: "Unable to Load Songs",
                subtitle: LocalizedStringKey(error.displayMessage),
                action: error.retryAction { Task { await vm.load(sort: songSort, reversed: isReversed) } }
            )
        } else if vm.displaySongs.isEmpty {
            EmptyStateView(
                systemImage: "music.note",
                title: "No Songs",
                subtitle: "Your library appears to be empty."
            )
        } else {
            songList(vm)
        }
    }

    /// Live count while the library pages in — so a large library shows progress, not a frozen spinner.
    private func loadingProgress(_ vm: SongsListViewModel) -> some View {
        VStack(spacing: CassetteSpacing.m) {
            ProgressView()
            Text(vm.loadedCount == 0 ? "Loading songs…" : "\(vm.loadedCount.formatted()) songs loaded…")
                .font(.cassetteBody)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .animation(.easeInOut, value: vm.loadedCount)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func songList(_ vm: SongsListViewModel) -> some View {
        let songs = vm.displaySongs
        return ScrollViewReader { proxy in
            List {
                if vm.didTruncate {
                    Text("Showing the first \(songs.count.formatted()) songs.")
                        .font(.cassetteCaption)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                playShuffleHeader(vm, songs)
                // The rows' @Query is keyed on the server id, so they wait for the active server
                // rather than being built against a placeholder that matches nothing.
                if let serverId = container?.serverState.activeServer?.id {
                    SongsListRows(
                        songs: songs,
                        serverId: serverId,
                        downloadingIds: vm.downloadingIds,
                        onTap: { play(songs, at: $0) },
                        onDownload: { id in Task { await vm.downloadSong(id: id) } },
                        onRemoveDownload: { id in Task { await vm.removeDownload(id: id) } }
                    )
                }
            }
            .listStyle(.plain)
            .miniPlayerBottomMargin()
            .refreshable { await vm.load(sort: songSort, reversed: isReversed) }
            .bulkDownloadConfirmation(trackCount: downloadWarningCount, isPresented: $showDownloadWarning) {
                Task { await vm.downloadAll() }
            }
            .safeAreaInset(edge: .trailing, spacing: 0) {
                // The A–Z jump bar only makes sense when sorted by title.
                if songSort == .title && !isReversed && songs.count >= 20 {
                    // Letters and targets come precomputed from the view model: scanning the whole
                    // library here ran on every render of a list that can hold 200k songs.
                    AlphabetJumpBar(
                        availableLetters: Set(vm.titleLetterIndex.keys),
                        onLetterTap: { letter in
                            if let index = vm.titleLetterIndex[letter] {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(index, anchor: .top)
                                }
                            }
                        }
                    )
                    .padding(.trailing, 4)
                }
            }
        }
    }

    /// Play and Shuffle as two equal capsules, the list's own header rather than a copy of the
    /// album and playlist ones: those take their colours from a cover, and this list has none.
    /// Download-all keeps its icon-only button at the end, in the same accent tint.
    @ViewBuilder
    private func playShuffleHeader(_ vm: SongsListViewModel, _ songs: [DisplayableSong]) -> some View {
        HStack(spacing: CassetteSpacing.m) {
            Button {
                HapticFeedback.medium.trigger()
                Task {
                    guard !songs.isEmpty else { return }
                    try? await container?.playerService.play(tracks: songs, startIndex: 0)
                }
            } label: {
                Label("Play", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.cassetteCellTitle)
                    // White on the accent fill — `.borderedProminent` would pick its own foreground.
                    .foregroundStyle(Color.cassetteAccentText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CassetteSpacing.xs)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Color.cassetteAccent)
            .disabled(songs.isEmpty || vm.isDownloadingAll)

            Button {
                HapticFeedback.medium.trigger()
                Task {
                    guard !songs.isEmpty else { return }
                    let idx = Int.random(in: 0..<songs.count)
                    try? await container?.playerService.play(tracks: songs, startIndex: idx)
                    if container?.playerState.isShuffled != true {
                        await container?.playerService.toggleShuffle()
                    }
                }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .labelStyle(.titleAndIcon)
                    .font(.cassetteCellTitle)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CassetteSpacing.xs)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(Color.cassetteAccent)
            .disabled(songs.isEmpty)

            downloadAllButton(vm)
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .padding(.vertical, CassetteSpacing.s)

        // Progress is counted by a @Query keyed on the server id, so it can only be shown once
        // the active server is known.
        if vm.isDownloadingAll, let serverId = container?.serverState.activeServer?.id {
            DownloadProgressView(
                songs: songs,
                total: songs.count,
                serverId: serverId,
                secondaryColor: .secondary
            )
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// Icon-only "download everything in this list", tinted like the Shuffle capsule next to it:
    /// `arrow.down.circle` when nothing is local and `.dotted` once some of the list is. The
    /// album and playlist views offer a third, destructive state (a trash button wiping the
    /// album's downloads); deleting the whole library from a list header is not the same
    /// affordance, so here a fully-downloaded list simply disables the button.
    /// Icon-only means the accessibility label is all VoiceOver has to go on.
    private func downloadAllButton(_ vm: SongsListViewModel) -> some View {
        Button {
            Task {
                // Re-count against disk on tap: the warning must quote what will actually be
                // fetched, not a number cached at load time.
                let remaining = await vm.refreshPendingDownloadCount()
                guard remaining > 0 else { return }
                if remaining > BulkDownload.confirmationThreshold {
                    downloadWarningCount = remaining
                    showDownloadWarning = true
                } else {
                    await vm.downloadAll()
                }
            }
        } label: {
            Image(systemName: vm.pendingDownloadCount < vm.displaySongs.count
                  ? "arrow.down.circle.dotted"
                  : "arrow.down.circle")
                .font(.cassetteCellTitle)
                // Swapped for a spinner in place, so the row doesn't resize mid-batch.
                .opacity(vm.isDownloadingAll ? 0 : 1)
                .overlay { if vm.isDownloadingAll { ProgressView().controlSize(.small) } }
                .padding(.vertical, CassetteSpacing.xs)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .tint(Color.cassetteAccent)
        .disabled(vm.pendingDownloadCount == 0 || vm.isDownloadingAll)
        .accessibilityLabel(vm.isDownloadingAll ? Text("Downloading all songs") : Text("Download all songs"))
    }

    private func play(_ songs: [DisplayableSong], at index: Int) {
        Task {
            do {
                try await container?.playerService.play(tracks: songs, startIndex: index)
            } catch {
                Logger.player.error("[PLAYBACK] play failed: \(error, privacy: .public)")
            }
        }
    }
}

// MARK: - Live download indicator rows

/// The list's rows, split out so a single `@Query` on `DownloadedTrack` drives every row's
/// downloaded state live. This is the mechanism the album and playlist detail views use; like
/// the playlist one — and unlike the album's, which can key on an album id — a flat library
/// list has nothing to filter on but the server.
private struct SongsListRows: View {
    let songs: [DisplayableSong]
    let downloadingIds: Set<String>
    let onTap: (Int) -> Void
    let onDownload: (String) -> Void
    let onRemoveDownload: (String) -> Void

    @Query private var downloadedTracks: [DownloadedTrack]
    @Query private var allFavorites: [FavoriteRecord]

    private var favoriteSongIds: Set<String> {
        Set(allFavorites.map(\.id))
    }

    init(
        songs: [DisplayableSong],
        serverId: UUID,
        downloadingIds: Set<String>,
        onTap: @escaping (Int) -> Void,
        onDownload: @escaping (String) -> Void,
        onRemoveDownload: @escaping (String) -> Void
    ) {
        self.songs = songs
        self.downloadingIds = downloadingIds
        self.onTap = onTap
        self.onDownload = onDownload
        self.onRemoveDownload = onRemoveDownload
        let sid = serverId
        _downloadedTracks = Query(filter: #Predicate<DownloadedTrack> { $0.serverId == sid })
    }

    var body: some View {
        // Both sets are built once per body evaluation rather than inside the row closure: this
        // list can hold the whole library, and rebuilding them per row would make it quadratic.
        let downloadedSongIds = Set(downloadedTracks.map(\.songId))
        let favoriteIds = favoriteSongIds
        // Identified by position, not by `Array(songs.enumerated())`: that copied every song into
        // a new array on each render, for a list that can hold the whole library. The positions
        // are also what the A–Z jump bar scrolls to.
        ForEach(songs.indices, id: \.self) { index in
            let song = songs[index]
            let liveDownloaded = downloadedSongIds.contains(song.id)
            let isDownloading = downloadingIds.contains(song.id)
            SongRow(
                song: song.withDownloaded(liveDownloaded),
                index: index + 1,
                showCoverArt: true,
                isFavorite: favoriteIds.contains("song:\(song.id)"),
                onDownload: (liveDownloaded || isDownloading) ? nil : { onDownload(song.id) },
                onRemoveDownload: liveDownloaded ? { onRemoveDownload(song.id) } : nil,
                isDownloading: isDownloading
            )
            .contentShape(Rectangle())
            .onTapGesture { onTap(index) }
            .songSwipeActions(
                song: song.withDownloaded(liveDownloaded),
                onDownload: (liveDownloaded || isDownloading) ? nil : { onDownload(song.id) }
            )
            // No `.id()` on the row: an explicit identity on every List row makes SwiftUI resolve
            // all of them up front instead of lazily, which a 100k+ song library does not survive.
            // The ForEach identity above is what `scrollTo` targets.
        }
    }
}
