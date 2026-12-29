// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// Splits a long list by first letter, for the surfaces where scrolling through it is slow.
nonisolated enum AlphabeticalGroups {
    struct Group<Item> {
        let letter: String
        var items: [Item]
    }

    /// Letters in alphabetical order, items in the order they came. Digits and symbols share "#",
    /// which goes last, as in the system's own lists.
    static func make<Item>(_ items: [Item], name: (Item) -> String) -> [Group<Item>] {
        var byLetter: [String: [Item]] = [:]
        for item in items { byLetter[letter(for: name(item)), default: []].append(item) }
        return byLetter
            .map { Group(letter: $0.key, items: $0.value) }
            .sorted { lhs, rhs in
                if lhs.letter == "#" || rhs.letter == "#" { return rhs.letter == "#" && lhs.letter != "#" }
                return lhs.letter.localizedStandardCompare(rhs.letter) == .orderedAscending
            }
    }

    static func letter(for name: String) -> String {
        let folded = name.trimmingCharacters(in: .whitespaces)
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        guard let first = folded.first, first.isLetter else { return "#" }
        return first.uppercased()
    }
}
