// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic
import OSLog

actor RadioService: RadioServiceProtocol {
    private let serverService: any ServerServiceProtocol
    private var lastClient: SwiftSonicClient?
    private var stationsCache: [InternetRadioStation]?

    init(serverService: any ServerServiceProtocol) {
        self.serverService = serverService
    }

    // MARK: - Client

    private func client() async throws -> SwiftSonicClient {
        let current = try await serverService.makeSwiftSonicClient()
        // A different client means a different server or address: its stations are not these ones.
        if current !== lastClient {
            lastClient = current
            stationsCache = nil
        }
        return current
    }

    // MARK: - Read

    func listStations(forceRefresh: Bool = false) async throws -> [InternetRadioStation] {
        if !forceRefresh, let cached = stationsCache { return cached }
        let stations = try await client().getInternetRadioStations()
        stationsCache = stations
        Logger.radio.debug("Fetched \(stations.count) radio station(s).")
        return stations
    }

    func cachedStations() async -> [InternetRadioStation]? {
        stationsCache
    }

    func clearCache() async {
        stationsCache = nil
        Logger.radio.debug("Radio station cache cleared.")
    }
}
