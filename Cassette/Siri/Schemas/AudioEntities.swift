// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AppIntents

// The shapes Siri AI knows music by, from iOS 27 and macOS 27. Each entity keeps the identifier
// `VoiceMediaItem` gives it, so both generations of Siri end up in the same place.

@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .audio.artist)
struct ArtistEntity {
    static let defaultQuery = ArtistEntityQuery()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .audio.album)
struct AlbumEntity {
    static let defaultQuery = AlbumEntityQuery()

    let id: String
    var title: String
    var artistName: String
    var artists: [ArtistEntity]
    var universalProductCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
    }
}

@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .audio.song)
struct SongEntity {
    static let defaultQuery = SongEntityQuery()

    let id: String
    var title: String
    var artistName: String
    var composerName: String?
    var albumTitle: String?
    var artists: [ArtistEntity]
    var album: AlbumEntity?
    var composers: [ArtistEntity]
    var internationalStandardRecordingCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
    }
}

@available(iOS 27.0, macOS 27.0, *)
@UnionValue
enum PlaylistOwner {
    case person(IntentPerson)
    case name(String)
}

/// A playlist, or anything else that plays as one: the favorites, a genre, a station, the whole library.
/// The schemas have no word for those.
@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .audio.playlist)
struct PlaylistEntity {
    static let defaultQuery = PlaylistEntityQuery()

    let id: String
    var title: String
    var owner: PlaylistOwner?
    var createdByMe: Bool?
    var curatedForMe: Bool?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

@available(iOS 27.0, macOS 27.0, *)
@UnionValue
enum AudioItem {
    case song(SongEntity)
    case album(AlbumEntity)
    case artist(ArtistEntity)
    case playlist(PlaylistEntity)
}

// MARK: - From Cassette's own items

/// Lets one query serve every kind of entity.
@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol VoiceMediaEntity: AppEntity where ID == String {
    /// Nil when the item is of another kind.
    init?(_ item: VoiceMediaItem)
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension ArtistEntity: VoiceMediaEntity {
    init?(_ item: VoiceMediaItem) {
        guard case .artist(let artist) = item else { return nil }
        id = item.identifier
        name = artist.title
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension AlbumEntity: VoiceMediaEntity {
    init?(_ item: VoiceMediaItem) {
        guard case .album(let album) = item else { return nil }
        id = item.identifier
        title = album.title
        artistName = album.artist ?? ""
        artists = []
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension SongEntity: VoiceMediaEntity {
    init?(_ item: VoiceMediaItem) {
        guard case .song(let song) = item else { return nil }
        let credited = song.artists?.map { VoiceMediaReference(id: $0.id, title: $0.name) }
            ?? [song.artistId.map { VoiceMediaReference(id: $0, title: song.artist ?? "") }].compactMap { $0 }
        id = item.identifier
        title = song.title
        artistName = song.artist ?? ""
        albumTitle = song.albumName
        artists = credited.compactMap { ArtistEntity(.artist($0)) }
        album = song.albumId.flatMap {
            AlbumEntity(.album(VoiceMediaReference(id: $0, title: song.albumName ?? "", artist: song.artist)))
        }
        composers = []
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension PlaylistEntity: VoiceMediaEntity {
    init?(_ item: VoiceMediaItem) {
        switch item {
        case .song, .album, .artist: return nil
        case .playlist, .station, .genre, .favorites, .shuffledLibrary, .resume, .similarToCurrent: break
        }
        id = item.identifier
        title = item.title
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension AudioItem {
    init?(_ item: VoiceMediaItem) {
        if let song = SongEntity(item) {
            self = .song(song)
        } else if let album = AlbumEntity(item) {
            self = .album(album)
        } else if let artist = ArtistEntity(item) {
            self = .artist(artist)
        } else if let playlist = PlaylistEntity(item) {
            self = .playlist(playlist)
        } else {
            return nil
        }
    }

    var identifier: String {
        switch self {
        case .song(let entity): entity.id
        case .album(let entity): entity.id
        case .artist(let entity): entity.id
        case .playlist(let entity): entity.id
        }
    }
}

// MARK: - Queries

// One per entity: App Intents refuses a generic query.

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct SongEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SongEntity] {
        try await VoiceEntityLookup.entities(for: identifiers)
    }

    func entities(matching string: String) async throws -> [SongEntity] {
        try await VoiceEntityLookup.entities(matching: string, kind: .song)
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct AlbumEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
        try await VoiceEntityLookup.entities(for: identifiers)
    }

    func entities(matching string: String) async throws -> [AlbumEntity] {
        try await VoiceEntityLookup.entities(matching: string, kind: .album)
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ArtistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
        try await VoiceEntityLookup.entities(for: identifiers)
    }

    func entities(matching string: String) async throws -> [ArtistEntity] {
        try await VoiceEntityLookup.entities(matching: string, kind: .artist)
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        try await VoiceEntityLookup.entities(for: identifiers)
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        try await VoiceEntityLookup.entities(matching: string, kind: .playlist)
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        try await VoiceMediaService.launched().allPlaylists().compactMap { PlaylistEntity(.playlist($0)) }
    }
}

@available(iOS 27.0, macOS 27.0, *)
private nonisolated enum VoiceEntityLookup {
    static func entities<Entity: VoiceMediaEntity>(for identifiers: [String]) async throws -> [Entity] {
        let service = try await VoiceMediaService.launched()
        var found: [Entity] = []
        for identifier in identifiers {
            // One deleted album must not take the others with it.
            guard let item = try? await service.namedItem(for: identifier), let entity = Entity(item) else { continue }
            found.append(entity)
        }
        return found
    }

    static func entities<Entity: VoiceMediaEntity>(
        matching text: String, kind: VoiceMediaRequest.Kind
    ) async throws -> [Entity] {
        do {
            return try await VoiceMediaService.launched()
                .find(VoiceMediaRequest(kind: kind, name: text))
                .compactMap { Entity($0) }
        } catch VoiceMediaError.notFound {
            return []
        }
    }
}
