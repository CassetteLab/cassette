// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftData
import SwiftSonic
@testable import Cassette

// MARK: - Stub

/// A configured server whose credentials carry custom headers, the way a server behind a reverse
/// proxy such as Cloudflare Access is set up.
@MainActor
private final class HeaderServerStub: ServerServiceProtocol {
    let state = ServerState()
    let headers: [String: String]

    init(headers: [String: String]) { self.headers = headers }

    func makeSwiftSonicClient() async throws -> SwiftSonicClient {
        SwiftSonicClient(configuration: ServerConfiguration(
            serverURL: URL(string: "https://music.example.com")!, username: "u", password: "p"))
    }

    func activeCredentials() async throws -> ServerCredentials {
        ServerCredentials(password: "p", customHeaders: headers)
    }

    func testConnection() async throws {}
    func testConnection(url: String, username: String, password: String, customHeaders: [String: String], options: ServerConnectionOptions) async throws {}
    func addServer(displayName: String, baseURL: String, username: String, password: String, customHeaders: [String: String], options: ServerConnectionOptions) async throws {}
    func setAudioMuseConfig(serverId: UUID, urlString: String?, token: String?) async throws {}
    func loadPersistedState() async {}
    func removeServer(id: UUID) async throws {}
    func setActiveServer(id: UUID) async throws {}
    func updateCustomHeaders(_ headers: [String: String], forServer id: UUID) async throws {}
    func updateServer(id: UUID, displayName: String, baseURL: String, username: String, password: String, customHeaders: [String: String], options: ServerConnectionOptions) async throws {}
    func setMusicFolderScope(serverId: UUID, folderId: String?) async throws {}
    func setHiddenPlaylistKinds(serverId: UUID, kinds: Set<PlaylistKind>) async throws {}
    func setPlaylistKindHidden(serverId: UUID, kind: PlaylistKind, isHidden: Bool) async throws {}
}

// MARK: - Tests

/// `ArtworkImageCache` fetches covers with its own URLSession, outside SwiftSonic. Behind a proxy
/// that requires the server's custom headers, a bare URL gets an HTML error page that fails to
/// decode, so every cover it loads stays a placeholder. The request it is given must carry them.
@Suite("Cover art request — carries the server's custom headers")
@MainActor
struct CoverArtRequestHeadersTests {

    private func makeLibrary(headers: [String: String]) throws -> (LibraryService, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-request-\(UUID().uuidString)", isDirectory: true)
        let server = HeaderServerStub(headers: headers)
        let container = try ModelContainer.cassette(inMemory: true)
        let downloads = DownloadService(
            serverService: server,
            modelContainer: container,
            toastService: ToastService(),
            cacheSettings: CacheSettings(),
            baseDirectory: directory
        )
        let library = LibraryService(
            serverService: server,
            modelContainer: container,
            downloadService: downloads,
            statsService: StatsService(modelContainer: container)
        )
        return (library, directory)
    }

    @Test("the request targets getCoverArt and carries every custom header")
    func requestCarriesCustomHeaders() async throws {
        let headers = ["CF-Access-Client-Id": "id.access", "CF-Access-Client-Secret": "secret"]
        let (library, directory) = try makeLibrary(headers: headers)
        defer { try? FileManager.default.removeItem(at: directory) }

        let request = try #require(await library.coverArtRequest(id: "al-1", size: 240))

        #expect(request.url?.path.contains("getCoverArt") == true)
        for (name, value) in headers {
            #expect(request.value(forHTTPHeaderField: name) == value)
        }
    }

    @Test("without custom headers the request is a plain cover request")
    func requestWithoutHeadersIsPlain() async throws {
        let (library, directory) = try makeLibrary(headers: [:])
        defer { try? FileManager.default.removeItem(at: directory) }

        let request = try #require(await library.coverArtRequest(id: "al-1", size: 240))

        // Each URL carries a fresh auth salt, so compare the endpoint, not the whole URL.
        #expect(request.url?.path.contains("getCoverArt") == true)
        #expect(request.allHTTPHeaderFields?.isEmpty ?? true)
    }
}
