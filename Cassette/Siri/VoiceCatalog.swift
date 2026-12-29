// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftData
import SwiftSonic

/// Where the music asked for by voice is looked up: the server, or this device without it.
nonisolated protocol VoiceCatalog: Sendable {
    func search(_ text: String) async throws -> VoiceSearchResults
    func playlists() async throws -> [VoiceMediaReference]
    func artists() async throws -> [VoiceMediaReference]
    func stations() async throws -> [VoiceMediaReference]
    func genres() async throws -> [String]
    func newestAlbums(byArtist artistId: String?) async throws -> [VoiceMediaReference]

    func song(id: String) async throws -> DisplayableSong
    /// The item with the name it has today: an identifier kept by Siri carries none.
    func named(_ item: VoiceMediaItem) async throws -> VoiceMediaItem
    /// The songs behind an item, in their own order.
    func tracks(of item: VoiceMediaItem) async throws -> [DisplayableSong]
}

nonisolated struct VoiceSearchResults: Sendable {
    var songs: [DisplayableSong] = []
    var albums: [VoiceMediaReference] = []
    var artists: [VoiceMediaReference] = []
}

// MARK: - Server

nonisolated struct ServerVoiceCatalog: VoiceCatalog {
    let library: any LibraryServiceProtocol
    let radio: any RadioServiceProtocol

    /// Long enough for an evening, short enough to answer before Siri gives up.
    private static let genreTrackCount = 100

    func search(_ text: String) async throws -> VoiceSearchResults {
        let result = try await library.search(text)
        return VoiceSearchResults(
            songs: (result.song ?? []).map { DisplayableSong(from: $0) },
            albums: (result.album ?? []).map(Self.reference),
            artists: (result.artist ?? []).map(Self.reference)
        )
    }

    func playlists() async throws -> [VoiceMediaReference] {
        try await library.playlists().map { VoiceMediaReference(id: $0.id, title: $0.name) }
    }

    func artists() async throws -> [VoiceMediaReference] {
        try await library.artists().flatMap(\.artist).map(Self.reference)
    }

    func stations() async throws -> [VoiceMediaReference] {
        try await radio.listStations(forceRefresh: false).map { VoiceMediaReference(id: $0.id, title: $0.name) }
    }

    func genres() async throws -> [String] {
        try await library.genres().map(\.value)
    }

    func newestAlbums(byArtist artistId: String?) async throws -> [VoiceMediaReference] {
        guard let artistId else { return try await library.recentlyAddedAlbums(size: 10).map(Self.reference) }
        return (try await library.artist(id: artistId).album ?? [])
            .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            .map(Self.reference)
    }

    func song(id: String) async throws -> DisplayableSong {
        DisplayableSong(from: try await library.song(id: id))
    }

    func named(_ item: VoiceMediaItem) async throws -> VoiceMediaItem {
        switch item {
        case .album(let album): return .album(Self.reference(try await library.album(id: album.id)))
        case .artist(let artist): return .artist(Self.reference(try await library.artist(id: artist.id)))
        case .playlist(let playlist):
            guard let found = try await playlists().first(where: { $0.id == playlist.id }) else { throw VoiceMediaError.notFound }
            return .playlist(found)
        case .station(let station):
            guard let found = try await stations().first(where: { $0.id == station.id }) else { throw VoiceMediaError.notFound }
            return .station(found)
        case .song, .genre, .favorites, .shuffledLibrary, .resume, .similarToCurrent:
            return item
        }
    }

    func tracks(of item: VoiceMediaItem) async throws -> [DisplayableSong] {
        switch item {
        case .song(let song):
            return [song]
        case .album(let album):
            return (try await library.album(id: album.id).song ?? []).map { DisplayableSong(from: $0) }
        case .artist(let artist):
            return try await library.fetchAllTracks(forArtistID: artist.id)
        case .playlist(let playlist):
            return (try await library.playlist(id: playlist.id).entry ?? []).map { DisplayableSong(from: $0) }
        case .genre(let genre):
            return try await library.songsByGenre(genre, count: Self.genreTrackCount).map { DisplayableSong(from: $0) }
        case .favorites:
            return (try await library.getStarred2().song ?? []).map { DisplayableSong(from: $0) }
        case .station, .shuffledLibrary, .resume, .similarToCurrent:
            return []
        }
    }

    private static func reference(_ album: AlbumID3) -> VoiceMediaReference {
        VoiceMediaReference(id: album.id, title: album.name, artist: album.artist)
    }

    private static func reference(_ artist: ArtistID3) -> VoiceMediaReference {
        VoiceMediaReference(id: artist.id, title: artist.name)
    }
}

