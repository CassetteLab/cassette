// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Testing
@testable import Cassette

@Suite("Alphabetical groups")
struct AlphabeticalGroupsTests {
    @Test("groups by first letter, accents folded, symbols last")
    func groups() {
        let groups = AlphabeticalGroups.make(["2Pac", "Zaz", "Émilie", "eels", "ABBA", "!!!"], name: { $0 })
        #expect(groups.map(\.letter) == ["A", "E", "Z", "#"])
        #expect(groups[1].items == ["Émilie", "eels"])
        #expect(groups[3].items == ["2Pac", "!!!"])
    }

    @Test("an empty name still lands somewhere")
    func emptyName() {
        #expect(AlphabeticalGroups.letter(for: "  ") == "#")
    }
}
