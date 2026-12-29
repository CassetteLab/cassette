// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// "Go to Artist" for a song: one button, or the list of its artists when the server credits several.
struct GoToArtistMenuItem: View {
    let song: DisplayableSong?
    var showsIcon = true
    /// Opens the only artist there is.
    let action: () -> Void

    var body: some View {
        if let artists = song?.artists {
            Menu {
                SongArtistButtons(artists: artists)
            } label: {
                label
            }
        } else {
            Button(action: action) { label }
        }
    }

    @ViewBuilder
    private var label: some View {
        if showsIcon {
            Label("Go to Artist", systemImage: "music.mic")
        } else {
            Text("Go to Artist")
        }
    }
}

struct SongArtistButtons: View {
    let artists: [SongArtist]

    var body: some View {
        ForEach(artists) { artist in
            Button(artist.name) {
                postNavigateToArtist(artistId: artist.id, artistName: artist.name, coverArtId: nil)
            }
        }
    }
}