// MARK: - Downloads

/// What this device holds, read once: the car park and the plane have no server to ask.
nonisolated struct DownloadsVoiceCatalog: VoiceCatalog {
    struct Playlist: Sendable {
        let id: String
        let name: String
        let songIds: [String]
    }

    let songs: [DisplayableSong]
    var savedPlaylists: [Playlist] = []
    var favoriteSongIds: Set<String> = []

    @MainActor
    static func load(from context: ModelContext, serverId: UUID) -> DownloadsVoiceCatalog {
        let tracks = (try? context.fetch(FetchDescriptor<DownloadedTrack>(
            predicate: #Predicate { $0.serverId == serverId }, sortBy: [SortDescriptor(\.title)]
        ))) ?? []
        let playlists = (try? context.fetch(FetchDescriptor<DownloadedPlaylist>(
            predicate: #Predicate { $0.serverId == serverId }
        ))) ?? []
        let songType = FavoriteType.song.rawValue
        let favorites = (try? context.fetch(FetchDescriptor<FavoriteRecord>(
            predicate: #Predicate { $0.serverId == serverId && $0.itemType == songType }
        ))) ?? []
        return DownloadsVoiceCatalog(
            songs: tracks.map { DisplayableSong(from: $0) },
            savedPlaylists: playlists.map { Playlist(id: $0.playlistId, name: $0.name, songIds: $0.songIds) },
            favoriteSongIds: Set(favorites.map(\.itemId))
        )
    }

    /// Everything, for the finder to rank: there is no index to ask here, and no network to spare.
    func search(_ text: String) async throws -> VoiceSearchResults {
        VoiceSearchResults(songs: songs, albums: albums, artists: try await artists())
    }

    func playlists() async throws -> [VoiceMediaReference] {
        savedPlaylists.map { VoiceMediaReference(id: $0.id, title: $0.name) }
    }

    func artists() async throws -> [VoiceMediaReference] {
        unique(songs.compactMap { song in
            guard let id = song.artistId, let name = song.artist else { return nil }
            return VoiceMediaReference(id: id, title: name)
        })
    }

    func stations() async throws -> [VoiceMediaReference] { [] }

    func genres() async throws -> [String] {
        Array(Set(songs.compactMap(\.genre))).sorted()
    }

    /// Release dates are not kept with a download, so "the latest" has no answer here.
    func newestAlbums(byArtist artistId: String?) async throws -> [VoiceMediaReference] { [] }

    func song(id: String) async throws -> DisplayableSong {
        guard let song = songs.first(where: { $0.id == id }) else { throw CassetteError.offlineUnavailable(songId: id) }
        return song
    }

    func named(_ item: VoiceMediaItem) async throws -> VoiceMediaItem {
        func first(_ id: String, in references: [VoiceMediaReference]) throws -> VoiceMediaReference {
            guard let found = references.first(where: { $0.id == id }) else { throw VoiceMediaError.notFound }
            return found
        }
        switch item {
        case .album(let album): return .album(try first(album.id, in: albums))
        case .artist(let artist): return .artist(try first(artist.id, in: try await artists()))
        case .playlist(let playlist): return .playlist(try first(playlist.id, in: try await playlists()))
        case .station: throw VoiceMediaError.notFound
        case .song, .genre, .favorites, .shuffledLibrary, .resume, .similarToCurrent: return item
        }
    }

    func tracks(of item: VoiceMediaItem) async throws -> [DisplayableSong] {
        switch item {
        case .song(let song):
            return songs.filter { $0.id == song.id }
        case .album(let album):
            return songs.filter { $0.albumId == album.id }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
        case .artist(let artist):
            return songs.filter { $0.artistId == artist.id }
        case .playlist(let playlist):
            let byId = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return savedPlaylists.first { $0.id == playlist.id }?.songIds.compactMap { byId[$0] } ?? []
        case .genre(let genre):
            return songs.filter { $0.genre == genre }
        case .favorites:
            return songs.filter { favoriteSongIds.contains($0.id) }
        case .station, .shuffledLibrary, .resume, .similarToCurrent:
            return []
        }
    }

    private var albums: [VoiceMediaReference] {
        unique(songs.compactMap { song in
            guard let id = song.albumId, let name = song.albumName else { return nil }
            return VoiceMediaReference(id: id, title: name, artist: song.artist)
        })
    }

    private func unique(_ references: [VoiceMediaReference]) -> [VoiceMediaReference] {
        var seen: Set<String> = []
        return references.filter { seen.insert($0.id).inserted }
    }
}
