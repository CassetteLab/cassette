// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AppIntents
import MediaIntents

// What Siri AI can ask of a music app, from iOS 27 and macOS 27. The system chooses these by their
// schema: there is no phrase to declare and nothing for the listener to set up.

/// Finds what a request is about, before Siri plays it or likes it.
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct AudioItemQuery: IntentValueQuery {
    func values(for input: AudioSearch) async throws -> [AudioItem] {
        let service = try await VoiceMediaService.launched()
        let items: [VoiceMediaItem]
        do {
            items = switch input.criteria {
            case .searchQuery(let query): try await service.find(query: query)
            case .unspecified: try await service.find(VoiceMediaRequest())
            // Links to other services, and a self-hosted library has none of its own.
            case .url: []
            @unknown default: []
            }
        } catch VoiceMediaError.notFound {
            return []
        }
        return items.compactMap { AudioItem($0) }
    }
}

@available(iOS 27.0, macOS 27.0, *)
@AppEnum(schema: .audio.playbackAttributes)
nonisolated enum PlaybackAttributes: String {
    case shuffle
    case `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .shuffle: "Shuffle",
        .repeat: "Repeat",
    ]
}

@available(iOS 27.0, macOS 27.0, *)
@AppEnum(schema: .audio.queueInsertionLocation)
nonisolated enum QueueInsertionLocation: String {
    case next
    case tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "Play Next",
        .tail: "Add to Queue",
    ]
}

@available(iOS 27.0, macOS 27.0, *)
@AppEnum(schema: .audio.affinityState)
nonisolated enum AffinityState: String {
    case like
    case dislike
    case unset

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .like: "Add to Favorites",
        .dislike: "Dislike",
        .unset: "Remove from Favorites",
    ]
}

/// Required by the schema. Cassette starts fast enough not to prepare a queue ahead.
@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct WarmupAudioQueueResult {
    struct Query: EntityStringQuery {
        func entities(for identifiers: [String]) async throws -> [WarmupAudioQueueResult] { [] }
        func entities(matching string: String) async throws -> [WarmupAudioQueueResult] { [] }
    }

    static let defaultQuery = Query()

    let id: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Cassette") }
}

@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
    var audioEntity: AudioItem
    var playbackAttributes: Set<PlaybackAttributes>
    var warmupAudioQueueResult: WarmupAudioQueueResult?
    var queueLocation: QueueInsertionLocation?

    func perform() async throws -> some IntentResult {
        var options = VoicePlaybackOptions()
        if playbackAttributes.contains(.shuffle) { options.shuffled = true }
        if playbackAttributes.contains(.repeat) { options.repeatMode = .all }
        options.position = switch queueLocation {
        case .next: .next
        case .tail: .later
        case nil: .now
        }
        let service = try await VoiceMediaService.launched()
        try await service.play(try await service.item(for: audioEntity.identifier), options: options)
        return .result()
    }
}

@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .audio.updateAudioAffinity)
struct UpdateAudioAffinityIntent {
    var affinityState: AffinityState
    var target: AudioItem

    func perform() async throws -> some IntentResult {
        let service = try await VoiceMediaService.launched()
        // Cassette has favorites and no thumbs down, so disliking takes a song out of them.
        try await service.setFavorite(affinityState == .like, item: try await service.item(for: target.identifier))
        return .result()
    }
}

@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .audio.addToPlaylist)
struct AddAudioToPlaylistIntent {
    var audioEntity: AudioItem
    var playlist: PlaylistEntity

    func perform() async throws -> some IntentResult {
        let service = try await VoiceMediaService.launched()
        let item = try await service.item(for: audioEntity.identifier)
        switch try await service.item(for: playlist.id) {
        case .playlist(let reference): try await service.add(item, toPlaylist: reference.id)
        case .favorites: try await service.setFavorite(true, item: item)
        default: throw VoiceMediaError.notSupported
        }
        return .result()
    }
}

/// "Play more like this."
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .audio.createStation)
struct CreateStationIntent {
    func perform() async throws -> some IntentResult {
        try await VoiceMediaService.launched().play(.similarToCurrent)
        return .result()
    }
}
