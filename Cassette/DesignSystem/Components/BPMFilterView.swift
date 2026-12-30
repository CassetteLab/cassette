// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// Tempo range picker for the All Songs list. Edits the filter live, so the list behind it follows.
struct BPMFilterView: View {
    @Binding var range: ClosedRange<Int>?
    @Environment(\.dismiss) private var dismiss

    private static let defaultRange = 120...180
    private let bounds = SongFilter.bpmBounds

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Filter by BPM", isOn: isEnabled)
                if let range {
                    Stepper(value: lower, in: bounds.lowerBound...range.upperBound, step: 5) {
                        LabeledContent("Minimum", value: range.lowerBound, format: .number)
                    }
                    Stepper(value: upper, in: range.lowerBound...bounds.upperBound, step: 5) {
                        LabeledContent("Maximum", value: range.upperBound, format: .number)
                    }
                }
            }
            .navigationTitle("BPM")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var isEnabled: Binding<Bool> {
        Binding(get: { range != nil }, set: { range = $0 ? Self.defaultRange : nil })
    }

    private var lower: Binding<Int> {
        Binding(
            get: { range?.lowerBound ?? bounds.lowerBound },
            set: { value in if let current = range { range = min(value, current.upperBound)...current.upperBound } }
        )
    }

    private var upper: Binding<Int> {
        Binding(
            get: { range?.upperBound ?? bounds.upperBound },
            set: { value in if let current = range { range = current.lowerBound...max(value, current.lowerBound) } }
        )
    }
}
