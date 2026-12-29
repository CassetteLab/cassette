// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftData
import SwiftSonic
import Testing
@testable import Cassette

// MARK: - Stubs

@MainActor
private final class RecordingPlayer: PlayerServiceProtocol {
    let state = PlayerState()
    private(set) var calls: [String] = []
    private(set) var wasHandlingRequest = false

    func play(tracks: [DisplayableSong], startIndex: Int) async throws {
        calls.append("play \(tracks.map(\.id).joined(separator: ","))")
        state.queue = tracks
        wasHandlingRequest = VoiceMediaService.isHandlingRequest
    }
    func playShuffled(tracks: [DisplayableSong]) async throws { calls.append("shuffle \(tracks.map(\.id).sorted().joined(separator: ","))") }
    func resume() async { calls.append("resume") }
    func pause() async {}
    func stop() async {}
    func skipToNext() async throws {}
    func skipToPrevious() async throws {}
    func seek(to position: TimeInterval) async {}
    func setRepeatMode(_ mode: RepeatMode) async { calls.append("repeat \(mode)") }
    func toggleShuffle() async {}
    func appendToQueue(_ tracks: [DisplayableSong]) async {}
    func playNext(_ song: DisplayableSong) async {}
    func playNext(_ songs: [DisplayableSong]) async { calls.append("next \(songs.map(\.id).joined(separator: ","))") }
    func addToQueue(_ song: DisplayableSong) async {}
    func addToQueue(_ songs: [DisplayableSong]) async { calls.append("later \(songs.map(\.id).joined(separator: ","))") }
    func removeFromQueue(at index: Int) async {}
    func moveInQueue(fromIndex: Int, toIndex: Int) async {}
    func restoreSession() async {}
    func handleNetworkRestored() async {}
    func playRadio(_ station: InternetRadioStation) async throws {}
    func playSmartShuffle() async throws { calls.append("smart shuffle") }
    func toggleSmartShuffle() async throws {}
    func playInstantMix(from seed: InstantMixSeed, startingWith seedTrack: DisplayableSong?) async throws {
        calls.append("mix \(seedTrack?.id ?? "-")")
    }
    func setAutoExtendEnabled(_ enabled: Bool) async {}
    func setVolume(_ volume: Float) async {}
    func togglePlayPause() async {}
    func saveCurrentPosition() async {}
    func replayGainSettingsDidChange() async {}
    func crossfadeSettingsDidChange() async {}
    nonisolated func stopAudioEngineSync() {}
}

/// Fails every call but the mix.
@MainActor
private final class UnreachableLibrary: LibraryServiceProtocol {
    var similar: [DisplayableSong] = []

struct Unused: Error {}

    func coverArtURL(id: String, size: Int?) async -> URL? { nil }
    func streamURL(songId: String) async -> URL? { nil }
    func findArtist(byName name: String) async -> ArtistID3? { nil }
    func scrobble(songId: String, submission: Bool) async {}

    func artists() async throws -> [ArtistIndex] { throw Unused() }
    func artist(id: String) async throws -> ArtistID3 { throw Unused() }
    func album(id: String) async throws -> AlbumID3 { throw Unused() }
    func fetchAllTracks(forArtistID artistID: String) async throws -> [DisplayableSong] { throw Unused() }
    func playlists() async throws -> [Playlist] { throw Unused() }
    func playlist(id: String) async throws -> PlaylistWithSongs { throw Unused() }
    func search(_ query: String) async throws -> SearchResult3 { throw Unused() }
    func star(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw Unused() }
    func unstar(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw Unused() }
    func getStarred2() async throws -> Starred2 { throw Unused() }
    func recentlyAddedAlbums(size: Int) async throws -> [AlbumID3] { throw Unused() }
    func allAlbums() async throws -> [AlbumID3] { throw Unused() }
    func allSongs(offset: Int, count: Int) async throws -> [Song] { throw Unused() }
    func recentlyPlayedAlbums(size: Int) async throws -> [AlbumID3] { throw Unused() }
    func mostPlayedAlbums(size: Int) async throws -> [AlbumID3] { throw Unused() }
    func randomSongs(size: Int) async throws -> [Song] { throw Unused() }
    func songsByGenre(_ genre: String, count: Int) async throws -> [Song] { throw Unused() }
    func smartShuffleQueue(targetSize: Int) async throws -> [DisplayableSong] { throw Unused() }
    func similarBackfillQueue(targetSize: Int, excludedIds: Set<String>) async throws -> [DisplayableSong] { throw Unused() }
    func savePlayQueue(songIds: [String], currentIndex: Int, positionSeconds: Double) async throws { throw Unused() }
    func getPlayQueue() async throws -> SavedPlayQueue? { throw Unused() }
    func getArtistInfo(forArtistID artistID: String, count: Int) async throws -> ArtistInfo { throw Unused() }
    func getArtistMBID(forArtistID artistID: String) async throws -> String? { throw Unused() }
    func topSongs(artist: String, count: Int) async throws -> [DisplayableSong] { throw Unused() }
    func instantMix(from seed: InstantMixSeed, count: Int) async throws -> [DisplayableSong] {
        guard !similar.isEmpty else { throw Unused() }
        return similar
    }
}

