// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic
import Testing
@testable import Cassette

@Suite("Song artists")
struct SongArtistsTests {
    @Test("keeps every credited artist, and stays on the plain name when there is one")
    func credited() {
        let duo = Song(id: "1", title: "T", artists: [ArtistID3(id: "a", name: "A"), ArtistID3(id: "b", name: "B")])
        #expect(DisplayableSong(from: duo).artists?.map(\.id) == ["a", "b"])

        let solo = Song(id: "2", title: "T", artists: [ArtistID3(id: "a", name: "A")])
        #expect(DisplayableSong(from: solo).artists == nil)
    }

    @Test("a queue saved before this existed still opens")
    func olderQueue() throws {
        let song = DisplayableSong(from: Song(id: "1", title: "T"))
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(song)) as? [String: Any])
        json["artists"] = nil
        let decoded = try JSONDecoder().decode(DisplayableSong.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == song)
    }
}
