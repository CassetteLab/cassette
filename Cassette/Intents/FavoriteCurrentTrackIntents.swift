// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AppIntents

/// "Add this song to my favorites", for Siri and the Shortcuts app.
///
/// Two intents rather than a toggle: said twice by mistake, "add" must not take the track out.
nonisolated struct AddCurrentTrackToFavoritesIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Current Song to Favorites"
    static let description = IntentDescription("Adds the song playing in Cassette to your favorites, on this device and on your server.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let title = try await CurrentTrackFavorite.set(true)
        return .result(dialog: "Added \(title) to your favorites.")
    }
}

nonisolated struct RemoveCurrentTrackFromFavoritesIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove Current Song from Favorites"
    static let description = IntentDescription("Removes the song playing in Cassette from your favorites, on this device and on your server.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let title = try await CurrentTrackFavorite.set(false)
        return .result(dialog: "Removed \(title) from your favorites.")
    }
}

nonisolated enum CurrentTrackFavoriteError: Error, CustomLocalizedStringResourceConvertible {
    case nothingPlaying
    case serverUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingPlaying: "No song is playing in Cassette."
        case .serverUnavailable: "Your server could not be reached, so your favorites were not changed."
        }
    }
}

nonisolated enum CurrentTrackFavorite {
    /// Returns the title of the track, for Siri to say.
    static func set(_ favorite: Bool) async throws -> String {
        guard let container = await AppContainer.launched() else { throw CurrentTrackFavoriteError.nothingPlaying }
        let title: String?
        do {
            title = try await container.nowPlayingService.setCurrentTrackFavorite(favorite)
        } catch {
            // The original may carry the server's address, and Siri would read it out loud.
            throw CurrentTrackFavoriteError.serverUnavailable
        }
        guard let title else { throw CurrentTrackFavoriteError.nothingPlaying }
        return title
    }
}

nonisolated struct CassetteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddCurrentTrackToFavoritesIntent(),
            phrases: [
                "Add this song to my favorites in \(.applicationName)",
                "Favorite this song in \(.applicationName)",
                "I like this song in \(.applicationName)",
            ],
            shortTitle: "Add to Favorites",
            systemImageName: "heart"
        )
        AppShortcut(
            intent: RemoveCurrentTrackFromFavoritesIntent(),
            phrases: [
                "Remove this song from my favorites in \(.applicationName)",
                "Unfavorite this song in \(.applicationName)",
            ],
            shortTitle: "Remove from Favorites",
            systemImageName: "heart.slash"
        )
    }
}
