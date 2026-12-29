// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// The switch that stops Cassette from keeping its weekly mood playlists on the server.
struct MoodPlaylistsSection: View {
    @AppStorage(MoodPreferences.enabledKey) private var isEnabled = true

    var body: some View {
        Section {
            Toggle(isOn: $isEnabled) {
                Label {
                    Text("Create Mood Playlists")
                } icon: {
                    SettingsIcon(systemImage: "face.smiling", color: .pink)
                }
            }
        } footer: {
            Text("Each week Cassette builds five mood playlists (Night, Energetic, Workout, Chill, Focus) on your server. Turn this off to stop creating and refreshing them. Playlists already on your server are left alone: delete them there, or hide them with the filter in Playlists.")
        }
    }
}
