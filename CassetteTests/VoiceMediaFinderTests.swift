// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Testing
@testable import Cassette

nonisolated extension DisplayableSong {
    static func voiceFixture(
        _ id: String, _ title: String, artist: String? = nil, album: String? = nil, genre: String? = nil, track: Int? = nil
    ) -> DisplayableSong {
        DisplayableSong(
            id: id, title: title, artist: artist, albumId: album.map { "al-\($0)" }, albumName: album,
            artistId: artist.map { "ar-\($0)" }, genre: genre, duration: 180, trackNumber: track, isDownloaded: true,
            coverArtId: nil, audioFormat: nil, replayGainTrackGain: nil, replayGainTrackPeak: nil,
            replayGainAlbumGain: nil, replayGainAlbumPeak: nil, replayGainBaseGain: nil, replayGainFallbackGain: nil
        )
    }
}

@Suite("Voice media finder")
struct VoiceMediaFinderTests {
    /// The downloads catalog answers from memory, so it stands in for any library.
    private let finder = VoiceMediaFinder(catalog: DownloadsVoiceCatalog(
        songs: [
            .voiceFixture("1", "Changes", artist: "David Bowie", album: "Hunky Dory", genre: "Rock", track: 1),
            .voiceFixture("2", "Life on Mars?", artist: "David Bowie", album: "Hunky Dory", genre: "Rock", track: 4),
            .voiceFixture("3", "Hello", artist: "Adele", album: "25", genre: "Pop"),
            .voiceFixture("4", "Hello", artist: "Lionel Richie", album: "Can't Slow Down", genre: "Soul"),
            .voiceFixture("5", "Queen", artist: "Perfume Genius", album: "Too Bright", genre: "Pop"),
            .voiceFixture("6", "Bohemian Rhapsody (Remastered 2011)", artist: "Queen", album: "A Night at the Opera", genre: "Rock"),
            .voiceFixture("7", "Stand by Me", artist: "Ben E. King", album: "Don't Play That Song!", genre: "Soul"),
            .voiceFixture("8", "So What", artist: "Miles Davis", album: "Kind of Blue", genre: "Cool Jazz"),
            .voiceFixture("9", "Weightless", artist: "Marconi Union", album: "Weightless", genre: "Ambient"),
        ],
        savedPlaylists: [.init(id: "p1", name: "Soirée", songIds: ["1"]), .init(id: "p2", name: "Running 🏃", songIds: ["2"])]
    ))

    private func first(_ query: String) async throws -> String? {
        try await finder.find(query: query).first?.identifier
    }

    @Test("Finds what a sentence is about", arguments: [
        ("Life on Mars", "song|2"),
        ("Bohemian Rhapsody", "song|6"),
        ("Hello by Lionel Richie", "song|4"),
        ("Hello by Adele", "song|3"),
        ("Hunky Dory by David Bowie", "album|al-Hunky Dory"),
        ("l'album Hunky Dory", "album|al-Hunky Dory"),
        ("Stand by Me", "song|7"),
        ("David Bowie", "artist|ar-David Bowie"),
        ("soiree", "playlist|p1"),
        ("my running playlist", "playlist|p2"),
        ("mes favoris", "favorites"),
        ("jazz", "genre|Cool Jazz"),
        ("chill", "genre|Soul"),
        ("focus", "genre|Ambient"),
    ])
    func sentence(query: String, expected: String) async throws {
        #expect(try await first(query) == expected)
    }

    @Test("An artist comes before a song of the same name, unless a song was asked for")
    func artistOverSong() async throws {
        #expect(try await first("Queen") == "artist|ar-Queen")
        #expect(try await finder.find(VoiceMediaRequest(kind: .song, name: "Queen")).first?.identifier == "song|5")
    }

    @Test("A misheard name still finds the artist")
    func misheardArtist() async throws {
        #expect(try await first("David Bowee") == "artist|ar-David Bowie")
    }

    @Test("The right title by someone else is not played instead")
    func wrongArtist() async throws {
        #expect(try await finder.find(VoiceMediaRequest(kind: .song, name: "Hello", artist: "Daft Punk")).isEmpty)
    }

    @Test("A wrong kind does not hide the only match")
    func wrongKind() async throws {
        #expect(try await finder.find(VoiceMediaRequest(kind: .album, name: "Soirée")).first?.identifier == "playlist|p1")
    }

    @Test("What is not in the library is not found")
    func missing() async throws {
        #expect(try await finder.find(query: "Never Gonna Give You Up by Rick Astley").isEmpty)
        #expect(try await finder.find(VoiceMediaRequest(genres: ["Reggae"])).isEmpty)
    }

    @Test("Album and artist without a title")
    func fields() async throws {
        #expect(try await finder.find(VoiceMediaRequest(artist: "Miles Davis")).first?.identifier == "artist|ar-Miles Davis")
        #expect(try await finder.find(VoiceMediaRequest(album: "Kind of Blue")).first?.identifier == "album|al-Kind of Blue")
        #expect(try await finder.find(VoiceMediaRequest(genres: ["Soul"])).first?.identifier == "genre|Soul")
    }

    @Test("The playlist to add a song to")
    func playlist() async throws {
        #expect(try await finder.playlist(named: "running")?.id == "p2")
        #expect(try await finder.playlist(named: "Cooking") == nil)
    }

    @Test("Downloads play in the order of the album or playlist")
    func tracks() async throws {
        let album = VoiceMediaItem.album(VoiceMediaReference(id: "al-Hunky Dory", title: ""))
        #expect(try await finder.catalog.tracks(of: album).map(\.id) == ["1", "2"])
        let playlist = VoiceMediaItem.playlist(VoiceMediaReference(id: "p2", title: ""))
        #expect(try await finder.catalog.tracks(of: playlist).map(\.id) == ["2"])
    }
}
