// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Network
import OSLog

/// Wraps NWPathMonitor and keeps ServerState.isNetworkAvailable in sync.
/// Start once from AppContainer; safe to call from any context.
final class NetworkMonitor: Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "app.cassette.network", qos: .utility)

    /// `onPathChange` receives whether a server on the same local network could be reached.
    func start(serverState: ServerState, onPathChange: @escaping @Sendable (Bool) async -> Void) {
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            let isLocalNetworkPossible = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                serverState.isNetworkAvailable = online
                serverState.isExpensive = expensive
                serverState.hasResolvedNetworkPath = true
            }
            if online {
                Task { await onPathChange(isLocalNetworkPossible) }
            }
        }
        monitor.start(queue: queue)
        Logger.network.debug("NetworkMonitor started.")
    }

    func stop() {
        monitor.cancel()
    }
}
