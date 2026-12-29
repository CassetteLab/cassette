// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
import Foundation
import SwiftData
import SwiftSonic
@testable import Cassette

// MARK: - Mock

@MainActor
final class MockKeychain: KeychainServiceProtocol {
    private var storage: [String: Data] = [:]
    private var failOnStore = false

    func setShouldFailOnStore(_ value: Bool) { failOnStore = value }

    func store<T: Codable & Sendable>(_ value: T, forKey key: String) async throws {
        if failOnStore { throw CassetteError.keychainWriteFailed(-1) }
        storage[key] = try JSONEncoder().encode(value)
    }

    func retrieve<T: Codable & Sendable>(_ type: T.Type, forKey key: String) async throws -> T? {
        guard let data = storage[key] else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func delete(forKey key: String) async throws {
        storage.removeValue(forKey: key)
    }
}

@MainActor
final class MockAudioStreamCache: AudioStreamCacheProtocol {
    var usedBytes: Int64 = 0
    var trackCount: Int = 0
    func cachedURL(forSongId songId: String, serverId: UUID) async -> URL? { nil }
    func touch(songId: String, serverId: UUID) async {}
    func store(data: Data, forSongId songId: String, serverId: UUID, mimeType: String) async throws -> URL {
        struct MockError: Error {}; throw MockError()
    }
    func setMaxTracks(_ value: Int) async {}
    func invalidate(songId: String, serverId: UUID) async {}
    func clearAll() async {}
    func clearAllForServer(_ serverId: UUID) async {}
}

private actor LocalProbe {
    private var answers: Bool
    init(answers: Bool) { self.answers = answers }
    func ask() -> Bool { answers }
    func set(_ answers: Bool) { self.answers = answers }
}

// MARK: - Suite

@Suite("ServerService")
@MainActor
struct ServerServiceTests {

    private func makeService(
        keychain: MockKeychain? = nil,
        probe: @escaping @Sendable (URL) async -> Bool = { _ in false }
    ) throws -> (ServerService, ServerState) {
        // Default argument expressions are nonisolated — resolve the @MainActor
        // mock inside the MainActor method body instead.
        let keychain = keychain ?? MockKeychain()
        let container = try ModelContainer.cassette(inMemory: true)
        let state = ServerState()
        let service = ServerService(state: state, keychain: keychain, modelContainer: container, audioStreamCache: MockAudioStreamCache(), probeLocalAddress: probe)
        return (service, state)
    }

    // MARK: shared client

    @Test("The client is shared until the connection changes, then replaced")
    func client_isSharedUntilTheServerChanges() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)

        let first = try await service.makeSwiftSonicClient()
        #expect(try await service.makeSwiftSonicClient() === first)

        try await service.updateServer(
            id: serverId, displayName: "S", baseURL: "https://moved.example.com",
            username: "u", password: "p", customHeaders: [:], options: ServerConnectionOptions()
        )
        let second = try await service.makeSwiftSonicClient()
        #expect(second !== first)
        #expect(second.coverArtURL(id: "c", size: nil)?.host == "moved.example.com")

        try await service.updateCustomHeaders(["X-Test": "1"], forServer: serverId)
        #expect(try await service.makeSwiftSonicClient() !== second)

