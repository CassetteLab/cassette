// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic

/// User-selectable ordering for song lists. String-backed so it persists via
/// `@AppStorage("cassette.songSort")`. Sorts either the raw `Song` DTOs (which carry `created`/`year`)
/// or `DisplayableSong`.
nonisolated enum SongSort: String, CaseIterable, Sendable {
    case title
    case artist
    case album
    case genre
    case bpm
    case duration
    case recentlyAdded
    case releaseDate

    /// Shown in the sort menus. `String(localized:)` and not a bare literal: the menus pass this
    /// through as a `String`, which SwiftUI does not localize on its own.
    var label: String {
        switch self {
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .genre: return String(localized: "Genre")
        case .bpm: return String(localized: "BPM")
        case .duration: return String(localized: "Duration")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .releaseDate: return String(localized: "Release Date")
        }
    }

    var systemImage: String {
        switch self {
        case .title: return "textformat"
        case .artist: return "music.mic"
        case .album: return "square.stack"
        case .genre: return "guitars"
        case .bpm: return "metronome"
        case .duration: return "timer"
        case .recentlyAdded: return "clock"
        case .releaseDate: return "calendar"
        }
    }

    /// Orders songs. The two date orderings run newest first; `reversed` flips any ordering.
    /// Missing fields sort last in both directions.
    func sorted(_ songs: [Song], reversed: Bool = false) -> [Song] {
        // Prefer the server's canonical `sortName` (drops articles like "The") when present.
        let title: (Song) -> String = { $0.sortName ?? $0.title }
        switch self {
        case .title: return Self.byText(songs, title, title: title, descending: reversed)
        case .artist: return Self.byText(songs, { $0.artist ?? "" }, title: title, descending: reversed)
        case .album: return Self.byText(songs, { $0.album }, title: title, descending: reversed)
        case .genre: return Self.byText(songs, { $0.genres?.first?.name ?? $0.genre }, title: title, descending: reversed)
        case .bpm: return Self.byValue(songs, { DisplayableSong.known($0.bpm) }, title: title, descending: reversed)
        case .duration: return Self.byValue(songs, { $0.duration }, title: title, descending: reversed)
        case .recentlyAdded: return Self.byValue(songs, { $0.created }, title: title, descending: !reversed)
        case .releaseDate: return Self.byValue(songs, { $0.year }, title: title, descending: !reversed)
        }
    }

    // MARK: - Display-model path

    /// True when this ordering needs fields `DisplayableSong` does not carry (`created`, `year`).
    /// Those come from the server DTO, so the case is only offerable where one is available.
    var needsServerMetadata: Bool {
        switch self {
        case .title, .artist, .album, .genre, .bpm, .duration: return false
        case .recentlyAdded, .releaseDate: return true
        }
    }

    /// Orderings that can be applied to a list of `DisplayableSong`. Offline lists are rebuilt
    /// from `DownloadedTrack`, which carries neither `created` nor `year`, so those two are
    /// dropped rather than silently sorting everything equal.
    static func available(hasServerMetadata: Bool) -> [SongSort] {
        hasServerMetadata ? allCases : allCases.filter { !$0.needsServerMetadata }
    }

    /// Orders display models, taking `created` / `year` from `metadata` keyed by song id when the
    /// ordering needs them. Missing entries sort last, matching the DTO path above.
    func sorted(
        _ songs: [DisplayableSong],
        metadata: [String: Song] = [:],
        reversed: Bool = false
    ) -> [DisplayableSong] {
        let title: (DisplayableSong) -> String = { $0.title }
        switch self {
        case .title: return Self.byText(songs, title, title: title, descending: reversed)
        case .artist: return Self.byText(songs, { $0.artist ?? "" }, title: title, descending: reversed)
        case .album: return Self.byText(songs, { $0.albumName }, title: title, descending: reversed)
        case .genre: return Self.byText(songs, { $0.genre }, title: title, descending: reversed)
        case .bpm: return Self.byValue(songs, { $0.bpm }, title: title, descending: reversed)
        case .duration: return Self.byValue(songs, { $0.duration }, title: title, descending: reversed)
        case .recentlyAdded:
            return Self.byValue(songs, { metadata[$0.id]?.created }, title: title, descending: !reversed)
        case .releaseDate:
            return Self.byValue(songs, { metadata[$0.id]?.year }, title: title, descending: !reversed)
        }
    }

    // MARK: - Ordering helpers

    private static func byText<Item>(
        _ items: [Item], _ value: (Item) -> String?, title: (Item) -> String, descending: Bool
    ) -> [Item] {
        ordered(items, value, title: title, descending: descending) { $0.localizedStandardCompare($1) }
    }

    private static func byValue<Item, Value: Comparable>(
        _ items: [Item], _ value: (Item) -> Value?, title: (Item) -> String, descending: Bool
    ) -> [Item] {
        ordered(items, value, title: title, descending: descending) {
            $0 < $1 ? .orderedAscending : ($0 > $1 ? .orderedDescending : .orderedSame)
        }
    }

    /// Items with no value go last whatever the direction; ties fall back to the title.
    private static func ordered<Item, Value>(
        _ items: [Item],
        _ value: (Item) -> Value?,
        title: (Item) -> String,
        descending: Bool,
        compare: (Value, Value) -> ComparisonResult
    ) -> [Item] {
        var present: [(item: Item, value: Value)] = []
        var missing: [Item] = []
        for item in items {
            if let itemValue = value(item) { present.append((item, itemValue)) } else { missing.append(item) }
        }
        present.sort { lhs, rhs in
            let result = compare(lhs.value, rhs.value)
            guard result != .orderedSame else {
                return title(lhs.item).localizedStandardCompare(title(rhs.item)) == .orderedAscending
            }
            return result == (descending ? .orderedDescending : .orderedAscending)
        }
        return present.map { $0.item } + missing
    }
}
