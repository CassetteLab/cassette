// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// Chooses which sections Home shows, and in which order.
struct CustomizeHomeSheet: View {
    @AppStorage(HomeLayout.storageKey) private var layout = HomeLayout()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(layout.order) { section in
                        Toggle(isOn: Binding(
                            get: { !layout.hidden.contains(section) },
                            set: { layout.setVisible($0, section) }
                        )) {
                            Label(section.title, systemImage: section.systemImage)
                        }
                    }
                    .onMove { layout.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Drag to change the order.")
                }
                Section {
                    Button("Reset to Default") { layout = HomeLayout() }
                        .disabled(layout == HomeLayout())
                }
            }
            #if os(iOS)
            // Shows the drag handles without an Edit button.
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Customize Home")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 380, height: 380)
        #endif
    }
}
