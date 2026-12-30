// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftSonic
@testable import Cassette

@MainActor
private final class HomeLibraryStub: LibraryServiceProtocol {
    func recentlyAddedAlbums(size: Int) async throws -> [AlbumID3] { [AlbumID3(id: "added", name: "Added", songCount: 1, duration: 60)] }
    func mostPlayedAlbums(size: Int) async throws -> [AlbumID3] { [AlbumID3(id: "most", name: "Most", songCount: 1, duration: 60)] }
    func playlists() async throws -> [Playlist] { [] }
    func getStarred2() async throws -> Starred2 { throw URLError(.unknown) }

    func artists() async throws -> [ArtistIndex] { throw URLError(.unknown) }
    func artist(id: String) async throws -> ArtistID3 { throw URLError(.unknown) }
    func album(id: String) async throws -> AlbumID3 { throw URLError(.unknown) }
    func fetchAllTracks(forArtistID artistID: String) async throws -> [DisplayableSong] { throw URLError(.unknown) }
    func playlist(id: String) async throws -> PlaylistWithSongs { throw URLError(.unknown) }
    func search(_ query: String) async throws -> SearchResult3 { throw URLError(.unknown) }
    func coverArtURL(id: String, size: Int?) async -> URL? { nil }
    func streamURL(songId: String) async -> URL? { nil }
    func star(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw URLError(.unknown) }
    func unstar(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw URLError(.unknown) }
    func allAlbums() async throws -> [AlbumID3] { throw URLError(.unknown) }
    func allSongs(offset: Int, count: Int) async throws -> [Song] { [] }
    func scrobble(songId: String, submission: Bool) async {}
    func recentlyPlayedAlbums(size: Int) async throws -> [AlbumID3] { throw URLError(.unknown) }
    func randomSongs(size: Int) async throws -> [Song] { throw URLError(.unknown) }
    func songsByGenre(_ genre: String, count: Int) async throws -> [Song] { [] }
    func smartShuffleQueue(targetSize: Int) async throws -> [DisplayableSong] { throw URLError(.unknown) }
    func similarBackfillQueue(targetSize: Int, excludedIds: Set<String>) async throws -> [DisplayableSong] { throw URLError(.unknown) }
    func savePlayQueue(songIds: [String], currentIndex: Int, positionSeconds: Double) async throws { throw URLError(.unknown) }
    func getPlayQueue() async throws -> SavedPlayQueue? { nil }
    func getArtistInfo(forArtistID artistID: String, count: Int) async throws -> ArtistInfo { throw URLError(.unknown) }
    func getArtistMBID(forArtistID artistID: String) async throws -> String? { nil }
    func findArtist(byName name: String) async -> ArtistID3? { nil }
    func topSongs(artist: String, count: Int) async throws -> [DisplayableSong] { throw URLError(.unknown) }
    func instantMix(from seed: InstantMixSeed, count: Int) async throws -> [DisplayableSong] { throw URLError(.unknown) }
}

@MainActor
@Suite("Home albums")
struct HomeViewModelTests {
    /// Only fails in an optimized build: `-configuration Release ENABLE_TESTABILITY=YES`.
    @Test("each list lands in its own section")
    func sections() async {
        let vm = HomeViewModel(libraryService: HomeLibraryStub())
        await vm.load([.pinned, .library, .recentlyAdded, .mostPlayed])
        #expect(vm.albums.mapValues { $0.map(\.id) } == [.recentlyAdded: ["added"], .mostPlayed: ["most"]])
        #expect(vm.error == nil)
        #expect(!vm.isLoading)
    }

    @Test("a section that fails leaves the others alone and reports why")
    func failure() async {
        let vm = HomeViewModel(libraryService: HomeLibraryStub())
        await vm.load([.recentlyAdded, .recentlyPlayed])
        #expect(vm.albums.mapValues { $0.map(\.id) } == [.recentlyAdded: ["added"]])
        #expect(vm.error != nil)
    }
}
