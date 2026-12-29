// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic
import OSLog

/// Single entry point for obtaining a playable URL for a given song.
/// Resolution order: downloaded → cached → stream.
/// PlayerService always calls this — it never contacts SwiftSonic directly.
actor MediaResolver: MediaResolverProtocol {
    private let downloadService: any DownloadServiceProtocol
    private let audioStreamCache: any AudioStreamCacheProtocol
    private let serverService: any ServerServiceProtocol
    private let serverState: ServerState
    private let streamingSettings: StreamingSettings

    init(
        downloadService: any DownloadServiceProtocol,
        audioStreamCache: any AudioStreamCacheProtocol,
        serverService: any ServerServiceProtocol,
        serverState: ServerState,
        streamingSettings: StreamingSettings
    ) {
        self.downloadService = downloadService
        self.audioStreamCache = audioStreamCache
        self.serverService = serverService
        self.serverState = serverState
        self.streamingSettings = streamingSettings
    }

    func resolve(songId: String, serverId: UUID) async throws -> MediaSource {
        // 1. Permanent download — always preferred, works offline.
        if let url = await downloadService.downloadedURL(forSongId: songId, serverId: serverId) {
            Logger.resolver.notice("[SOURCE] Resolved '\(songId, privacy: .public)' from permanent download.")
            return .downloaded(url)
        }

        // 2. Ephemeral cache — no network needed, bump LRU clock.
        if let url = await audioStreamCache.cachedURL(forSongId: songId, serverId: serverId) {
            await audioStreamCache.touch(songId: songId, serverId: serverId)
            Logger.resolver.notice("[SOURCE] Resolved '\(songId, privacy: .public)' from cache — no local download found.")
            return .cached(url)
        }

        // 3. Offline guard — no local copy available, device has no connectivity.
        let isOnline = await MainActor.run { serverState.isOnline }
        guard isOnline else {
            Logger.resolver.warning("'\(songId, privacy: .public)' not available offline.")
            throw CassetteError.offlineUnavailable(songId: songId)
        }

        // 4. Stream. Custom headers injected so AVPlayer reaches Cloudflare-protected hosts.
        // AVURLAssetHTTPHeaderFieldsKey is used at the PlayerService call site.
        // TODO(v1.x): trigger background cache write alongside the stream.
        let client = try await serverService.makeSwiftSonicClient()
        #if os(iOS)
        let format = await MainActor.run { streamingSettings.format(isExpensive: serverState.isExpensive) }
        #else
        let format = StreamFormat.automatic
        #endif
        let requestedURL = client.streamURL(id: songId, maxBitRate: format.subsonicMaxBitRate, format: format.subsonicFormat)
        guard let streamURL = requestedURL else {
            throw CassetteError.mediaNotFound(songId: songId)
        }
        let creds = try await serverService.activeCredentials()
        Logger.resolver.notice("[SOURCE] Resolved '\(songId, privacy: .public)' as server stream (\(format.rawValue, privacy: .public)) — no local download or cache found.")
        if format.isTranscode {
            return .transcodedStream(streamURL, customHeaders: creds.customHeaders, format: format)
        }
        return .stream(streamURL, customHeaders: creds.customHeaders)
    }

    func resolveRadio(_ station: InternetRadioStation) async throws -> MediaSource {
        guard let url = URL(string: station.streamUrl) else {
            Logger.resolver.error("Invalid stream URL for radio station '\(station.id, privacy: .public)': \(station.streamUrl, privacy: .private)")
            throw CassetteError.mediaNotFound(songId: station.id)
        }

        let isOnline = await MainActor.run { serverState.isOnline }
        guard isOnline else {
            Logger.resolver.warning("Radio '\(station.id, privacy: .public)' not available offline.")
            throw CassetteError.offlineUnavailable(songId: station.id)
        }

        let creds = try await serverService.activeCredentials()
        Logger.resolver.debug("Resolved radio '\(station.id, privacy: .public)' as live stream.")
        return .liveStream(url, customHeaders: creds.customHeaders, stationId: station.id)
    }
}
