// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// How to reach a server, beyond its address and account. Most servers need none of it.
nonisolated struct ServerConnectionOptions: Sendable, Equatable {
    /// Sends the password instead of a salted token, for servers that cannot check one.
    var usesLegacyPasswordAuth = false
    /// Second address, used whenever it responds.
    var localBaseURL: String?

    init(usesLegacyPasswordAuth: Bool = false, localBaseURL: String? = nil) {
        self.usesLegacyPasswordAuth = usesLegacyPasswordAuth
        let trimmed = localBaseURL?.trimmingCharacters(in: .whitespaces)
        self.localBaseURL = trimmed?.isEmpty == false ? trimmed : nil
    }
}