@MainActor
private final class RecordingFavorites: FavoritesServiceProtocol {
    var ids: Set<String> = []
    private(set) var changes = 0
    var failure: (any Error)?

    func star(itemType: FavoriteType, itemId: String) async throws {
        if let failure { throw failure }
        changes += 1
        ids.insert("\(itemType.rawValue):\(itemId)")
    }
    func unstar(itemType: FavoriteType, itemId: String) async throws {
        if let failure { throw failure }
        changes += 1
        ids.remove("\(itemType.rawValue):\(itemId)")
    }
    func syncFromServer() async throws {}
    func isFavorite(itemType: FavoriteType, itemId: String) -> Bool { ids.contains("\(itemType.rawValue):\(itemId)") }
}

@MainActor
private final class IdleNowPlaying: NowPlayingServiceProtocol {
    func start() async {}
    func stop() async {}
    func setFavoritesService(_ service: any FavoritesServiceProtocol) async {}
    func setCurrentTrackFavorite(_ favorite: Bool) async throws -> String? { nil }
    func update(with snapshot: NowPlayingSnapshot) async {}
    func pushPosition(elapsed: TimeInterval, rate: Float, duration: TimeInterval) async {}
    func pushPlaybackRate(_ rate: Float) async {}
}

@MainActor
private final class NoRadio: RadioServiceProtocol {
    func listStations(forceRefresh: Bool) async throws -> [InternetRadioStation] { [] }
    func cachedStations() async -> [InternetRadioStation]? { nil }
    func clearCache() async {}
}

@MainActor
private final class NoPlaylists: PlaylistServiceProtocol {
    func listPlaylists() async throws -> [Playlist] { [] }
    func getPlaylist(id: String) async throws -> PlaylistWithSongs { throw URLError(.unknown) }
    @discardableResult
    func createPlaylist(name: String, description: String?) async throws -> PlaylistWithSongs { throw URLError(.unknown) }
    func renamePlaylist(id: String, newName: String) async throws {}
    func updateDescription(id: String, description: String) async throws {}
    func addTracks(playlistId: String, songs: [Song]) async throws {}
    func removeTracks(playlistId: String, indices: [Int]) async throws {}
    func reorderTracks(playlistId: String, orderedSongIds: [String]) async throws {}
    func deletePlaylist(id: String, purgeDownloads: Bool) async throws {}
}

// MARK: - Tests

/// The library stub fails every call, so whatever is found here came from the downloads: this is a
/// phone out of reach of its server.
@Suite("Voice media service")
@MainActor
struct VoiceMediaServiceTests {
    private let player = RecordingPlayer()
    private let favorites = RecordingFavorites()
    private let library = UnreachableLibrary()
    private let serverState = ServerState()
    private let container: ModelContainer
    private let service: VoiceMediaService
    private let song = DisplayableSong.voiceFixture("1", "Changes", artist: "David Bowie", album: "Hunky Dory")

    init() throws {
        container = try ModelContainer.cassette(inMemory: true)
        service = VoiceMediaService(
            player: player, library: library, radio: NoRadio(), playlists: NoPlaylists(),
            favorites: favorites, nowPlaying: IdleNowPlaying(), serverState: serverState, modelContainer: container
        )
    }

    private func signIn() {
        let config = ServerConfig(displayName: "Home", baseURL: "https://stub.example.com", username: "u")
        serverState.activeServer = ServerSnapshot(from: config)
    }

    private func download(_ id: String, _ title: String, track: Int) throws {
        let serverId = try #require(serverState.activeServer?.id)
        let entry = DownloadedTrack(
            songId: id, serverId: serverId, filePath: "\(id).mp3", fileSize: 1, mimeType: "audio/mpeg", title: title
        )
        entry.artist = "David Bowie"
        entry.artistId = "ar"
        entry.album = "Hunky Dory"
        entry.albumId = "al"
        entry.trackNumber = track
        container.mainContext.insert(entry)
        try container.mainContext.save()
    }

    @Test("Without a server, Siri is told to sign in")
    func notSignedIn() async {
        await #expect(throws: VoiceMediaError.notSignedIn) { try await service.find(VoiceMediaRequest()) }
        await #expect(throws: VoiceMediaError.notSignedIn) { try await service.find(query: "Changes") }
        await #expect(throws: VoiceMediaError.notSignedIn) { try await service.play(.shuffledLibrary) }
    }

    @Test("“Play some music” resumes what is paused, and picks something otherwise")
    func openEnded() async throws {
        signIn()
        #expect(try await service.find(VoiceMediaRequest()) == [.shuffledLibrary])
        player.state.queue = [song]
        player.state.playbackState = .paused
        #expect(try await service.find(VoiceMediaRequest()) == [.resume])
        player.state.playbackState = .playing
        #expect(try await service.find(VoiceMediaRequest()) == [.shuffledLibrary])
    }

