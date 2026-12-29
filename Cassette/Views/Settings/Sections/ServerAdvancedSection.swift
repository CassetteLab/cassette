// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// The parts of a server's connection most people never touch, for both the form that adds a
/// server and the one that edits it.
struct ServerAdvancedSection: View {
    @Binding var localURL: String
    @Binding var usesLegacyPasswordAuth: Bool

    var body: some View {
        Section {
            TextField("http://192.168.1.10:4533", text: $localURL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
        } header: {
            Text("Local Address")
        } footer: {
            Text("Optional. Used instead of the main address whenever it answers, for example on your home network.")
        }

        Section {
            Toggle("Legacy Authentication", isOn: $usesLegacyPasswordAuth)
        } footer: {
            Text("Sends your password itself instead of a token. Only for servers that require it, such as Nextcloud Music, and only over HTTPS.")
        }
    }
}
