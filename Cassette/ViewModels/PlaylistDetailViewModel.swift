// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftUI
import SwiftSonic
import OSLog

@Observable
@MainActor
final class PlaylistDetailViewModel {
    var name: String = ""
    var owner: String? = nil
    var coverArtId: String? = nil
    /// What the list shows: the playlist's own order, or that order sorted.
    private(set) var songs: [DisplayableSong] = []
    var isOffline: Bool = false
    var isLoading = false
    var error: UserFacingError?
    var isDownloadingPlaylist = false
    var downloadingIds: Set<String> = []

    private(set) var playlistDetail: PlaylistWithSongs?

    /// The playlist's own order, exactly as the server (or the downloaded copy) gives it.
    /// `songs` is derived from this; every server-side mutation is expressed against it, so a
    /// display sort can never be written back as the playlist's order.
    private var playlistOrder: [DisplayableSong] = []
    /// Server DTOs by id, for the orderings that need `created` / `year`. Empty offline.
    private var metadataById: [String: Song] = [:]

    /// Display ordering; `nil` is the playlist's own order. Persisted per playlist.
    var sort: SongSort? {
        didSet {
            guard sort != oldValue else { return }
            Self.persist(sort, playlistId: playlistId)
            applySort()
        }
    }

    /// Orderings offerable here — offline lists come from `DownloadedTrack`, which carries
    /// neither `created` nor `year`.
    var availableSorts: [SongSort] { SongSort.available(hasServerMetadata: !metadataById.isEmpty) }

    /// The ordering actually in effect. A stored sort the current source cannot support falls
    /// back to the playlist's own order, and this reports that honestly so everything keyed on
    /// "is a sort showing" agrees with what is on screen.
    var effectiveSort: SongSort? {
        guard let sort, availableSorts.contains(sort) else { return nil }
        return sort
    }

    /// Manual reorder rewrites the playlist on the server, so it is only meaningful while the
    /// list is showing that order.
    var canReorder: Bool { effectiveSort == nil }

    /// The playlist's own order, for callers that must express a whole-list operation against
    /// it. Add Music replaces the entire track list, so it has to send this and never the
    /// displayed order.
    var playlistOrderedIds: [String] { playlistOrder.map(\.id) }

    private var isSavingMove = false
    private var hasUnsavedMove = false

    private let playlistId: String
    private let libraryService: any LibraryServiceProtocol
    private let downloadService: any DownloadServiceProtocol
    private let playlistService: any PlaylistServiceProtocol
    private let toastService: ToastService
    private let serverState: ServerState

    init(
        playlistId: String,
        libraryService: any LibraryServiceProtocol,
        downloadService: any DownloadServiceProtocol,
        playlistService: any PlaylistServiceProtocol,
        toastService: ToastService,
        serverState: ServerState
    ) {
        self.playlistId = playlistId
        self.libraryService = libraryService
        self.downloadService = downloadService
        self.playlistService = playlistService
        self.toastService = toastService
        self.serverState = serverState
        self.sort = Self.restore(playlistId: playlistId)
    }

    // MARK: - Sort persistence

    private static func key(_ playlistId: String) -> String { "cassette.playlistSort.\(playlistId)" }

    private static func restore(playlistId: String) -> SongSort? {
        UserDefaults.standard.string(forKey: key(playlistId)).flatMap(SongSort.init(rawValue:))
    }

    private static func persist(_ sort: SongSort?, playlistId: String) {
        if let sort {
            UserDefaults.standard.set(sort.rawValue, forKey: key(playlistId))
        } else {
            UserDefaults.standard.removeObject(forKey: key(playlistId))
        }
    }

    /// Recomputes `songs` from the playlist's own order. A sort the current source cannot
    /// support (offline, needing `created` / `year`) falls back to the playlist order rather
    /// than sorting everything equal.
    private func applySort() {
        guard let effectiveSort else {
            songs = playlistOrder
            return
        }
        songs = effectiveSort.sorted(playlistOrder, metadata: metadataById)
    }

