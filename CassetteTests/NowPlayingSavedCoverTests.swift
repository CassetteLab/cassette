// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import MediaPlayer
import SwiftData
import Testing
@testable import Cassette

// The Lock Screen, Control Center and the Dynamic Island showed no cover for a downloaded song
// while the phone had a network that did not reach the server: the saved file was only looked at
// once every request had timed out.

// Serialized: both tests read the one shared MPNowPlayingInfoCenter.
@Suite("Now Playing shows the saved cover", .serialized)
@MainActor
struct NowPlayingSavedCoverTests {
    private let imageData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg==")!

    private var publishedArtwork: Any? {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork]
    }

    @Test("the downloaded cover is up before the server is asked for one")
    func savedCoverComesBeforeTheRequest() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-playing-cover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        let library = CoverTestLibraryService()
        let (service, downloads) = try makeService(directory: directory, library: library, isOffline: false)
        await downloads.persistCover(imageData, forId: "cover")

        var wasUpAtRequest: Bool?
        library.onCoverRequest = { wasUpAtRequest = publishedArtwork != nil }
        await service.update(with: snapshot())

        #expect(wasUpAtRequest == true)
        #expect(publishedArtwork != nil)
    }

    @Test("offline, the downloaded cover is up and the server is not asked")
    func offlineUsesTheSavedCover() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-playing-cover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        let library = CoverTestLibraryService()
        let (service, downloads) = try makeService(directory: directory, library: library, isOffline: true)
        await downloads.persistCover(imageData, forId: "cover")

        var asked = false
        library.onCoverRequest = { asked = true }
        await service.update(with: snapshot())

        #expect(publishedArtwork != nil)
        #expect(!asked)
    }

    private func makeService(
        directory: URL,
        library: CoverTestLibraryService,
        isOffline: Bool
    ) throws -> (NowPlayingService, DownloadService) {
        let downloads = DownloadService(
            serverService: MockServerService(),
            modelContainer: try ModelContainer.cassette(inMemory: true),
            toastService: ToastService(),
            cacheSettings: CacheSettings(),
            baseDirectory: directory
        )
        let cache = ArtworkImageCache(
            downloadService: downloads,
            libraryService: library,
            revalidationStore: CoverRevalidationStore(fileURL: directory.appendingPathComponent("revalidation.json"))
        )
        cache.isOffline = { isOffline }
        return (NowPlayingService(playerService: MockPlayerService(), artworkImageCache: cache), downloads)
    }

    private func snapshot() -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            title: "Everything in Its Right Place", artist: "Radiohead", album: "Kid A",
            duration: 251, position: 0, playbackRate: 1,
            artworkURL: URL(string: "https://music.invalid/cover"), artworkHeaders: [:],
            coverArtId: "cover", isLiveStream: false, radioStationName: nil, songId: "s1"
        )
    }
}
