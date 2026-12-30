// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftData
import SwiftSonic
@testable import Cassette

@Suite("BPM — mapping, sort and filter")
@MainActor
struct SongBPMTests {

    private func song(_ id: String, bpm: Int?, artist: String? = nil) -> DisplayableSong {
        DisplayableSong(from: Song(id: id, title: id, artist: artist, bpm: bpm))
    }

    private var songs: [DisplayableSong] {
        [song("none", bpm: nil), song("fast", bpm: 180, artist: "Basie"),
         song("slow", bpm: 120), song("zero", bpm: 0)]
    }

    @Test("a tempo of 0 is unknown")
    func zeroIsUnknown() {
        #expect(song("a", bpm: 0).bpm == nil)
        #expect(song("a", bpm: 172).bpm == 172)
    }

    @Test("unknown tempo sorts last in both directions")
    func unknownSortsLast() {
        #expect(SongSort.bpm.sorted(songs).map(\.id) == ["slow", "fast", "none", "zero"])
        #expect(SongSort.bpm.sorted(songs, reversed: true).map(\.id) == ["fast", "slow", "none", "zero"])
    }

    @Test("the DTO path orders tempo like the display path")
    func dtoPathMatches() {
        let raw = [Song(id: "z", title: "z", bpm: 0), Song(id: "b", title: "b", bpm: 180),
                   Song(id: "a", title: "a", bpm: 120)]
        #expect(SongSort.bpm.sorted(raw).map(\.id) == ["a", "b", "z"])
    }

    @Test("a range keeps its bounds and drops untagged songs")
    func rangeFilter() {
        #expect(SongFilter(bpmRange: 120...179).apply(to: songs).map(\.id) == ["slow"])
        #expect(SongFilter(bpmRange: 120...180).apply(to: songs).map(\.id) == ["fast", "slow"])
    }

    @Test("text matches the artist and blank text filters nothing")
    func textFilter() {
        #expect(SongFilter(text: "basie").apply(to: songs).map(\.id) == ["fast"])
        #expect(SongFilter(text: "  ").apply(to: songs).count == songs.count)
    }

    @Test("tempo survives on disk and older downloads are back-filled")
    func backfill() async throws {
        let container = try ModelContainer.cassette(inMemory: true)
        let service = DownloadService(
            serverService: MockServerService(), modelContainer: container,
            toastService: ToastService(), cacheSettings: CacheSettings()
        )
        let serverId = UUID()
        for (id, bpm) in [("old", nil), ("tagged", 140)] as [(String, Int?)] {
            container.mainContext.insert(DownloadedTrack(
                songId: id, serverId: serverId, filePath: id, fileSize: 1,
                mimeType: "audio/mpeg", title: id, bpm: bpm
            ))
        }
        try container.mainContext.save()

        await service.backfillTags(["old": SongTags(bpm: 172, year: 1938)], serverId: serverId)

        let local = SongSort.bpm.sorted(await service.localSongs(serverId: serverId))
        #expect(local.map(\.bpm) == [140, 172])
        #expect(local.last?.year == 1938)
        #expect(await service.localSongs(serverId: UUID()).isEmpty)
    }
}
