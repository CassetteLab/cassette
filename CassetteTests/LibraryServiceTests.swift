// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftSonic
@testable import Cassette

// MARK: - normalizeArtistName

@Suite("LibraryService — normalizeArtistName")
struct LibraryServiceNormalizationTests {

    @Test("strips leading and trailing whitespace")
    func stripsWhitespace() {
        #expect(LibraryService.normalizeArtistName("  Beatles  ") == "beatles")
    }

    @Test("lowercases ASCII")
    func lowercases() {
        #expect(LibraryService.normalizeArtistName("JAY-Z") == "jay-z")
    }

    @Test("folds diacritics")
    func foldsDiacritics() {
        #expect(LibraryService.normalizeArtistName("Stromaë") == "stromae")
        #expect(LibraryService.normalizeArtistName("Sigur Rós") == "sigur ros")
    }

    @Test("combines lowercasing, diacritics folding and trimming")
    func combined() {
        #expect(LibraryService.normalizeArtistName(" Sigur Rós ") == "sigur ros")
        #expect(LibraryService.normalizeArtistName("  Björk  ") == "bjork")
    }

    @Test("already-normalized string is unchanged")
    func idempotent() {
        let normalized = "the beatles"
        #expect(LibraryService.normalizeArtistName(normalized) == normalized)
    }
}

@Suite("Playback report")
struct PlaybackReportTests {

    @Test("keeps OpenSubsonic playback state names stable")
    func stateNames() {
        #expect(PlaybackReportState.allCases.map(\.rawValue) == ["starting", "playing", "paused", "stopped"])
        #expect(PlaybackReportState.allCases.map { LibraryService.swiftSonicPlaybackReportState(for: $0).rawValue } == PlaybackReportState.allCases.map(\.rawValue))
    }

    @Test("converts finite playback positions to non-negative milliseconds")
    func positionMilliseconds() {
        #expect(PlayerService.playbackReportPositionMilliseconds(263.964) == 263_964)
        #expect(PlayerService.playbackReportPositionMilliseconds(-1) == 0)
        #expect(PlayerService.playbackReportPositionMilliseconds(.infinity) == 0)
        #expect(PlayerService.playbackReportPositionMilliseconds(.nan) == 0)
        #expect(PlayerService.playbackReportPositionMilliseconds(.greatestFiniteMagnitude) == Int.max)
    }
}

@Suite("LibraryService — paging the whole album list")
struct AlbumPagingTests {
    /// A server holding `total` items with ids "a0"…, serving at most `size` per call.
    private final class FakeServer: @unchecked Sendable {
        let total: Int
        let ignoresOffset: Bool
        var offsets: [Int] = []
        init(total: Int, ignoresOffset: Bool = false) {
            self.total = total
            self.ignoresOffset = ignoresOffset
        }
        func page(offset: Int, size: Int) -> [String] {
            offsets.append(offset)
            let start = ignoresOffset ? 0 : offset
            guard start < total else { return [] }
            return (start..<min(total, start + size)).map { "a\($0)" }
        }
    }

    @Test("a library over one page is fetched whole, in order")
    func fetchesEveryPage() async throws {
        let server = FakeServer(total: 1_234)
        let all = try await LibraryService.fetchAllPages(pageSize: 500, idOf: { $0 }) { server.page(offset: $0, size: 500) }
        #expect(all.count == 1_234)
        #expect(all.first == "a0")
        #expect(all.last == "a1233")
        #expect(server.offsets == [0, 500, 1000])
    }

    @Test("an exact multiple of the page size ends on the empty page")
    func exactMultipleEnds() async throws {
        let server = FakeServer(total: 1_000)
        let all = try await LibraryService.fetchAllPages(pageSize: 500, idOf: { $0 }) { server.page(offset: $0, size: 500) }
        #expect(all.count == 1_000)
        #expect(server.offsets == [0, 500, 1000])
    }

    @Test("a server that ignores the offset stops after the repeated page")
    func ignoredOffsetStops() async throws {
        let server = FakeServer(total: 2_000, ignoresOffset: true)
        let all = try await LibraryService.fetchAllPages(pageSize: 500, idOf: { $0 }) { server.page(offset: $0, size: 500) }
        #expect(all.count == 500)
        #expect(server.offsets == [0, 500])
    }

    @Test("the safety cap bounds the result")
    func capBounds() async throws {
        let server = FakeServer(total: 5_000)
        let all = try await LibraryService.fetchAllPages(pageSize: 500, cap: 1_200, idOf: { $0 }) { server.page(offset: $0, size: 500) }
        #expect(all.count == 1_200)
    }
}