    @Test("“This” is what is playing")
    func current() async throws {
        signIn()
        await #expect(throws: VoiceMediaError.nothingPlaying) {
            try await service.find(VoiceMediaRequest(refersToCurrent: true))
        }
        player.state.currentTrack = song
        #expect(try await service.find(VoiceMediaRequest(refersToCurrent: true)) == [.song(song)])
        let album = try await service.find(VoiceMediaRequest(kind: .album, refersToCurrent: true))
        #expect(album.first?.identifier == "album|al-Hunky Dory")
    }

    @Test("An unreachable server falls back on the downloads")
    func fallsBack() async throws {
        signIn()
        try download("1", "Changes", track: 1)
        try download("2", "Life on Mars?", track: 4)
        #expect(try await service.find(query: "Life on Mars").first?.identifier == "song|2")
        await #expect(throws: VoiceMediaError.notFound) { try await service.find(query: "Yellow Submarine") }
    }

    @Test("Nothing downloaded and no server says so, without the server's address")
    func nothingAvailable() async {
        signIn()
        await #expect(throws: VoiceMediaError.serverUnavailable) { try await service.find(query: "Changes") }
    }

    @Test("An album plays in order, an artist shuffled, unless said otherwise")
    func order() async throws {
        signIn()
        serverState.isNetworkAvailable = false
        try download("2", "Life on Mars?", track: 4)
        try download("1", "Changes", track: 1)
        let album = VoiceMediaItem.album(VoiceMediaReference(id: "al", title: "Hunky Dory"))
        let artist = VoiceMediaItem.artist(VoiceMediaReference(id: "ar", title: "David Bowie"))
        try await service.play(album)
        #expect(player.wasHandlingRequest)
        try await service.play(artist)
        try await service.play(album, options: VoicePlaybackOptions(shuffled: true, repeatMode: .all))
        try await service.play(album, options: VoicePlaybackOptions(position: .next))
        try await service.play(album, options: VoicePlaybackOptions(position: .later))
        #expect(player.calls == ["play 1,2", "shuffle 1,2", "shuffle 1,2", "repeat all", "next 1,2", "later 1,2"])
        #expect(!VoiceMediaService.isHandlingRequest)
    }

    @Test("One song goes on with others like it")
    func songMix() async throws {
        signIn()
        library.similar = [song, .voiceFixture("2", "Life on Mars?"), .voiceFixture("3", "Heroes")]
        try await service.play(.song(song))
        await service.followUp?.value
        #expect(player.calls == ["play 1", "later 2,3"])
    }

    @Test("Music started since is left alone")
    func songMixTooLate() async throws {
        signIn()
        library.similar = [.voiceFixture("2", "Life on Mars?")]
        try await service.play(.song(song))
        player.state.queue = [.voiceFixture("9", "So What")]
        await service.followUp?.value
        #expect(player.calls == ["play 1"])
    }

    @Test("Liking twice stores one favorite, and disliking takes it out")
    func favorite() async throws {
        signIn()
        player.state.currentTrack = song
        #expect(try await service.setFavorite(true) == .song(song))
        try await service.setFavorite(true)
        #expect(favorites.ids == ["song:1"])
        #expect(favorites.changes == 1)
        try await service.setFavorite(false)
        #expect(favorites.ids.isEmpty)
        try await service.setFavorite(true, item: .album(VoiceMediaReference(id: "al", title: "")))
        #expect(favorites.ids == ["album:al"])
    }

    @Test("A favorite that cannot be saved is reported, not claimed")
    func favoriteFailure() async {
        signIn()
        await #expect(throws: VoiceMediaError.nothingPlaying) { try await service.setFavorite(true) }
        player.state.currentTrack = song
        favorites.failure = URLError(.cannotConnectToHost)
        await #expect(throws: VoiceMediaError.serverUnavailable) { try await service.setFavorite(true) }
        await #expect(throws: VoiceMediaError.notSupported) { try await service.setFavorite(true, item: .genre("Rock")) }
    }
}

@Suite("Voice deadline")
struct VoiceDeadlineTests {
    @Test("Answers with the work when it is done in time")
    func inTime() async throws {
        let value = try await VoiceDeadline.run(.seconds(1), sleep: { _ in try await Self.forever() }) { 42 }
        #expect(value == 42)
    }

    @Test("Stops waiting for work that never ends")
    func late() async {
        await #expect(throws: CassetteError.self) {
            try await VoiceDeadline.run(.seconds(1), sleep: { _ in }) { try await Self.forever() }
        }
    }

    @Test("An error comes through as it is")
    func failure() async {
        await #expect(throws: VoiceMediaError.notFound) {
            try await VoiceDeadline.run(.seconds(1), sleep: { _ in try await Self.forever() }) {
                throw VoiceMediaError.notFound
            }
        }
    }

    /// Waits until cancelled.
    private static func forever() async throws {
        let never = AsyncStream<Void> { _ in }
        for await _ in never {}
        throw CancellationError()
    }
}
