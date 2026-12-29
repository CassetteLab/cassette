// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic

protocol ServerServiceProtocol: AnyObject, Sendable {
    /// Observable UI state (MainActor-isolated). Access directly from SwiftUI views.
    var state: ServerState { get }

    func addServer(
        displayName: String,
        baseURL: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws

    /// Atomically removes server from SwiftData and Keychain.
    /// Performs best-effort rollback if one step fails after the other succeeds.
    func removeServer(id: UUID) async throws

    func setActiveServer(id: UUID) async throws

    func updateCustomHeaders(_ headers: [String: String], forServer id: UUID) async throws

    /// Updates all editable fields of a persisted server in SwiftData and Keychain.
    /// Tests connectivity before writing; throws `ConnectionTestError` on failure.
    func updateServer(
        id: UUID,
        displayName: String,
        baseURL: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws

    /// Stores or clears the AudioMuse-AI endpoint for a server. `nil` URL disconnects the
    /// integration and drops the token from Keychain.
    /// Scopes browsing on this server to one library, or to all of them with `nil`.
    func setMusicFolderScope(serverId: UUID, folderId: String?) async throws
    func setHiddenPlaylistKinds(serverId: UUID, kinds: Set<PlaylistKind>) async throws
    func setPlaylistKindHidden(serverId: UUID, kind: PlaylistKind, isHidden: Bool) async throws
    func setAudioMuseConfig(serverId: UUID, urlString: String?, token: String?) async throws

    /// Pings the active server via SwiftSonic. Throws if no active server or ping fails.
    func testConnection() async throws

    /// Tests connectivity to the given parameters without persisting anything.
    /// Runs ping then getUser for full credential validation.
    /// Throws `ConnectionTestError` for differentiated UI error handling.
    func testConnection(
        url: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws

    /// The address requests go to right now: the server's local one when it responds, else its main
    /// one. For the few calls that do not go through the client.
    func activeBaseURL() async throws -> URL

    /// Chooses again between the server's two addresses, after the network changed.
    /// `isLocalNetworkPossible` is false on a cellular connection, where only the main one can work.
    func networkDidChange(isLocalNetworkPossible: Bool) async

    /// Returns a SwiftSonicClient configured with CustomHeadersTransport for the active server.
    /// Callers must NOT cache this client — always request a fresh one to pick up config changes.
    func makeSwiftSonicClient() async throws -> SwiftSonicClient

    /// Returns the stored credentials for the active server.
    /// Used by MediaResolver and DownloadService to inject headers into AVPlayer / URLSession.
    func activeCredentials() async throws -> ServerCredentials

    /// Restores servers and activeServer from SwiftData + Keychain on app launch.
    /// Sets state.isLoadingPersistedState = false when complete (even on failure).
    func loadPersistedState() async
}

extension ServerServiceProtocol {
    /// For the servers whose connection has nothing special to it.
    func addServer(
        displayName: String, baseURL: String, username: String, password: String, customHeaders: [String: String]
    ) async throws {
        try await addServer(
            displayName: displayName, baseURL: baseURL, username: username, password: password,
            customHeaders: customHeaders, options: ServerConnectionOptions()
        )
    }

    func activeBaseURL() async throws -> URL {
        try await makeSwiftSonicClient().configuration.serverURL
    }

    func networkDidChange(isLocalNetworkPossible: Bool) async {}
}
