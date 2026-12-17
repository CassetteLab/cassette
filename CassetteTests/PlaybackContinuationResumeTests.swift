// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftData
import SwiftSonic
@testable import Cassette

// MARK: - Stubs

/// Resolves every song to a local URL. Nothing is ever played, so the file never has to exist.
@MainActor
private final class StubMediaResolver: MediaResolverProtocol {
    func resolve(songId: String, serverId: UUID) async throws -> MediaSource {
        .downloaded(URL(fileURLWithPath: "/nonexistent/\(songId).mp3"))
    }

    func resolveRadio(_ station: InternetRadioStation) async throws -> MediaSource {
        throw CassetteError.notImplemented
    }
}

// MARK: - Tests

/// Play on a restored track must start the stream: the engine was never started for it, and its own
/// `resume()` does nothing unless it is paused.
///
/// These stop short of calling `resume()`, which would start the real audio engine. Freeing a player
/// that is still rendering crashes the test process; the app never does, as its player lives forever.
@Suite("Play after a restored queue")
@MainActor
struct PlaybackContinuationResumeTests {

    private struct Fixture {
        let player: PlayerService
        let state: PlayerState
        let session: PlaybackSessionService
    }

    private func makeFixture() throws -> Fixture {
        let container = try ModelContainer.cassette(inMemory: true)
        let server = MockLyricsServerService()
        server.state.activeServer = ServerSnapshot(from: ServerConfig(
            displayName: "Test", baseURL: "https://example.invalid", username: "u"
        ))
        let library = CoverTestLibraryService()
        let toast = ToastService()
        let cacheSettings = CacheSettings()
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cassette-resume-\(UUID().uuidString)", isDirectory: true)
        let downloads = DownloadService(
            serverService: server,
            modelContainer: container,
            toastService: toast,
            cacheSettings: cacheSettings,
            baseDirectory: temporary
        )
        let defaults = try #require(UserDefaults(suiteName: "cassette.tests.resume.\(UUID().uuidString)"))
        let state = PlayerState()
        let session = PlaybackSessionService(modelContainer: try ModelContainer.session(inMemory: true))
        let player = PlayerService(
            state: state,
            mediaResolver: StubMediaResolver(),
            serverService: server,
            sessionService: session,
            artworkImageCache: ArtworkImageCache(downloadService: downloads, libraryService: library),
            libraryService: library,
            audioStreamCache: MockAudioStreamCache(),
            downloadService: downloads,
            cacheSettings: cacheSettings,
            replayGainSettings: ReplayGainSettings(),
            crossfadeSettings: CrossfadeSettings(),
            toastService: toast,
            statsService: StatsService(modelContainer: container),
            listenBrainzService: ListenBrainzService(
                client: ListenBrainzClient(transport: URLSessionListenBrainzTransport()),
                keychain: MockKeychain(),
                userDefaults: defaults,
                queueFileURL: temporary.appendingPathComponent("queue.json")
            )
        )
        return Fixture(player: player, state: state, session: session)
    }

    private func queue(_ ids: [String]) -> [DisplayableSong] {
        ids.map { DisplayableSong(from: Song(id: $0, title: "Title \($0)", duration: 180)) }
    }

    @Test("a queue adopted from another device is started by the first Play")
    func adoptedQueueNeedsFreshStart() async throws {
        let fixture = try makeFixture()
        fixture.state.playbackState = .paused

        try await fixture.player.continuePlayback(
            queue: queue(["a", "b", "c"]),
            currentIndex: 1,
            position: 42,
            shouldResume: false,
            repeatMode: .off
        )

        #expect(fixture.state.currentTrack?.id == "b")
        #expect(fixture.state.position == 42)
        #expect(fixture.state.playbackState == .paused)
        #expect(await fixture.player.resumeNeedsFreshStart)
    }

    @Test("a session restored on this device is started by the first Play")
    func localSessionNeedsFreshStart() async throws {
        let fixture = try makeFixture()
        let songs = queue(["a", "b"])
        await fixture.session.save(playerState: SessionPayload(
            currentIndex: 0,
            currentPosition: 42,
            queue: songs,
            currentTrack: songs[0],
            repeatMode: .off
        ))

        await fixture.player.restoreSession()

        #expect(await fixture.player.resumeNeedsFreshStart)
    }

    @Test("a stopped player has nothing to start")
    func stoppedPlayerHasNothingToStart() async throws {
        let fixture = try makeFixture()
        fixture.state.playbackState = .paused
        try await fixture.player.continuePlayback(
            queue: queue(["a"]), currentIndex: 0, position: 42, shouldResume: false, repeatMode: .off
        )

        await fixture.player.stop()

        #expect(await fixture.player.resumeNeedsFreshStart == false)
    }
}
