// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import Intents
import OSLog

/// Answers the requests Siri understands as music: "play …", "I like this song", "add this to my playlist".
///
/// Nothing to set up and no phrase to learn: Siri does the understanding, and calls the app that plays
/// the listener's music. The Shortcuts phrases stay beside it for whoever built something with them.
nonisolated final class SiriMediaHandler: NSObject, Sendable {
    /// A little under the time after which Siri says the app did not answer.
    private static let answerLimit: Duration = .seconds(8)

    private enum Outcome {
        case items([VoiceMediaItem])
        case failure(VoiceMediaError)
    }

    private func find(_ search: INMediaSearch?) async -> Outcome {
        guard let request = VoiceMediaRequest(search) else { return .failure(.notSupported) }
        return await outcome { try await VoiceMediaService.launched().find(request) }
    }

    private func outcome(_ work: @escaping @Sendable () async throws -> [VoiceMediaItem]) async -> Outcome {
        do {
            return .items(try await VoiceDeadline.run(Self.answerLimit, operation: work))
        } catch let error as VoiceMediaError {
            return .failure(error)
        } catch {
            return .failure(.serverUnavailable)
        }
    }

    /// Resolved items come back as identifiers. A suggestion on the lock screen skips the resolving, and
    /// brings its own.
    private static func item(
        identifier: String?, title: String?, request: VoiceMediaRequest?
    ) async throws -> VoiceMediaItem {
        let service = try await VoiceMediaService.launched()
        if let identifier { return try await service.item(for: identifier, title: title ?? "") }
        guard let request else { throw VoiceMediaError.notSupported }
        guard let first = try await service.find(request).first else { throw VoiceMediaError.notFound }
        return first
    }
}

// MARK: - Play

extension SiriMediaHandler: INPlayMediaIntentHandling {
    func resolveMediaItems(for intent: INPlayMediaIntent) async -> [INPlayMediaMediaItemResolutionResult] {
        switch await find(intent.mediaSearch) {
        case .items(let items): INPlayMediaMediaItemResolutionResult.successes(with: items.map(\.intentItem))
        case .failure(.notSignedIn): [.unsupported(forReason: .loginRequired)]
        case .failure(.serverUnavailable): [.unsupported(forReason: .serviceUnavailable)]
        case .failure(.notSupported): [.unsupported(forReason: .unsupportedMediaType)]
        case .failure(.notFound), .failure(.nothingPlaying): [.unsupported()]
        }
    }

    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let chosen = intent.mediaItems?.first ?? intent.mediaContainer
        let (identifier, title) = (chosen?.identifier, chosen?.title)
        let request = VoiceMediaRequest(intent.mediaSearch)
        let options = VoicePlaybackOptions(intent)
        let code: INPlayMediaIntentResponseCode
        do {
            try await VoiceDeadline.run(Self.answerLimit, finishesLate: true) {
                // Launched in the background, the app is only kept awake once music plays.
                let result: Result<Void, any Error> = await BackgroundActivity.run("siri-play") {
                    do {
                        let item = try await Self.item(identifier: identifier, title: title, request: request)
                        try await VoiceMediaService.launched().play(item, options: options)
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }
                try result.get()
            }
            code = .success
        } catch CassetteError.timeout {
            code = .inProgress
        } catch VoiceMediaError.notSignedIn {
            code = .failureRequiringAppLaunch
        } catch VoiceMediaError.notSupported {
            code = .failureUnknownMediaType
        } catch {
            code = .failure
        }
        Logger.siri.info("Play request answered with code \(code.rawValue, privacy: .public)")
        return INPlayMediaIntentResponse(code: code, userActivity: nil)
    }
}

// MARK: - Like and dislike

extension SiriMediaHandler: INUpdateMediaAffinityIntentHandling {
    func resolveMediaItems(
        for intent: INUpdateMediaAffinityIntent
    ) async -> [INUpdateMediaAffinityMediaItemResolutionResult] {
        // "I like this" comes without a search when Siri takes the song for granted.
        let found = if let search = intent.mediaSearch, VoiceMediaRequest(search)?.isOpenEnded != true {
            await find(search)
        } else {
            await outcome { try await VoiceMediaService.launched().find(VoiceMediaRequest(refersToCurrent: true)) }
        }
        return switch found {
        case .items(let items):
            // One only: liking the runners-up too would fill the favorites with strangers.
            INUpdateMediaAffinityMediaItemResolutionResult.successes(with: items.prefix(1).map(\.intentItem))
        case .failure(.notSignedIn): [.unsupported(forReason: .loginRequired)]
        case .failure(.serverUnavailable): [.unsupported(forReason: .serviceUnavailable)]
        case .failure(.notSupported): [.unsupported(forReason: .unsupportedMediaType)]
        case .failure(.notFound), .failure(.nothingPlaying): [.unsupported()]
        }
    }

