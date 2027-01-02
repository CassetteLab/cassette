// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

// MARK: - Player navigation helpers

func postNavigateToAlbum(track: DisplayableSong) {
    guard let albumId = track.albumId else { return }
    NotificationCenter.default.post(
        name: .cassetteNavigateToAlbum,
        object: nil,
        userInfo: [
            "albumId":   albumId,
            "albumName": track.albumName ?? "",
            "coverArtId": track.coverArtId as Any
        ]
    )
}

func postNavigateToArtist(track: DisplayableSong) {
    guard let artistId = track.artistId else { return }
    postNavigateToArtist(artistId: artistId, artistName: track.artist ?? "", coverArtId: track.coverArtId)
}

func postNavigateToArtist(artistId: String, artistName: String, coverArtId: String?) {
    NotificationCenter.default.post(
        name: .cassetteNavigateToArtist,
        object: nil,
        userInfo: [
            "artistId":   artistId,
            "artistName": artistName,
            "coverArtId": coverArtId as Any
        ]
    )
}

func postNavigateToPlaylist(playlistId: String, name: String, coverArtId: String?) {
    NotificationCenter.default.post(
        name: .cassetteNavigateToPlaylist,
        object: nil,
        userInfo: [
            "playlistId": playlistId,
            "name":       name,
            "coverArtId": coverArtId as Any
        ]
    )
}

/// A playlist was deleted (server-confirmed) from a detail surface. The playlist list observes this to reload,
/// so the deleted playlist disappears on return without a manual refresh — and without an `.onAppear` reload.
func postPlaylistDeleted() {
    NotificationCenter.default.post(name: .cassettePlaylistDeleted, object: nil)
}

/// A playlist was created or edited on the server from this app. The playlist list observes it to reload.
/// `addedTo` names the playlist songs were added to, for its own screen if it is open.
func postPlaylistChanged(addedTo playlistId: String? = nil) {
    NotificationCenter.default.post(
        name: .cassettePlaylistChanged, object: nil, userInfo: playlistId.map { ["addedTo": $0] }
    )
}

extension View {
    /// Runs when songs were added to this playlist from elsewhere in the app, such as the player.
    func onSongsAdded(toPlaylist playlistId: String, perform action: @escaping () async -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .cassettePlaylistChanged)) { note in
            guard note.userInfo?["addedTo"] as? String == playlistId else { return }
            Task { await action() }
        }
    }
}

extension Notification.Name {
    static let cassetteTogglePlayPause = Notification.Name("cassette.togglePlayPause")
    static let cassetteSkipNext = Notification.Name("cassette.skipNext")
    static let cassetteSkipPrevious = Notification.Name("cassette.skipPrevious")
    static let cassetteFocusSearch = Notification.Name("cassette.focusSearch")
    static let cassetteToggleShuffle = Notification.Name("cassette.toggleShuffle")
    static let cassetteToggleRepeat = Notification.Name("cassette.toggleRepeat")
    static let cassetteToggleQueue = Notification.Name("cassette.toggleQueue")
    /// Posted by the Playback menu shortcut; the macOS root view owns the toggle.
    static let cassetteToggleFavorite = Notification.Name("cassette.toggleFavorite")
    /// Posted after a favorite changed outside a view, so the player surfaces re-read it
    /// instead of each one guessing when its own copy went stale.
    static let cassetteFavoriteDidChange = Notification.Name("cassette.favoriteDidChange")
    static let cassetteSeekBackward = Notification.Name("cassette.seekBackward")
    static let cassetteSeekForward = Notification.Name("cassette.seekForward")
    static let cassetteOpenFullPlayer = Notification.Name("cassette.openFullPlayer")
    static let cassetteOpenFullPlayerLyrics = Notification.Name("cassette.openFullPlayerLyrics")
    static let cassetteSelectAlbums = Notification.Name("cassette.selectAlbums")
    static let cassetteNavigateToAlbum    = Notification.Name("cassetteNavigateToAlbum")
    static let cassetteNavigateToArtist   = Notification.Name("cassetteNavigateToArtist")
    static let cassetteNavigateToPlaylist = Notification.Name("cassetteNavigateToPlaylist")
    static let cassettePlaylistDeleted    = Notification.Name("cassette.playlistDeleted")
    static let cassettePlaylistChanged    = Notification.Name("cassette.playlistChanged")
    static let cassetteNavigateBack       = Notification.Name("cassette.navigateBack")
}
