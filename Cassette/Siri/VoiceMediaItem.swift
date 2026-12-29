// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// An album, artist, playlist or station, by the little Siri needs to name it.
nonisolated struct VoiceMediaReference: Sendable, Hashable {
    let id: String
    let title: String
    var artist: String?
}

/// Something that can be asked for by voice.
nonisolated enum VoiceMediaItem: Sendable, Hashable {
    case song(DisplayableSong)
    case album(VoiceMediaReference)
    case artist(VoiceMediaReference)
    case playlist(VoiceMediaReference)
    case station(VoiceMediaReference)
    case genre(String)
    case favorites
    /// Anything from the library, in random order.
    case shuffledLibrary
    /// The queue left where it was.
    case resume
    /// More music like what is playing.
    case similarToCurrent

    /// The name Siri says.
    var title: String {
        switch self {
        case .song(let song): song.title
        case .album(let item), .artist(let item), .playlist(let item), .station(let item): item.title
        case .genre(let name): name
        case .favorites: String(localized: "Favorites")
        case .shuffledLibrary, .resume, .similarToCurrent: "Cassette"
        }
    }

    var artist: String? {
        switch self {
        case .song(let song): song.artist
        case .album(let item): item.artist
        default: nil
        }
    }

    // MARK: - Identifier

    /// Stable across launches: Siri hands it back to play a suggestion days later.
    var identifier: String {
        switch self {
        case .song(let song): Self.songIdentifier(song.id)
        case .album(let item): "album|\(item.id)"
        case .artist(let item): "artist|\(item.id)"
        case .playlist(let item): "playlist|\(item.id)"
        case .station(let item): "station|\(item.id)"
        case .genre(let name): "genre|\(name)"
        case .favorites: "favorites"
        case .shuffledLibrary: "library"
        case .resume: "resume"
        case .similarToCurrent: "similar"
        }
    }

    static func songIdentifier(_ id: String) -> String { "song|\(id)" }

    /// What an identifier points to. A song comes back as its id alone: its metadata has to be read again.
    enum Pointer: Equatable {
        case item(VoiceMediaItem)
        case song(id: String)
    }

    static func pointer(from identifier: String, title: String = "") -> Pointer? {
        let parts = identifier.split(separator: "|", maxSplits: 1).map(String.init)
        guard let kind = parts.first else { return nil }
        guard parts.count == 2 else {
            switch kind {
            case "favorites": return .item(.favorites)
            case "library": return .item(.shuffledLibrary)
            case "resume": return .item(.resume)
            case "similar": return .item(.similarToCurrent)
            default: return nil
            }
        }
        let reference = VoiceMediaReference(id: parts[1], title: title)
        switch kind {
        case "song": return .song(id: parts[1])
        case "album": return .item(.album(reference))
        case "artist": return .item(.artist(reference))
        case "playlist": return .item(.playlist(reference))
        case "station": return .item(.station(reference))
        case "genre": return .item(.genre(parts[1]))
        default: return nil
        }
    }
}
