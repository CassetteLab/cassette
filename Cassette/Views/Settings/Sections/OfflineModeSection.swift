// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// The switch that keeps the app on what is stored on this device.
struct OfflineModeSection: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { container?.serverState.isOfflineModeEnabled ?? false },
                set: { container?.serverState.isOfflineModeEnabled = $0 }
            )) {
                Label {
                    Text("Offline Mode")
                } icon: {
                    SettingsIcon(systemImage: "wifi.slash", color: .gray)
                }
            }
        } footer: {
            Text("Only plays music stored on this device, without contacting your server.")
        }
    }
}
