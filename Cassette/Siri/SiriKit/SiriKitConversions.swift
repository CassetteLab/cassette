// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import Intents

extension VoiceMediaRequest {
    /// Nil for what Cassette does not play: podcasts, audiobooks, films.
    nonisolated init?(_ search: INMediaSearch?) {
        self.init()
        guard let search else { return }
        switch search.mediaType {
        case .song: kind = .song
        case .album: kind = .album
        case .artist: kind = .artist
        case .playlist: kind = .playlist
        case .musicStation, .radioStation, .station, .algorithmicRadioStation: kind = .station
        case .podcastShow, .podcastEpisode, .podcastPlaylist, .podcastStation, .audioBook,
             .movie, .tvShow, .tvShowEpisode, .musicVideo, .news:
            return nil
        case .unknown, .music, .genre: kind = .any
        @unknown default: kind = .any
        }
        name = search.mediaName
        artist = search.artistName
        album = search.albumName
        genres = search.genreNames ?? []
        moods = search.moodNames ?? []
        order = search.sortOrder == .newest ? .newest : .any
        refersToCurrent = search.reference == .currentlyPlaying
    }
}

extension VoicePlaybackOptions {
    nonisolated init(_ intent: INPlayMediaIntent) {
        self.init()
        shuffled = intent.playShuffled
        switch intent.playbackRepeatMode {
        case .none: repeatMode = .off
        case .all: repeatMode = .all
        case .one: repeatMode = .one
        case .unknown: repeatMode = nil
        @unknown default: repeatMode = nil
        }
        switch intent.playbackQueueLocation {
        case .next: position = .next
        case .later: position = .later
        case .unknown, .now: position = .now
        @unknown default: position = .now
        }
    }
}

extension VoiceMediaItem {
    nonisolated var intentItem: INMediaItem {
        let type: INMediaItemType = switch self {
        case .song: .song
        case .album: .album
        case .artist: .artist
        case .playlist, .favorites: .playlist
        case .station: .radioStation
        case .genre: .genre
        case .shuffledLibrary, .resume, .similarToCurrent: .music
        }
        return INMediaItem(identifier: identifier, title: title, type: type, artwork: nil, artist: artist)
    }
}
#endif
