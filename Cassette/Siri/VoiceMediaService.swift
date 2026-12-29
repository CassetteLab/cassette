// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import OSLog
import SwiftData
import SwiftSonic

/// Why a spoken request could not be carried out. Never carries the original error, which may hold the
/// server's address: Siri would read it out loud.
nonisolated enum VoiceMediaError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case notSignedIn
    case notFound
    case nothingPlaying
    case notSupported
    case serverUnavailable

    /// What Siri says.
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notSignedIn: "Connect Cassette to your server first."
        case .notFound: "I couldn't find that in your library."
        case .nothingPlaying: "No song is playing in Cassette."
        case .notSupported: "Cassette can't do that."
        case .serverUnavailable: "Your server could not be reached."
        }
    }
}

/// How a spoken request wants to be played.
nonisolated struct VoicePlaybackOptions: Sendable, Equatable {
    enum Position: Sendable { case now, next, later }

    /// Nil when the listener said nothing about it.
    var shuffled: Bool?
    var repeatMode: RepeatMode?
    var position: Position = .now
}

/// Finds, plays and marks music for Siri, whichever Siri is asking.
@MainActor
final class VoiceMediaService {
    /// True while a request from Siri runs, so that its playback is not mistaken for a choice made by hand.
    @TaskLocal nonisolated static var isHandlingRequest = false

    private static let topSongCount = 50
    private nonisolated static let similarSongCount = 50
    /// Leaves Siri enough of its own patience to fall back on the downloads and still answer.
    private static let serverLimit: Duration = .seconds(5)

    private let player: any PlayerServiceProtocol
    private let library: any LibraryServiceProtocol
    private let radio: any RadioServiceProtocol
    private let playlists: any PlaylistServiceProtocol
    private let favorites: any FavoritesServiceProtocol
    private let nowPlaying: any NowPlayingServiceProtocol
    private let serverState: ServerState
    private let modelContainer: ModelContainer

    /// The queue being filled behind a song asked for by name. Kept so that tests can wait for it.
    private(set) var followUp: Task<Void, Never>?

    init(
        player: any PlayerServiceProtocol,
        library: any LibraryServiceProtocol,
        radio: any RadioServiceProtocol,
        playlists: any PlaylistServiceProtocol,
        favorites: any FavoritesServiceProtocol,
        nowPlaying: any NowPlayingServiceProtocol,
        serverState: ServerState,
        modelContainer: ModelContainer
    ) {
        self.player = player
        self.library = library
        self.radio = radio
        self.playlists = playlists
        self.favorites = favorites
        self.nowPlaying = nowPlaying
        self.serverState = serverState
        self.modelContainer = modelContainer
    }

    convenience init(container: AppContainer) {
        self.init(
            player: container.playerService,
            library: container.libraryService,
            radio: container.radioService,
            playlists: container.playlistService,
            favorites: container.favoritesService,
            nowPlaying: container.nowPlayingService,
            serverState: container.serverState,
            modelContainer: container.modelContainer
        )
    }

    /// The service of the running app. Siri may be what launched it, so this waits for the saved server
    /// and queue: before them there is nothing to search and nothing to resume.
    static func launched() async throws -> VoiceMediaService {
        guard let container = await AppContainer.launched() else { throw VoiceMediaError.serverUnavailable }
        await AppContainer.sessionRestored()
        return VoiceMediaService(container: container)
    }

    // MARK: - Finding

    /// The items a request most likely means, best first. Never empty: finding nothing is an error.
    func find(_ request: VoiceMediaRequest) async throws -> [VoiceMediaItem] {
        if request.refersToCurrent { return [try current(request.kind)] }
        if request.isOpenEnded {
            _ = try activeServer()
            return [canResume && request.kind == .any ? .resume : .shuffledLibrary]
        }
        return try await searching { try await VoiceMediaFinder(catalog: $0).find(request) }
    }

