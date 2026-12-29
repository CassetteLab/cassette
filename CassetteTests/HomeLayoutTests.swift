// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Testing
@testable import Cassette

@Suite("Home layout")
struct HomeLayoutTests {
    @Test("shows the usual sections until someone changes them")
    func standard() {
        #expect(HomeLayout().visible == [.pinned, .library, .recentlyAdded])
    }

    @Test("keeps the order and the hidden sections once stored")
    func roundTrip() {
        var layout = HomeLayout()
        layout.setVisible(true, .mostPlayed)
        layout.setVisible(false, .pinned)
        layout.move(fromOffsets: IndexSet(integer: 4), toOffset: 0)

        let restored = HomeLayout(rawValue: layout.rawValue)
        #expect(restored == layout)
        #expect(restored.visible == [.mostPlayed, .library, .recentlyAdded])
    }

    @Test("a stored layout from another version loses nothing and invents nothing")
    func otherVersion() {
        let layout = HomeLayout(rawValue: "library,unknown,-recentlyAdded,library")
        #expect(layout.order == [.library, .recentlyAdded, .pinned, .recentlyPlayed, .mostPlayed, .favorites])
        #expect(layout.visible == [.library, .pinned])
    }
}
