// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic
import Testing
@testable import Cassette

@MainActor
private final class PlaylistServiceStub: PlaylistServiceProtocol {
    var present: [String] = []
    private(set) var added: [[String]] = []

    func listPlaylists() async throws -> [Playlist] { [] }
    func getPlaylist(id: String) async throws -> PlaylistWithSongs {
        PlaylistWithSongs(id: id, name: "P", songCount: present.count, duration: 0, entry: present.map { Song(id: $0, title: $0) })
    }
    @discardableResult
    func createPlaylist(name: String, description: String?) async throws -> PlaylistWithSongs { throw URLError(.unknown) }
    func renamePlaylist(id: String, newName: String) async throws {}
    func updateDescription(id: String, description: String) async throws {}
    func addTracks(playlistId: String, songs: [Song]) async throws { added.append(songs.map(\.id)) }
    func removeTracks(playlistId: String, indices: [Int]) async throws {}
    func reorderTracks(playlistId: String, orderedSongIds: [String]) async throws {}
    func deletePlaylist(id: String, purgeDownloads: Bool) async throws {}
}

@Suite("Add an album to a playlist")
@MainActor
struct AddToPlaylistViewModelTests {
    private let playlist = Playlist(id: "p", name: "P", songCount: 0, duration: 0)
    private let album = ["a", "b", "c"].map { DisplayableSong(from: Song(id: $0, title: $0)) }

    private func make(present: [String]) -> (AddToPlaylistViewModel, PlaylistServiceStub) {
        let service = PlaylistServiceStub()
        service.present = present
        return (AddToPlaylistViewModel(songs: album, playlistService: service, toastService: ToastService()), service)
    }

    @Test("adds every song in order, leaving out those already there")
    func addsMissing() async {
        let (vm, service) = make(present: ["b"])
        #expect(await vm.checkAndAdd(to: playlist) == .added)
        #expect(service.added == [["a", "c"]])
    }

    @Test("asks before adding an album that is already there whole, then adds it all")
    func wholeAlbumPresent() async {
        let (vm, service) = make(present: ["c", "b", "a"])
        #expect(await vm.checkAndAdd(to: playlist) == .duplicate)
        #expect(service.added.isEmpty)
        #expect(await vm.forceAdd(to: playlist))
        #expect(service.added == [["a", "b", "c"]])
    }
}