    func load() async {
        isLoading = true
        error = nil
        // Downloaded copy first — see AlbumDetailViewModel.load() for why `isOnline` is not a
        // promise that the server answers, and what the wait costs when it doesn't.
        // Only as a head start for an empty screen: on a reload there is already content,
        // and re-reading the downloaded copy would replace it with a smaller one mid-flight.
        let hasLocalCopy = playlistOrder.isEmpty
            ? await loadFromLocal(markOffline: !serverState.isOnline)
            : false
        if serverState.isOnline {
            await loadFromAPI(hasLocalCopy: hasLocalCopy)
        } else {
            isOffline = true
        }
        isLoading = false
        isDownloadingPlaylist = await downloadService.isDownloadingPlaylist(playlistId)
    }

    private func loadFromAPI(hasLocalCopy: Bool) async {
        do {
            let apiPlaylist = try await libraryService.playlist(id: playlistId)
            // Empty-success guard: behind a captive proxy / Cloudflare-WARP edge the server
            // is reachable but answers 200 with no entries. That never throws, so the catch
            // below can't help — treat an empty result exactly like a failure and prefer the
            // downloaded copy before clobbering the UI with an "Empty Playlist" state.
            if (apiPlaylist.entry ?? []).isEmpty, await keepLocalCopy(alreadyLoaded: hasLocalCopy) { return }
            playlistDetail = apiPlaylist
            guard let serverId = serverState.activeServer?.id else { return }
            let downloadedIds = await downloadService.downloadedSongIds(serverId: serverId)
            name = apiPlaylist.name
            owner = apiPlaylist.owner
            coverArtId = apiPlaylist.coverArt
            let entries = apiPlaylist.entry ?? []
            metadataById = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            playlistOrder = entries.map { DisplayableSong(from: $0, isDownloaded: downloadedIds.contains($0.id)) }
            applySort()
            isOffline = false
            // Self-heal: if this playlist was downloaded before songIds existed (or with an
            // empty list), repair it now from the authoritative order so it reads offline next time.
            await downloadService.backfillPlaylistSongIds(
                playlistId: playlistId,
                serverId: serverId,
                orderedSongIds: (apiPlaylist.entry ?? []).map(\.id)
            )
        } catch {
            // Server unreachable (airplane mode with stale isOnline, VPN-satisfied path,
            // server down): fall back to the downloaded copy before surfacing an error.
            if await keepLocalCopy(alreadyLoaded: hasLocalCopy) { return }
            self.error = UserFacingError.from(error)
        }
    }

    /// The API gave us nothing usable. When `load()` already put the downloaded copy on screen
    /// there is nothing left to read — only the offline flag to raise.
    private func keepLocalCopy(alreadyLoaded: Bool) async -> Bool {
        if alreadyLoaded {
            isOffline = true
            return true
        }
        return await loadFromLocal(markOffline: true)
    }

    /// Returns true when a downloaded copy with at least one track was loaded.
    /// `markOffline` is false when this runs as a head start for an online load: the copy is
    /// shown, but the screen must not claim to be offline while the API is still on its way.
    @discardableResult
    private func loadFromLocal(markOffline: Bool) async -> Bool {
        guard let serverId = serverState.activeServer?.id,
              let data = await downloadService.localPlaylistData(playlistId: playlistId, serverId: serverId),
              !data.songs.isEmpty else { return false }
        name = data.name
        coverArtId = data.coverArtId
        metadataById = [:]
        playlistOrder = data.songs
        applySort()
        if markOffline { isOffline = true }
        return true
    }

    func downloadPlaylist() async {
        guard let playlist = playlistDetail, let serverId = serverState.activeServer?.id else { return }
        isDownloadingPlaylist = true
        try? await downloadService.download(playlist: playlist, serverId: serverId)
        let downloadedIds = await downloadService.downloadedSongIds(serverId: serverId)
        playlistOrder = playlistOrder.map { $0.withDownloaded(downloadedIds.contains($0.id)) }
        applySort()
        isDownloadingPlaylist = false
    }

    func cancelPlaylistDownload() async {
        guard let serverId = serverState.activeServer?.id else { return }
        for song in songs {
            await downloadService.cancelDownload(songId: song.id, serverId: serverId)
        }
        isDownloadingPlaylist = false
    }