    func handle(intent: INUpdateMediaAffinityIntent) async -> INUpdateMediaAffinityIntentResponse {
        let chosen = intent.mediaItems?.first
        let (identifier, title) = (chosen?.identifier, chosen?.title)
        // Cassette has favorites and no thumbs down, so disliking takes a song out of them.
        let favorite: Bool? = switch intent.affinityType {
        case .like: true
        case .dislike: false
        case .unknown: nil
        @unknown default: nil
        }
        guard let favorite else { return INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil) }
        do {
            try await VoiceDeadline.run(Self.answerLimit, finishesLate: true) {
                let service = try await VoiceMediaService.launched()
                var item: VoiceMediaItem?
                if let identifier { item = try await service.item(for: identifier, title: title ?? "") }
                try await service.setFavorite(favorite, item: item)
            }
            return INUpdateMediaAffinityIntentResponse(code: .success, userActivity: nil)
        } catch VoiceMediaError.notSignedIn {
            return INUpdateMediaAffinityIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        } catch {
            return INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil)
        }
    }
}

// MARK: - Add to a playlist

extension SiriMediaHandler: INAddMediaIntentHandling {
    func resolveMediaItems(for intent: INAddMediaIntent) async -> [INAddMediaMediaItemResolutionResult] {
        let found = if let search = intent.mediaSearch, VoiceMediaRequest(search)?.isOpenEnded != true {
            await find(search)
        } else {
            await outcome { try await VoiceMediaService.launched().find(VoiceMediaRequest(refersToCurrent: true)) }
        }
        return switch found {
        case .items(let items): INAddMediaMediaItemResolutionResult.successes(with: items.prefix(1).map(\.intentItem))
        case .failure(.notSignedIn): [.unsupported(forReason: .loginRequired)]
        case .failure(.serverUnavailable): [.unsupported(forReason: .serviceUnavailable)]
        case .failure(.notSupported): [.unsupported(forReason: .unsupportedMediaType)]
        case .failure(.notFound), .failure(.nothingPlaying): [.unsupported()]
        }
    }

    func resolveMediaDestination(for intent: INAddMediaIntent) async -> INAddMediaMediaDestinationResolutionResult {
        guard case .playlist(let name)? = intent.mediaDestination, !VoiceMediaRequest.namesFavorites(name) else {
            return INAddMediaMediaDestinationResolutionResult(mediaDestinationResolutionResult: .success(with: .library))
        }
        let found = try? await VoiceDeadline.run(Self.answerLimit) {
            try await VoiceMediaService.launched().playlist(named: name)
        }
        guard let found else { return .unsupported(forReason: .playlistNameNotFound) }
        return INAddMediaMediaDestinationResolutionResult(
            mediaDestinationResolutionResult: .success(with: .playlist(found.title))
        )
    }

    func handle(intent: INAddMediaIntent) async -> INAddMediaIntentResponse {
        let chosen = intent.mediaItems?.first
        let (identifier, title) = (chosen?.identifier, chosen?.title)
        let playlistName = intent.mediaDestination?.playlistName
        do {
            try await VoiceDeadline.run(Self.answerLimit, finishesLate: true) {
                let service = try await VoiceMediaService.launched()
                let item = try await Self.item(
                    identifier: identifier, title: title, request: VoiceMediaRequest(refersToCurrent: true)
                )
                if let playlistName, !VoiceMediaRequest.namesFavorites(playlistName) {
                    let playlist = try await service.playlist(named: playlistName)
                    try await service.add(item, toPlaylist: playlist.id)
                } else {
                    // The music is already in the library: adding it "to my library" means keeping it close.
                    try await service.setFavorite(true, item: item)
                }
            }
            return INAddMediaIntentResponse(code: .success, userActivity: nil)
        } catch CassetteError.timeout {
            return INAddMediaIntentResponse(code: .inProgress, userActivity: nil)
        } catch VoiceMediaError.notSignedIn {
            return INAddMediaIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        } catch {
            return INAddMediaIntentResponse(code: .failure, userActivity: nil)
        }
    }
}
#endif
