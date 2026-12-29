// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AppIntents
import MediaPlayer

/// Tells Siri AI which song "this song" is.
nonisolated enum NowPlayingEntity {
    /// Adds the playing song to the now-playing info, on systems that read it.
    static func add(songId: String?, to info: inout [String: Any]) {
        guard #available(iOS 27.0, macOS 27.0, *), let songId else { return }
        let identifier = EntityIdentifier(
            for: SongEntity.self, identifier: VoiceMediaItem.songIdentifier(songId)
        )
        guard let entity = MPAppEntityIdentifier(entityIdentifier: identifier) else { return }
        info[MPNowPlayingInfoPropertyAppEntityIdentifiers] = [entity]
    }
}
