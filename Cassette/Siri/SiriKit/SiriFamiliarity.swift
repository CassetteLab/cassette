// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import Intents
import OSLog
import SwiftSonic
import UIKit

/// Teaches Siri that this listener's music lives in Cassette.
///
/// Saying "play some music" without "in Cassette" works once Siri has picked Cassette as the app for
/// music. No app can choose that for itself. What it can do is say how much it holds, what its
/// playlists are called, and what gets played by hand, which is what this does.
nonisolated enum SiriFamiliarity {
    /// Siri keeps the first ones when there are too many, so the favorites go first.
    private static let vocabularyLimit = 500

    // MARK: - Listening habits

    /// Tells Siri about music started by hand.
    static func donate(_ tracks: [DisplayableSong], startIndex: Int) {
        // Playing what Siri was asked for already counts, and it knows.
        guard !VoiceMediaService.isHandlingRequest, let item = container(of: tracks, startIndex: startIndex) else { return }
        let intent = INPlayMediaIntent(mediaItems: [item.intentItem], mediaContainer: item.intentItem)
        let interaction = INInteraction(intent: intent, response: INPlayMediaIntentResponse(code: .success, userActivity: nil))
        interaction.groupIdentifier = donationGroup
        interaction.donate { @Sendable error in
            if let error { Logger.siri.debug("Donation refused: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private static let donationGroup = "playback"

    /// What the listener chose, rather than the track it began with: an album or an artist when the whole
    /// queue belongs to one.
    static func container(of tracks: [DisplayableSong], startIndex: Int) -> VoiceMediaItem? {
        guard tracks.indices.contains(startIndex) else { return nil }
        let first = tracks[startIndex]
        guard tracks.count > 1 else { return .song(first) }
        if let id = first.albumId, let name = first.albumName, tracks.allSatisfy({ $0.albumId == id }) {
            return .album(VoiceMediaReference(id: id, title: name, artist: first.artist))
        }
        if let id = first.artistId, let name = first.artist, tracks.allSatisfy({ $0.artistId == id }) {
            return .artist(VoiceMediaReference(id: id, title: name))
        }
        return .song(first)
    }

    // MARK: - Permission

    /// Asked the first time music is started by hand, not at launch: by then the question makes sense.
    /// iOS shows it once and remembers the answer.
    @MainActor
    static func requestAuthorizationIfNeeded() {
        guard INPreferences.siriAuthorizationStatus() == .notDetermined,
              UIApplication.shared.applicationState == .active
        else { return }
        requestAuthorization()
    }

    /// Outside the main actor: iOS answers on a queue of its own.
    private static func requestAuthorization() {
        INPreferences.requestSiriAuthorization { @Sendable status in
            guard status == .authorized else { return }
            Task {
                guard let container = await AppContainer.launched() else { return }
                await refresh(container: container)
            }
        }
    }

    // MARK: - Vocabulary

    /// Gives Siri the names it has to recognise. Without a server, takes back everything it was told.
    @MainActor
    static func refresh(container: AppContainer) async {
        guard container.serverState.activeServer != nil else {
            forget()
            return
        }
        guard INPreferences.siriAuthorizationStatus() == .authorized, container.serverState.isOnline else { return }

        let library = container.libraryService
        guard let artists = try? await library.artists().flatMap(\.artist),
              let playlists = try? await library.playlists()
        else { return }

        let favorites = container.favoritesService
        let ranked = artists.filter { favorites.isFavorite(itemType: .artist, itemId: $0.id) }
            + artists.sorted { ($0.albumCount ?? 0) > ($1.albumCount ?? 0) }
        let vocabulary = INVocabulary.shared()
        vocabulary.setVocabularyStrings(names(ranked.map(\.name)), of: .mediaMusicArtistName)
        vocabulary.setVocabularyStrings(names(playlists.map(\.name)), of: .mediaPlaylistTitle)

        let context = INMediaUserContext()
        context.numberOfLibraryItems = artists.reduce(playlists.count) { $0 + ($1.albumCount ?? 0) }
        context.becomeCurrent()
        Logger.siri.info("Siri knows \(playlists.count, privacy: .public) playlists and \(min(artists.count, vocabularyLimit), privacy: .public) artists")
    }

    /// Someone who removed their server should not leave its contents behind with Siri.
    private static func forget() {
        INVocabulary.shared().removeAllVocabularyStrings()
        INInteraction.delete(with: donationGroup) { @Sendable _ in }
    }

    private static func names(_ names: [String]) -> NSOrderedSet {
        let unique = NSMutableOrderedSet()
        for name in names where !name.isEmpty && unique.count < vocabularyLimit { unique.add(name) }
        return unique
    }
}
#endif