    func find(query: String) async throws -> [VoiceMediaItem] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return try await find(VoiceMediaRequest())
        }
        return try await searching { try await VoiceMediaFinder(catalog: $0).find(query: query) }
    }

    /// What an identifier handed out earlier points to.
    func item(for identifier: String, title: String = "") async throws -> VoiceMediaItem {
        switch VoiceMediaItem.pointer(from: identifier, title: title) {
        case .item(let item): return item
        case .song(let id):
            if let playing = player.state.queue.first(where: { $0.id == id }) { return .song(playing) }
            return .song(try await fromCatalog { try await $0.song(id: id) })
        case nil: throw VoiceMediaError.notFound
        }
    }

    /// The same, with its name looked up when the identifier came alone.
    func namedItem(for identifier: String) async throws -> VoiceMediaItem {
        let item = try await item(for: identifier)
        return try await fromCatalog { try await $0.named(item) }
    }

    func allPlaylists() async throws -> [VoiceMediaReference] {
        try await fromCatalog { try await $0.playlists() }
    }

    /// Something is loaded, but not playing: "play" means that, not a new selection.
    private var canResume: Bool {
        let state = player.state
        return !state.queue.isEmpty && state.currentRadio == nil && state.playbackState != .playing
    }

    private func current(_ kind: VoiceMediaRequest.Kind) throws -> VoiceMediaItem {
        guard player.state.currentRadio == nil, let song = player.state.currentTrack else {
            throw VoiceMediaError.nothingPlaying
        }
        switch kind {
        case .album:
            guard let id = song.albumId else { throw VoiceMediaError.notFound }
            return .album(VoiceMediaReference(id: id, title: song.albumName ?? song.title, artist: song.artist))
        case .artist:
            guard let id = song.artistId else { throw VoiceMediaError.notFound }
            return .artist(VoiceMediaReference(id: id, title: song.artist ?? song.title))
        case .station:
            return .similarToCurrent
        case .any, .song, .playlist:
            return .song(song)
        }
    }

    // MARK: - Playing

    func play(_ item: VoiceMediaItem, options: VoicePlaybackOptions = VoicePlaybackOptions()) async throws {
        _ = try activeServer()
        try await Self.$isHandlingRequest.withValue(true) {
            do {
                try await start(item, options: options)
            } catch let error as VoiceMediaError {
                throw error
            } catch {
                Logger.siri.error("Playback asked through Siri failed: \(String(describing: type(of: error)), privacy: .public)")
                throw VoiceMediaError.serverUnavailable
            }
            if let mode = options.repeatMode { await player.setRepeatMode(mode) }
        }
    }

    private func start(_ item: VoiceMediaItem, options: VoicePlaybackOptions) async throws {
        switch item {
        case .resume:
            await player.resume()
        case .shuffledLibrary:
            try await player.playSmartShuffle()
        case .similarToCurrent:
            guard let song = player.state.currentTrack else { throw VoiceMediaError.nothingPlaying }
            try await player.playInstantMix(from: .song(id: song.id), startingWith: song)
        case .station(let reference):
            guard let station = try await radio.listStations(forceRefresh: false).first(where: { $0.id == reference.id })
            else { throw VoiceMediaError.notFound }
            try await player.playRadio(station)
        case .song(let song) where options.position == .now && serverState.isOnline && options.repeatMode == nil:
            try await player.play(tracks: [song], startIndex: 0)
            followUp = Task { await Self.queueSimilar(to: song, player: player, library: library) }
        case .song, .album, .artist, .playlist, .genre, .favorites:
            try await startTracks(of: item, options: options)
        }
    }

    /// Adds music like `song` behind it: one song and then silence is not what anyone asks for.
    ///
    /// Not an Instant Mix, which turns endless play on for good. Nobody asked for that by naming a song.
    private static func queueSimilar(
        to song: DisplayableSong, player: any PlayerServiceProtocol, library: any LibraryServiceProtocol
    ) async {
        // Building the mix can take half a minute, and the listener may have locked the phone since.
        let similar = await BackgroundActivity.run("siri-similar") { () -> [DisplayableSong] in
            if let mix = try? await library.instantMix(from: .song(id: song.id), count: similarSongCount), mix.contains(where: { $0.id != song.id }) {
                return mix
            }
            guard let artistId = song.artistId else { return [] }
            return ((try? await library.fetchAllTracks(forArtistID: artistId)) ?? []).shuffled()
        }
        // Whatever was started or queued meanwhile, by hand or by endless play, wins.
        guard player.state.currentRadio == nil, player.state.queue.map(\.id) == [song.id] else { return }
        let others = similar.filter { $0.id != song.id }
        if !others.isEmpty { await player.addToQueue(others) }
    }

    private func startTracks(of item: VoiceMediaItem, options: VoicePlaybackOptions) async throws {
        let (tracks, isOrdered) = try await selection(of: item)
        guard !tracks.isEmpty else { throw VoiceMediaError.notFound }
        let shuffled = options.shuffled ?? !isOrdered
        switch options.position {
        case .now where shuffled: try await player.playShuffled(tracks: tracks)
        case .now: try await player.play(tracks: tracks, startIndex: 0)
        case .next: await player.playNext(shuffled ? tracks.shuffled() : tracks)
        case .later: await player.addToQueue(shuffled ? tracks.shuffled() : tracks)
        }
    }

    /// The songs of an item, and whether their order means something. An album is told from start to end;
    /// a genre or a pile of favorites comes in whatever order the server had it.
    private func selection(of item: VoiceMediaItem) async throws -> (tracks: [DisplayableSong], isOrdered: Bool) {
        if case .artist(let artist) = item, serverState.isOnline {
            let top = await topSongs(of: artist)
            // Fewer than a handful means the server knows little about them, not that they made four songs.
            if top.count >= 5 { return (top, true) }
        }
        let tracks = try await fromCatalog { try await $0.tracks(of: item) }
        switch item {
        case .artist, .genre, .favorites: return (tracks, false)
        default: return (tracks, true)
        }
    }

    private func topSongs(of artist: VoiceMediaReference) async -> [DisplayableSong] {
        var name = artist.title
        if name.isEmpty { name = (try? await library.artist(id: artist.id).name) ?? "" }
        guard !name.isEmpty else { return [] }
        return (try? await library.topSongs(artist: name, count: Self.topSongCount)) ?? []
    }

    // MARK: - Favorites and playlists

    /// Marks an item as a favorite or takes the mark off. `nil` is what is playing now.
    ///
    /// Returns the item, for Siri to name.
    @discardableResult
    func setFavorite(_ favorite: Bool, item: VoiceMediaItem? = nil) async throws -> VoiceMediaItem {
        let item = try item ?? current(.any)
        let target: (type: FavoriteType, id: String)
        switch item {
        case .song(let song): target = (.song, song.id)
        case .album(let album): target = (.album, album.id)
        case .artist(let artist): target = (.artist, artist.id)
        default: throw VoiceMediaError.notSupported
        }
        do {
            if target.type == .song, player.state.currentRadio == nil, player.state.currentTrack?.id == target.id {
                // This path also refreshes the heart on the lock screen.
                if try await nowPlaying.setCurrentTrackFavorite(favorite) != nil { return item }
            }
            // Already as asked: starring twice would only store the same favorite again.
            guard favorites.isFavorite(itemType: target.type, itemId: target.id) != favorite else { return item }
            if favorite {
                try await favorites.star(itemType: target.type, itemId: target.id)
            } else {
                try await favorites.unstar(itemType: target.type, itemId: target.id)
            }
        } catch {
            throw VoiceMediaError.serverUnavailable
        }
        return item
    }

    func playlist(named name: String) async throws -> VoiceMediaReference {
        let library = library, radio = radio
        // Adding is a change on the server: the downloads have nothing to offer here.
        let found = try await guarded {
            try await VoiceMediaFinder(catalog: ServerVoiceCatalog(library: library, radio: radio)).playlist(named: name)
        }
        guard let found else { throw VoiceMediaError.notFound }
        return found
    }

    func add(_ item: VoiceMediaItem, toPlaylist id: String) async throws {
        let library = library, playlists = playlists
        try await guarded {
            let songs: [Song]
            switch item {
            case .song(let song): songs = [try await library.song(id: song.id)]
            case .album(let album): songs = try await library.album(id: album.id).song ?? []
            default: throw VoiceMediaError.notSupported
            }
            guard !songs.isEmpty else { throw VoiceMediaError.notFound }
            try await playlists.addTracks(playlistId: id, songs: songs)
        }
    }

    // MARK: - Catalogs

    private func activeServer() throws -> UUID {
        guard let id = serverState.activeServer?.id else { throw VoiceMediaError.notSignedIn }
        return id
    }

    private func searching(
        _ search: @escaping @Sendable (any VoiceCatalog) async throws -> [VoiceMediaItem]
    ) async throws -> [VoiceMediaItem] {
        let found = try await fromCatalog(search)
        guard !found.isEmpty else { throw VoiceMediaError.notFound }
        return found
    }

    /// Asks the server, or this device when the server is out of reach.
    private func fromCatalog<T: Sendable>(
        _ read: @escaping @Sendable (any VoiceCatalog) async throws -> T
    ) async throws -> T {
        let serverId = try activeServer()
        if serverState.isOnline {
            let catalog = ServerVoiceCatalog(library: library, radio: radio)
            do {
                return try await VoiceDeadline.run(Self.serverLimit) { try await read(catalog) }
            } catch {
                Logger.siri.notice("Server unavailable for a Siri request, trying the downloads: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        let downloads = DownloadsVoiceCatalog.load(from: modelContainer.mainContext, serverId: serverId)
        guard !downloads.songs.isEmpty else { throw VoiceMediaError.serverUnavailable }
        do {
            return try await read(downloads)
        } catch {
            throw VoiceMediaError.notFound
        }
    }

    private func guarded<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        _ = try activeServer()
        do {
            return try await VoiceDeadline.run(Self.serverLimit, operation: operation)
        } catch let error as VoiceMediaError {
            throw error
        } catch {
            throw VoiceMediaError.serverUnavailable
        }
    }
}