        try await service.removeServer(id: serverId)
        await #expect(throws: CassetteError.self) { _ = try await service.makeSwiftSonicClient() }
    }

    // MARK: playlist type filter

    /// Adds one server and returns its id.
    private func makeServerId(_ service: ServerService, _ state: ServerState) async throws -> UUID {
        try await service.addServer(
            displayName: "S", baseURL: "https://s.example.com",
            username: "u", password: "p", customHeaders: [:]
        )
        return try #require(state.activeServer?.id)
    }

    // MARK: - Connection options

    @Test("the local address is used while it answers, and dropped when the network no longer allows it")
    func localAddress_followsTheNetwork() async throws {
        let probe = LocalProbe(answers: true)
        let (service, state) = try makeService(probe: { _ in await probe.ask() })
        try await service.addServer(
            displayName: "S", baseURL: "https://music.example.com", username: "u", password: "p",
            customHeaders: [:], options: ServerConnectionOptions(localBaseURL: " http://192.168.1.10:4533 ")
        )
        let serverId = try #require(state.servers.first?.id)
        try await service.setActiveServer(id: serverId)

        let home = try await service.makeSwiftSonicClient()
        #expect(home.coverArtURL(id: "c", size: nil)?.host == "192.168.1.10")

        // Another path update at home changes nothing, so the caches built on this client stay.
        await service.networkDidChange(isLocalNetworkPossible: true)
        #expect(try await service.makeSwiftSonicClient() === home)

        await service.networkDidChange(isLocalNetworkPossible: false)
        #expect(try await service.activeBaseURL().host() == "music.example.com")

        await probe.set(false)
        await service.networkDidChange(isLocalNetworkPossible: true)
        #expect(try await service.activeBaseURL().host() == "music.example.com")
    }

    @Test("legacy authentication reaches the requests, and editing the server keeps the AudioMuse token")
    func legacyAuthentication() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)
        try await service.setAudioMuseConfig(serverId: serverId, urlString: "http://muse.local", token: "tok")
        #expect(try await service.makeSwiftSonicClient().streamURL(id: "1")?.query()?.contains("p=enc") == false)

        try await service.updateServer(
            id: serverId, displayName: "S", baseURL: "https://music.example.com", username: "u", password: "p",
            customHeaders: [:], options: ServerConnectionOptions(usesLegacyPasswordAuth: true)
        )
        #expect(try await service.makeSwiftSonicClient().streamURL(id: "1")?.query()?.contains("p=enc") == true)
        #expect(try await service.activeCredentials().audioMuseToken == "tok")

        try await service.setAudioMuseConfig(serverId: serverId, urlString: nil, token: nil)
        #expect(try await service.activeCredentials().usesLegacyPasswordAuth == true)
    }

    @Test("credentials stored before the option existed still load")
    func oldCredentialsDecode() throws {
        let stored = Data(#"{"password":"p","customHeaders":{}}"#.utf8)
        #expect(try JSONDecoder().decode(ServerCredentials.self, from: stored).usesLegacyPasswordAuth == nil)
    }

    @Test("A new server hides nothing, so the list is what it always was")
    func hiddenPlaylistKinds_defaultsToNothingHidden() async throws {
        let (service, state) = try makeService()
        _ = try await makeServerId(service, state)
        #expect(state.activeServer?.hiddenPlaylistKinds == nil)
        #expect(state.activeServer?.hiddenPlaylistKindSet.isEmpty == true)
    }

    @Test("Hiding one kind at a time accumulates rather than replacing")
    func setPlaylistKindHidden_accumulates() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)

        try await service.setPlaylistKindHidden(serverId: serverId, kind: .moods, isHidden: true)
        try await service.setPlaylistKindHidden(serverId: serverId, kind: .wrapped, isHidden: true)

        #expect(state.activeServer?.hiddenPlaylistKindSet == [.moods, .wrapped])
    }

    /// The filter menu stays open across taps, so two writes can be in flight at once. Each reads
    /// what is stored rather than a set the view computed earlier, so neither can undo the other.
    @Test("Concurrent toggles of different kinds both survive")
    func setPlaylistKindHidden_concurrentTogglesCommute() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)

        async let first: Void = service.setPlaylistKindHidden(serverId: serverId, kind: .moods, isHidden: true)
        async let second: Void = service.setPlaylistKindHidden(serverId: serverId, kind: .artistBestOf, isHidden: true)
        _ = try await (first, second)

        #expect(state.activeServer?.hiddenPlaylistKindSet == [.moods, .artistBestOf])
    }

    @Test("Revealing a kind leaves the others hidden")
    func setPlaylistKindHidden_revealIsAlsoADelta() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)

        try await service.setHiddenPlaylistKinds(serverId: serverId, kinds: [.moods, .wrapped, .artistBestOf])
        try await service.setPlaylistKindHidden(serverId: serverId, kind: .wrapped, isHidden: false)

        #expect(state.activeServer?.hiddenPlaylistKindSet == [.moods, .artistBestOf])
    }

    @Test("Clearing the filter stores nothing, not an empty marker")
    func setHiddenPlaylistKinds_emptyClearsTheColumn() async throws {
        let (service, state) = try makeService()
        let serverId = try await makeServerId(service, state)

        try await service.setPlaylistKindHidden(serverId: serverId, kind: .moods, isHidden: true)
        try await service.setHiddenPlaylistKinds(serverId: serverId, kinds: [])

        #expect(state.activeServer?.hiddenPlaylistKinds == nil)
    }

    // MARK: addServer

    @Test func addServer_firstServer_becomesActive() async throws {
        let (service, state) = try makeService()

        try await service.addServer(
            displayName: "My Server", baseURL: "https://music.example.com",
            username: "admin", password: "secret", customHeaders: [:]
        )

        #expect(state.servers.count == 1)
        #expect(state.activeServer?.username == "admin")
        #expect(state.activeServer?.displayName == "My Server")
    }

    @Test func addServer_secondServer_doesNotBecomeActive() async throws {
        let (service, state) = try makeService()

        try await service.addServer(
            displayName: "S1", baseURL: "https://s1.example.com",
            username: "user1", password: "pass", customHeaders: [:]
        )
        try await service.addServer(
            displayName: "S2", baseURL: "https://s2.example.com",
            username: "user2", password: "pass", customHeaders: [:]
        )

        #expect(state.servers.count == 2)
        #expect(state.activeServer?.username == "user1")
    }

    @Test func addServer_invalidHeaderName_throwsInvalidHeaderName() async throws {
        let (service, _) = try makeService()

        await #expect(throws: CassetteError.self) {
            try await service.addServer(
                displayName: "S", baseURL: "https://s.example.com",
                username: "u", password: "p",
                customHeaders: ["Bad Header": "value"]
            )
        }
    }

    @Test func addServer_keychainFailure_stateUnchanged() async throws {
        let keychain = MockKeychain()
        keychain.setShouldFailOnStore(true)
        let (service, state) = try makeService(keychain: keychain)

        try? await service.addServer(
            displayName: "S", baseURL: "https://s.example.com",
            username: "u", password: "p", customHeaders: [:]
        )

        #expect(state.servers.isEmpty)
        #expect(state.activeServer == nil)
    }

    // MARK: removeServer

    @Test func removeServer_removesFromStateAndClearsActive() async throws {
        let (service, state) = try makeService()

        try await service.addServer(
            displayName: "S", baseURL: "https://s.example.com",
            username: "u", password: "p", customHeaders: [:]
        )
        let id = try #require(state.servers.first).id
        try await service.removeServer(id: id)

        #expect(state.servers.isEmpty)
        #expect(state.activeServer == nil)
        #expect(state.isConnected == false)
    }

    @Test func removeServer_unknownId_throwsServerNotFound() async throws {
        let (service, _) = try makeService()

        await #expect(throws: CassetteError.self) {
            try await service.removeServer(id: UUID())
        }
    }

    // MARK: setActiveServer

    @Test func setActiveServer_switchesActiveServer() async throws {
        let (service, state) = try makeService()

        try await service.addServer(
            displayName: "S1", baseURL: "https://s1.example.com",
            username: "user1", password: "pass", customHeaders: [:]
        )
        try await service.addServer(
            displayName: "S2", baseURL: "https://s2.example.com",
            username: "user2", password: "pass", customHeaders: [:]
        )

        let s2Id = try #require(state.servers.first(where: { $0.username == "user2" })).id
        try await service.setActiveServer(id: s2Id)

        #expect(state.activeServer?.username == "user2")
        #expect(state.isConnected == false)
    }

    @Test func setActiveServer_unknownId_throwsServerNotFound() async throws {
        let (service, _) = try makeService()

        await #expect(throws: CassetteError.self) {
            try await service.setActiveServer(id: UUID())
        }
    }

    // MARK: loadPersistedState

    @Test func loadPersistedState_restoresServersAndActiveServer() async throws {
        let keychain = MockKeychain()
        let container = try ModelContainer.cassette(inMemory: true)

        let state1 = ServerState()
        let service1 = ServerService(state: state1, keychain: keychain, modelContainer: container, audioStreamCache: MockAudioStreamCache())
        try await service1.addServer(
            displayName: "Persisted", baseURL: "https://s.example.com",
            username: "user", password: "pass", customHeaders: [:]
        )

        // Simulate app restart: new service with the same container
        let state2 = ServerState()
        let service2 = ServerService(state: state2, keychain: keychain, modelContainer: container, audioStreamCache: MockAudioStreamCache())

        #expect(state2.servers.isEmpty)
        await service2.loadPersistedState()

        #expect(state2.servers.count == 1)
        #expect(state2.activeServer?.username == "user")
        #expect(state2.isLoadingPersistedState == false)
    }
}