    func downloadSong(id: String) async {
        guard let song = playlistDetail?.entry?.first(where: { $0.id == id }),
              let serverId = serverState.activeServer?.id else { return }
        downloadingIds.insert(id)
        defer { downloadingIds.remove(id) }
        do {
            try await downloadService.download(song: song, serverId: serverId)
        } catch {
            toastService.showError(String(localized: "Download failed"))
        }
        let allDownloaded = await downloadService.downloadedSongIds(serverId: serverId)
        if let idx = playlistOrder.firstIndex(where: { $0.id == id }) {
            playlistOrder[idx] = playlistOrder[idx].withDownloaded(allDownloaded.contains(id))
            applySort()
        }
    }

    func downloadMissingTracks() async {
        guard let playlist = playlistDetail,
              let serverId = serverState.activeServer?.id,
              let allSongs = playlist.entry else { return }
        let downloadedIds = Set(songs.filter { $0.isDownloaded }.map(\.id))
        let missing = allSongs.filter { !downloadedIds.contains($0.id) }
        guard !missing.isEmpty else { return }
        isDownloadingPlaylist = true
        for song in missing {
            try? await downloadService.download(song: song, serverId: serverId)
        }
        let allDownloaded = await downloadService.downloadedSongIds(serverId: serverId)
        playlistOrder = playlistOrder.map { $0.withDownloaded(allDownloaded.contains($0.id)) }
        applySort()
        isDownloadingPlaylist = false
    }

    func deleteDownload() async {
        guard let serverId = serverState.activeServer?.id else { return }
        for song in songs {
            try? await downloadService.remove(songId: song.id, serverId: serverId)
        }
        try? await downloadService.remove(playlistId: playlistId, serverId: serverId)
        playlistOrder = playlistOrder.map { $0.withDownloaded(false) }
        applySort()
    }

    /// `index` is a position in the displayed list, which is not the playlist's own order while
    /// a sort is active — and `removeTracks(indices:)` takes playlist positions. Translate
    /// through the song id rather than passing the displayed index straight through, which
    /// would remove a different track.
    func removeTrack(at index: Int) async {
        guard songs.indices.contains(index) else { return }
        let removed = songs[index]
        let playlistIndex: Int
        if effectiveSort == nil {
            playlistIndex = index
        } else if let resolved = playlistOrder.firstIndex(where: { $0.id == removed.id }) {
            playlistIndex = resolved
        } else {
            return
        }
        let previousOrder = playlistOrder
        playlistOrder.remove(at: playlistIndex)
        applySort()
        do {
            try await playlistService.removeTracks(playlistId: playlistId, indices: [playlistIndex])
        } catch {
            playlistOrder = previousOrder
            applySort()
            Logger.playlist.error("PlaylistDetailViewModel: remove track failed: \(error)")
            toastService.showError("Failed to remove track")
        }
    }

    func moveTracks(from source: IndexSet, to destination: Int) async {
        // Dragging writes a new playlist order to the server. Under a display sort the dragged
        // positions describe the sorted list, not the playlist, so the move is refused rather
        // than silently persisting the sort as the playlist's order.
        guard canReorder else { return }
        var savedOrder = playlistOrder
        playlistOrder.move(fromOffsets: source, toOffset: destination)
        applySort()
        // Each save replaces the whole list. Two in flight could land out of order, so a drag made
        // during a save only marks the order as changed and the running save goes round again.
        hasUnsavedMove = true
        guard !isSavingMove else { return }
        isSavingMove = true
        defer { isSavingMove = false }
        do {
            while hasUnsavedMove {
                hasUnsavedMove = false
                let order = playlistOrder
                try await playlistService.reorderTracks(playlistId: playlistId, orderedSongIds: order.map(\.id))
                savedOrder = order
                // The replace drops the playlist's description on the server; put it back. Inside the
                // loop, so that a move made during this request is saved too.
                if !hasUnsavedMove, let comment = playlistDetail?.comment, !comment.isEmpty {
                    try? await playlistService.updateDescription(id: playlistId, description: comment)
                }
            }
        } catch {
            hasUnsavedMove = false
            playlistOrder = savedOrder
            applySort()
            Logger.playlist.error("PlaylistDetailViewModel: reorder failed: \(error)")
            toastService.showError("Failed to reorder tracks")
        }
    }
}
