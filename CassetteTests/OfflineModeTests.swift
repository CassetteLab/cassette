// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Testing
@testable import Cassette

@Suite("Offline mode", .serialized)
@MainActor
struct OfflineModeTests {
    @Test("offline by choice wins over an available network, and is remembered")
    func choiceWins() {
        let previous = UserDefaults.standard.object(forKey: ServerState.offlineModeKey)
        defer { UserDefaults.standard.set(previous, forKey: ServerState.offlineModeKey) }
        let state = ServerState()
        state.isOfflineModeEnabled = false
        #expect(state.isOnline)

        state.isOfflineModeEnabled = true
        #expect(!state.isOnline)
        #expect(ServerState().isOfflineModeEnabled)

        state.isOfflineModeEnabled = false
        state.isNetworkAvailable = false
        #expect(!state.isOnline)
    }
}
