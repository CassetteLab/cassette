// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

/// A block of the Home screen that people can show, hide and move.
nonisolated enum HomeSection: String, CaseIterable, Identifiable, Sendable {
    case pinned
    case library
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed
    case favorites

    var id: String { rawValue }

    /// The sidebar holds the pins and the library on a Mac.
    static var available: [HomeSection] {
        #if os(macOS)
        [.recentlyAdded, .recentlyPlayed, .mostPlayed, .favorites]
        #else
        allCases
        #endif
    }

    /// Home as it is before anyone touches it.
    var isShownByDefault: Bool {
        #if os(macOS)
        self != .favorites
        #else
        switch self {
        case .pinned, .library, .recentlyAdded: true
        case .recentlyPlayed, .mostPlayed, .favorites: false
        }
        #endif
    }

    /// Whether the section is a list of albums read from the server.
    var isAlbumList: Bool { self != .pinned && self != .library }

    var title: LocalizedStringKey {
        switch self {
        case .pinned: "Pinned"
        case .library: "Library"
        case .recentlyAdded: "Recently Added"
        case .recentlyPlayed: "Recently Played"
        case .mostPlayed: "Most Played"
        case .favorites: "Favorite Albums"
        }
    }

    var systemImage: String {
        switch self {
        case .pinned: "pin.fill"
        case .library: "music.note.house.fill"
        case .recentlyAdded: "sparkles"
        case .recentlyPlayed: "clock.fill"
        case .mostPlayed: "chart.bar.fill"
        case .favorites: "star.fill"
        }
    }
}

/// The order of the Home sections and the hidden ones, stored as text: `library,-pinned,recentlyAdded`.
nonisolated struct HomeLayout: RawRepresentable, Equatable, Sendable {
    static let storageKey = "cassette.homeLayout"

    private(set) var order: [HomeSection]
    private(set) var hidden: Set<HomeSection>

    init() {
        order = HomeSection.available
        hidden = Set(order.filter { !$0.isShownByDefault })
    }

    /// Sections this version does not know are dropped, and those the text does not mention yet are
    /// added at the end as they are by default.
    init(rawValue: String) {
        let standard = HomeLayout()
        order = []
        hidden = []
        for entry in rawValue.split(separator: ",") {
            let isHidden = entry.hasPrefix("-")
            guard let section = HomeSection(rawValue: String(isHidden ? entry.dropFirst() : entry)),
                  HomeSection.available.contains(section), !order.contains(section) else { continue }
            order.append(section)
            if isHidden { hidden.insert(section) }
        }
        for section in standard.order where !order.contains(section) {
            order.append(section)
            if standard.hidden.contains(section) { hidden.insert(section) }
        }
    }

    var rawValue: String {
        order.map { (hidden.contains($0) ? "-" : "") + $0.rawValue }.joined(separator: ",")
    }

    var visible: [HomeSection] { order.filter { !hidden.contains($0) } }

    mutating func setVisible(_ isVisible: Bool, _ section: HomeSection) {
        if isVisible { hidden.remove(section) } else { hidden.insert(section) }
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        order.move(fromOffsets: source, toOffset: destination)
    }
}
