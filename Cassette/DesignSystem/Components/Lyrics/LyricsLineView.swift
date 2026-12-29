// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// Single lyric line with Apple Music-style tiered blur, opacity, and scale.
/// Distance from `currentIndex` drives how much each visual effect is applied.
struct LyricsLineView: View {
    let value: String
    let index: Int
    let currentIndex: Int?
    let isSynced: Bool
    let isTappable: Bool
    let onTap: () -> Void

    private var distance: Int {
        guard let currentIndex else { return 0 }
        return abs(index - currentIndex)
    }

    private var blurRadius: CGFloat {
        guard isSynced, currentIndex != nil else { return 0 }
        switch distance {
        case 0: return 0
        case 1: return 1.5
        case 2: return 3.5
        default: return 6
        }
    }

    private var opacity: Double {
        guard isSynced, currentIndex != nil else { return 1.0 }
        switch distance {
        case 0: return 1.0
        case 1: return 0.7
        case 2: return 0.4
        default: return 0.25
        }
    }

    private var scale: CGFloat {
        guard isSynced, currentIndex != nil else { return 1.0 }
        return distance == 0 ? 1.05 : 1.0
    }

    private var lineFont: Font {
        .system(.title, design: .rounded, weight: .bold)
    }

    /// A translation comes under its line, separated by a line break.
    private var original: String { String(value.prefix { $0 != "\n" }) }
    private var translation: String? {
        let rest = value.dropFirst(original.count + 1)
        return rest.isEmpty ? nil : String(rest)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.xs) {
            Text(original)
                .font(lineFont)
            if let translation {
                Text(translation)
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .opacity(0.75)
            }
        }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white.opacity(opacity))
            .blur(radius: blurRadius)
            .scaleEffect(scale, anchor: .leading)
            .animation(.easeInOut(duration: 0.25), value: currentIndex)
            .contentShape(Rectangle())
            .onTapGesture {
                if isTappable { onTap() }
            }
    }
}
