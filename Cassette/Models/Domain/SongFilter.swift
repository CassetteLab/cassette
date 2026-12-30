// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// Narrows the All Songs list by text and by tempo.
nonisolated struct SongFilter: Equatable, Sendable {
    static let bpmBounds: ClosedRange<Int> = 40...240

    var text = ""
    /// `nil` means any tempo. When set, songs with no BPM tag are left out.
    var bpmRange: ClosedRange<Int>?

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isActive: Bool { !query.isEmpty || bpmRange != nil }

    func apply(to songs: [DisplayableSong]) -> [DisplayableSong] {
        guard isActive else { return songs }
        let query = self.query
        return songs.filter { song in
            if let bpmRange {
                guard let bpm = song.bpm, bpmRange.contains(bpm) else { return false }
            }
            guard !query.isEmpty else { return true }
            return [song.title, song.artist, song.albumName, song.genre]
                .contains { $0?.localizedStandardContains(query) == true }
        }
    }
}
