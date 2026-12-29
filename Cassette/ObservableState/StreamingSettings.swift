// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Observation

/// Streaming quality preferences persisted in UserDefaults.
/// `MediaResolver` reads them each time it resolves a track, so a change applies from the next track.
@Observable
@MainActor
final class StreamingSettings {
    var wifiFormat: StreamFormat {
        didSet { defaults.set(wifiFormat.rawValue, forKey: Self.wifiFormatKey) }
    }

    var cellularFormat: StreamFormat {
        didSet { defaults.set(cellularFormat.rawValue, forKey: Self.cellularFormatKey) }
    }

    private static let wifiFormatKey = "cassette.streaming.format.wifi"
    private static let cellularFormatKey = "cassette.streaming.format.cellular"

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        wifiFormat = defaults.string(forKey: Self.wifiFormatKey).flatMap(StreamFormat.init) ?? .automatic
        cellularFormat = defaults.string(forKey: Self.cellularFormatKey).flatMap(StreamFormat.init) ?? .automatic
    }

    /// - Parameter isExpensive: `ServerState.isExpensive` — cellular or a personal hotspot.
    func format(isExpensive: Bool) -> StreamFormat {
        isExpensive ? cellularFormat : wifiFormat
    }
}
