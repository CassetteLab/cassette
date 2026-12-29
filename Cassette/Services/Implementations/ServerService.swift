// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftData
import SwiftSonic
import OSLog

actor ServerService: ServerServiceProtocol {
    nonisolated let state: ServerState

    private let keychain: any KeychainServiceProtocol
    private let modelContainer: ModelContainer
    private let audioStreamCache: any AudioStreamCacheProtocol

    /// The client for the active server, shared by every service until the connection changes.
    private var cachedClient: SwiftSonicClient?
    /// Bumped by `invalidateClient()`, so a client still being built when the server changes is
    /// not kept.
    private var clientGeneration = 0

    /// Whether the active server answers at its local address. `nil` until someone needed to know.
    private var isLocalAddressReachable: Bool?
    /// The check in flight, shared by every request that needs its answer.
    private var localAddressCheck: Task<Bool, Never>?
    private let probeLocalAddress: @Sendable (URL) async -> Bool

    init(
        state: ServerState,
        keychain: any KeychainServiceProtocol,
        modelContainer: ModelContainer,
        audioStreamCache: any AudioStreamCacheProtocol,
        probeLocalAddress: @escaping @Sendable (URL) async -> Bool = ServerService.answersAsSubsonicServer
    ) {
        self.probeLocalAddress = probeLocalAddress
        self.state = state
        self.keychain = keychain
        self.modelContainer = modelContainer
        self.audioStreamCache = audioStreamCache
    }

    func addServer(
        displayName: String,
        baseURL: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws {
        defer { invalidateClient() }
        try validateHeaders(customHeaders)

        let configId = UUID()
        let creds = ServerCredentials(
            password: password, customHeaders: customHeaders, usesLegacyPasswordAuth: options.usesLegacyPasswordAuth
        )
        let credKey = ServerCredentials.keychainKey(for: configId)

        // Keychain first: if SwiftData save fails below, we can roll back with a single delete.
        try await keychain.store(creds, forKey: credKey)

        do {
            try await MainActor.run {
                let context = ModelContext(modelContainer)
                let existingCount = (try? context.fetchCount(FetchDescriptor<ServerConfig>())) ?? 0
                let isFirst = existingCount == 0
                let config = ServerConfig(
                    id: configId,
                    displayName: displayName,
                    baseURL: baseURL,
                    username: username,
                    isActive: isFirst,
                    localBaseURL: options.localBaseURL
                )
                context.insert(config)
                try context.save()
                let snapshot = ServerSnapshot(from: config)
                state.servers.append(snapshot)
                if isFirst {
                    state.activeServer = snapshot
                }
            }
        } catch {
            try? await keychain.delete(forKey: credKey)
            throw error
        }
    }

    func removeServer(id: UUID) async throws {
        defer { invalidateClient() }
        let credKey = ServerCredentials.keychainKey(for: id)

        try await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<ServerConfig>(
                predicate: #Predicate { $0.id == id }
            )
            guard let config = try context.fetch(descriptor).first else {
                throw CassetteError.serverNotFound(id: id)
            }
            context.delete(config)
            try context.save()
            state.servers.removeAll { $0.id == id }
            if state.activeServer?.id == id {
                state.activeServer = nil
                state.isConnected = false
            }
        }

        // Best-effort: an orphaned Keychain entry is harmless if this fails.
        try? await keychain.delete(forKey: credKey)
    }

    func setActiveServer(id: UUID) async throws {
        defer { invalidateClient() }
        let allServerIds = try await MainActor.run {
            let context = ModelContext(modelContainer)
            let all = try context.fetch(FetchDescriptor<ServerConfig>())
            guard let target = all.first(where: { $0.id == id }) else {
                throw CassetteError.serverNotFound(id: id)
            }
            for config in all { config.isActive = false }
            target.isActive = true
            try context.save()
            state.activeServer = ServerSnapshot(from: target)
            state.isConnected = false
            return all.map(\.id)
        }

        // Best-effort: clear the audio cache for every server that is no longer active.
        let othersToClean = allServerIds.filter { $0 != id }
        guard !othersToClean.isEmpty else {
            Logger.server.debug("No other servers to clean cache for at switch.")
            return
        }
        for serverId in othersToClean {
            await audioStreamCache.clearAllForServer(serverId)
        }
        Logger.server.info("Cleared cache for \(othersToClean.count) non-active server(s) at switch.")
    }

    func updateCustomHeaders(_ headers: [String: String], forServer id: UUID) async throws {
        defer { invalidateClient() }
        try validateHeaders(headers)
        let credKey = ServerCredentials.keychainKey(for: id)
        guard let existing = try await keychain.retrieve(ServerCredentials.self, forKey: credKey) else {
            throw CassetteError.serverNotFound(id: id)
        }
        var updated = existing
        updated.customHeaders = headers
        try await keychain.store(updated, forKey: credKey)
    }

    func updateServer(
        id: UUID,
        displayName: String,
        baseURL: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws {
        defer { invalidateClient() }
        try validateHeaders(customHeaders)

        let credKey = ServerCredentials.keychainKey(for: id)
        // Starts from what is stored: the AudioMuse token is edited on another screen.
        var creds = try await keychain.retrieve(ServerCredentials.self, forKey: credKey)
            ?? ServerCredentials(password: password, customHeaders: customHeaders)
        creds.password = password
        creds.customHeaders = customHeaders
        creds.usesLegacyPasswordAuth = options.usesLegacyPasswordAuth

        // Keychain first — mirrors addServer rollback strategy.
        try await keychain.store(creds, forKey: credKey)

        do {
            try await MainActor.run {
                let context = ModelContext(modelContainer)
                let descriptor = FetchDescriptor<ServerConfig>(predicate: #Predicate { $0.id == id })
                guard let config = try context.fetch(descriptor).first else {
                    throw CassetteError.serverNotFound(id: id)
                }
                config.displayName = displayName
                config.baseURL = baseURL
                config.username = username
                config.localBaseURL = options.localBaseURL
                try context.save()
                let snapshot = ServerSnapshot(from: config)
                if let idx = state.servers.firstIndex(where: { $0.id == id }) {
                    state.servers[idx] = snapshot
                }
                if state.activeServer?.id == id {
                    state.activeServer = snapshot
                }
            }
        } catch {
            throw error
        }
    }

    func loadPersistedState() async {
        defer { invalidateClient() }
        do {
            let serverIDs = try await MainActor.run {
                let context = ModelContext(modelContainer)
                let configs = try context.fetch(FetchDescriptor<ServerConfig>())
                state.servers = configs.map { ServerSnapshot(from: $0) }
                state.activeServer = configs.first(where: { $0.isActive }).map { ServerSnapshot(from: $0) }
                state.isLoadingPersistedState = false
                return configs.map(\.id)
            }
            await migrateCredentialsAccessibility(for: serverIDs)
        } catch {
            await MainActor.run { state.isLoadingPersistedState = false }
        }
    }

    /// Re-writes existing Keychain items with AfterFirstUnlock accessibility so
    /// that lock screen playback transitions can read credentials during KI-2 fix.
    /// Idempotent: safe to call on every cold start. Never blocks app boot.
    private func migrateCredentialsAccessibility(for serverIDs: [UUID]) async {
        for id in serverIDs {
            let key = ServerCredentials.keychainKey(for: id)
            do {
                guard let creds = try await keychain.retrieve(ServerCredentials.self, forKey: key) else {
                    Logger.server.warning("Keychain migration: no credential found for server id=\(id, privacy: .public), skipping")
                    continue
                }
                try await keychain.store(creds, forKey: key)
                Logger.server.info("Keychain migration: credential migrated for server id=\(id, privacy: .public)")
            } catch {
                Logger.server.warning("Keychain migration: skipped server id=\(id, privacy: .public) — \(error, privacy: .public)")
            }
        }
    }

    func testConnection() async throws {
        let client = try await makeSwiftSonicClient()
        try await client.ping()
    }

    func testConnection(
        url: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        options: ServerConnectionOptions
    ) async throws {
        func test(_ address: String) async throws {
            try await testAddress(
                address, username: username, password: password, customHeaders: customHeaders,
                usesLegacyPasswordAuth: options.usesLegacyPasswordAuth
            )
        }
        do {
            try await test(url)
        } catch {
            // At home the main address may not resolve at all, which is why there is a second one.
            guard let local = options.localBaseURL, (error as? ConnectionTestError) != .invalidURL else { throw error }
            do { try await test(local) } catch _ { throw error }
        }
    }

    private func testAddress(
        _ address: String,
        username: String,
        password: String,
        customHeaders: [String: String],
        usesLegacyPasswordAuth: Bool
    ) async throws {
        guard let serverURL = URL(string: address.trimmingCharacters(in: .whitespaces)),
              serverURL.scheme != nil, serverURL.host != nil else {
            throw ConnectionTestError.invalidURL
        }
        let transport = CustomHeadersTransport(headers: customHeaders)
        let client = SwiftSonicClient(
            configuration: ServerConfiguration(
                serverURL: serverURL, username: username, password: password,
                usesLegacyPasswordAuth: usesLegacyPasswordAuth
            ),
            transport: transport,
            retryPolicy: .none,
            logSubsystem: "app.cassette.server"
        )
        do {
            try await client.ping()
        } catch {
            throw mapToConnectionTestError(error)
        }
        do {
            _ = try await client.getUser(username: username)
        } catch {
            throw mapToConnectionTestError(error)
        }
    }

    func makeSwiftSonicClient() async throws -> SwiftSonicClient {
        if let cachedClient { return cachedClient }
        let generation = clientGeneration
        let snapshot = await MainActor.run { state.activeServer }
        Logger.server.debug("makeSwiftSonicClient — activeServer=\(String(describing: snapshot?.baseURL), privacy: .public)")
        guard let snapshot else {
            Logger.server.error("makeSwiftSonicClient: activeServer is nil → serverNotConfigured")
            throw CassetteError.serverNotConfigured
        }

        let creds = try await keychain.retrieve(
            ServerCredentials.self,
            forKey: ServerCredentials.keychainKey(for: snapshot.id)
        )
        guard let creds else { throw CassetteError.serverNotConfigured }

        let url = try await address(of: snapshot)

        let transport = CustomHeadersTransport(headers: creds.customHeaders)
        let client = SwiftSonicClient(
            configuration: ServerConfiguration(
                serverURL: url,
                username: snapshot.username,
                password: creds.password,
                // Fixed on purpose. `c=` goes out on every request and Navidrome keys a player
                // entry on (user, client): a per-install name would create one permanent entry
                // per device and per reinstall, with orphaned transcoding profiles each time.
                clientName: "Cassette",
                usesLegacyPasswordAuth: creds.usesLegacyPasswordAuth ?? false
            ),
            transport: transport,
            logSubsystem: "app.cassette.server"
        )
        if generation == clientGeneration {
            // Two callers can build at once; both must leave with the same instance.
            if let cachedClient { return cachedClient }
            cachedClient = client
        }
        return client
    }

    /// Forgets the shared client. Called by everything that changes which server is active, or its
    /// address or credentials: the services compare instances, so the next request also drops the
    /// caches they filled from the previous one.
    private func invalidateClient() {
        clientGeneration += 1
        cachedClient = nil
        isLocalAddressReachable = nil
        localAddressCheck = nil
    }

    // MARK: - Local address

    func networkDidChange(isLocalNetworkPossible: Bool) async {
        guard let local = await MainActor.run(body: { state.activeServer?.localBaseURL }), let url = URL(string: local) else { return }
        let generation = clientGeneration
        let wasLocal = isLocalAddressReachable
        let isLocal = isLocalNetworkPossible ? await probeLocalAddress(url) : false
        // The server itself changed meanwhile: the answer is about another one.
        guard generation == clientGeneration, isLocal != wasLocal else { return }
        invalidateClient()
        isLocalAddressReachable = isLocal
        Logger.server.notice("Now using the server's \(isLocal ? "local" : "main", privacy: .public) address")
    }

    /// The local address when the server answers there, else the main one. The first request waits
    /// for the check, which gives up quickly; the others reuse its answer until the network changes.
    private func address(of snapshot: ServerSnapshot) async throws -> URL {
        guard let main = URL(string: snapshot.baseURL) else {
            throw CassetteError.invalidServerURL(snapshot.baseURL)
        }
        guard let local = snapshot.localBaseURL.flatMap(URL.init(string:)) else { return main }
        if let isLocalAddressReachable { return isLocalAddressReachable ? local : main }

        let generation = clientGeneration
        let check = localAddressCheck ?? Task { [probeLocalAddress] in await probeLocalAddress(local) }
        localAddressCheck = check
        let isLocal = await check.value
        if generation == clientGeneration {
            isLocalAddressReachable = isLocal
            localAddressCheck = nil
        }
        return isLocal ? local : main
    }

    /// Asks without an account: the same private address can belong to someone else's machine on
    /// another network, and it must not be handed credentials to find out.
    static func answersAsSubsonicServer(_ url: URL) async -> Bool {
        let client = SwiftSonicClient(
            configuration: ServerConfiguration(
                serverURL: url, username: "", password: "", clientName: "Cassette", requestTimeout: 2, resourceTimeout: 2
            ),
            retryPolicy: .none,
            logSubsystem: "app.cassette.server"
        )
        do {
            try await client.ping()
            return true
        } catch SwiftSonicError.api {
            // "Wrong credentials" is an answer only such a server gives.
            return true
        } catch {
            return false
        }
    }

    func activeCredentials() async throws -> ServerCredentials {
        let snapshot = await MainActor.run { state.activeServer }
        guard let snapshot else { throw CassetteError.serverNotConfigured }

        guard let creds = try await keychain.retrieve(
            ServerCredentials.self,
            forKey: ServerCredentials.keychainKey(for: snapshot.id)
        ) else { throw CassetteError.serverNotConfigured }

        return creds
    }

    // MARK: - AudioMuse

    /// Stores (or clears) the AudioMuse-AI endpoint for a server. Kept separate from `updateServer`
    /// because the two are edited on different screens and at different times — folding it in would
    /// mean the AudioMuse form had to round-trip the password it never sees.
    ///
    /// Passing `nil` for `urlString` disconnects: the URL is cleared and the token is dropped from
    /// Keychain, so no stale secret outlives the integration.
    /// Scopes browsing on this server to one library, or to all of them with `nil`.
    /// Persisted per server, like `audioMuseURL`, because the folder ids belong to one server.
    func setMusicFolderScope(serverId: UUID, folderId: String?) async throws {
        try await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<ServerConfig>(predicate: #Predicate { $0.id == serverId })
            guard let config = try context.fetch(descriptor).first else {
                throw CassetteError.serverNotFound(id: serverId)
            }
            config.selectedMusicFolderId = folderId
            try context.save()
            // Refresh the snapshot so the views and the library service see the new scope.
            if state.activeServer?.id == serverId {
                state.activeServer = ServerSnapshot(from: config)
            }
        }
        Logger.server.info("Music folder scope set to \(folderId ?? "all", privacy: .public)")
    }

    /// Hides (or reveals) playlist kinds in the playlist list on this server.
    ///
    /// Per-server for the same reason as the scope above. Nothing is deleted and nothing is written
    /// to the server: this only changes what the list draws.
    func setHiddenPlaylistKinds(serverId: UUID, kinds: Set<PlaylistKind>) async throws {
        let encoded = PlaylistKind.encodeHidden(kinds)
        try await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<ServerConfig>(predicate: #Predicate { $0.id == serverId })
            guard let config = try context.fetch(descriptor).first else {
                throw CassetteError.serverNotFound(id: serverId)
            }
            config.hiddenPlaylistKinds = encoded
            try context.save()
            // Refresh the snapshot so the list and its toolbar redraw against the new filter.
            if state.activeServer?.id == serverId {
                state.activeServer = ServerSnapshot(from: config)
            }
        }
        Logger.server.info("Hidden playlist kinds set to \(encoded ?? "none", privacy: .public)")
    }

    /// Hides or reveals ONE kind, read-modify-write against what is currently stored.
    ///
    /// Deliberately a delta and not a whole set. The filter menu stays open across taps, so two
    /// toggles can be in flight at once; a caller that computed the whole set from the snapshot it
    /// last rendered would overwrite the other one's change with a stale value. Reading the stored
    /// set here instead makes the two writes commute, whichever order they land in.
    func setPlaylistKindHidden(serverId: UUID, kind: PlaylistKind, isHidden: Bool) async throws {
        let encoded: String? = try await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<ServerConfig>(predicate: #Predicate { $0.id == serverId })
            guard let config = try context.fetch(descriptor).first else {
                throw CassetteError.serverNotFound(id: serverId)
            }
            var kinds = PlaylistKind.decodeHidden(config.hiddenPlaylistKinds)
            if isHidden { kinds.insert(kind) } else { kinds.remove(kind) }
            let encoded = PlaylistKind.encodeHidden(kinds)
            config.hiddenPlaylistKinds = encoded
            try context.save()
            if state.activeServer?.id == serverId {
                state.activeServer = ServerSnapshot(from: config)
            }
            return encoded
        }
        Logger.server.info("Playlist kind \(kind.rawValue, privacy: .public) \(isHidden ? "hidden" : "shown", privacy: .public) — now \(encoded ?? "none", privacy: .public)")
    }

    func setAudioMuseConfig(serverId: UUID, urlString: String?, token: String?) async throws {
        let trimmedURL = urlString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL = (trimmedURL?.isEmpty == false) ? trimmedURL : nil
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedToken = (resolvedURL != nil && trimmedToken?.isEmpty == false) ? trimmedToken : nil

        let credKey = ServerCredentials.keychainKey(for: serverId)
        guard let existing = try await keychain.retrieve(ServerCredentials.self, forKey: credKey) else {
            throw CassetteError.serverNotConfigured
        }
        var updated = existing
        updated.audioMuseToken = resolvedToken
        // Keychain first, mirroring updateServer's rollback strategy: a failure here leaves both
        // stores on the old value rather than the URL pointing at an instance with no token.
        try await keychain.store(
            updated,
            forKey: credKey
        )

        try await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<ServerConfig>(predicate: #Predicate { $0.id == serverId })
            guard let config = try context.fetch(descriptor).first else {
                throw CassetteError.serverNotFound(id: serverId)
            }
            config.audioMuseURL = resolvedURL
            try context.save()
            let snapshot = ServerSnapshot(from: config)
            if let idx = state.servers.firstIndex(where: { $0.id == serverId }) {
                state.servers[idx] = snapshot
            }
            if state.activeServer?.id == serverId {
                state.activeServer = snapshot
            }
        }
        Logger.server.info("AudioMuse endpoint \(resolvedURL == nil ? "cleared" : "set", privacy: .public) for server \(serverId.uuidString, privacy: .public)")
    }

    // MARK: - Private

    func mapToConnectionTestError(_ error: Error) -> ConnectionTestError {
        guard let sonic = error as? SwiftSonicError else {
            let e = error as NSError
            Logger.server.error("Connection test failed — non-SwiftSonic error: domain=\(e.domain, privacy: .public) code=\(e.code, privacy: .public)")
            return .unknown(domain: e.domain, code: e.code)
        }

        // Log the raw underlying error details before any mapping.
        switch sonic {
        case .network(let urlError):
            Logger.server.error("Connection test failed — URLError code=\(urlError.code.rawValue, privacy: .public)")
        case .httpError(let statusCode, let endpoint, let serverHost):
            Logger.server.error("Connection test failed — HTTP \(statusCode, privacy: .public) endpoint=\(endpoint, privacy: .public) host=\(serverHost ?? "nil", privacy: .public)")
        case .api(let apiError):
            Logger.server.error("Connection test failed — Subsonic API error code=\(apiError.code.rawValue, privacy: .public) endpoint=\(apiError.endpoint, privacy: .public)")
        case .decoding(_, let rawData):
            Logger.server.error("Connection test failed — decoding error, rawData.count=\(rawData.count, privacy: .public)")
        case .rateLimited(let retryAfter, let endpoint, let serverHost):
            let retryAfterStr = retryAfter.map { "\($0)" } ?? "nil"
            Logger.server.error("Connection test failed — rate limited endpoint=\(endpoint, privacy: .public) host=\(serverHost ?? "nil", privacy: .public) retryAfterSecs=\(retryAfterStr, privacy: .public)")
        case .invalidConfiguration(let reason):
            Logger.server.error("Connection test failed — invalidConfiguration: \(reason, privacy: .public)")
        case .insecureRedirect(let from, let to):
            Logger.server.error("Connection test failed — insecureRedirect from=\(from.host ?? "nil", privacy: .public) to=\(to.host ?? "nil", privacy: .public)")
        }

        switch sonic {
        case .network(let urlError):
            if sonic.isDNSFailure { return .dnsFailure }
            if sonic.isCertificateError { return .certificate }
            switch urlError.code {
            case .appTransportSecurityRequiresSecureConnection:
                return .atsBlocked
            case .timedOut:
                return .timeout
            default:
                return .cannotConnect
            }
        case .httpError(let statusCode, _, _):
            if statusCode == 401 || statusCode == 403 { return .unauthorized }
            return .httpError(statusCode: statusCode)
        case .api(let apiError):
            if sonic.isAuthenticationFailure { return .unauthorized }
            return .subsonicError(code: apiError.code, message: apiError.message)
        case .decoding:
            return .notSubsonicServer
        case .rateLimited:
            return .httpError(statusCode: 429)
        case .invalidConfiguration:
            return .invalidConfiguration
        case .insecureRedirect:
            return .insecureRedirect
        }
    }

    private func validateHeaders(_ headers: [String: String]) throws {
        for (key, value) in headers {
            guard HeaderValidator.isValidName(key) else {
                throw CassetteError.invalidHeaderName(key: key)
            }
            guard HeaderValidator.isValidValue(value) else {
                throw CassetteError.invalidHeaderValue(key: key)
            }
        }
    }
}
