// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftSonic
import Testing
@testable import Cassette

@Suite("Playlist rows")
struct PlaylistRowTests {
    @Test("a track present twice gets two rows that can be told apart")
    func repeatedTrack() {
        let songs = ["a", "b", "a", "a"].map { DisplayableSong(from: Song(id: $0, title: $0)) }
        let rows = PlaylistRow.rows(for: songs)

        #expect(rows.map(\.id) == ["a", "b", "a#1", "a#2"])
        #expect(rows.map(\.index) == [0, 1, 2, 3])
        #expect(rows.map(\.song.id) == ["a", "b", "a", "a"])
    }
}
