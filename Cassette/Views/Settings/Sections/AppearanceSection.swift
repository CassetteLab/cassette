// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

struct AppearanceSection: View {
    @AppStorage(PlaylistTheme.tintKey) private var isArtworkTintEnabled = true

    var body: some View {
        Section {
            Toggle(isOn: $isArtworkTintEnabled) {
                Label {
                    Text("Colored Backgrounds")
                } icon: {
                    SettingsIcon(systemImage: "paintpalette.fill", color: .orange)
                }
            }
        } footer: {
            Text("Tints playlist, album and artist pages with the color of their cover. Turn it off for a plain light or dark background.")
        }
    }
}
