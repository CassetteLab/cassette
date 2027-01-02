// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Observation
import SwiftSonic

@Observable
@MainActor
final class HomeViewModel {
    private(set) var albums: [HomeSection: [AlbumID3]] = [:]
    var isLoading = false
    var error: UserFacingError?

    private let libraryService: any LibraryServiceProtocol

    init(libraryService: any LibraryServiceProtocol) {
        self.libraryService = libraryService
    }

    /// True while none of these sections has an album to show.
    func isEmpty(_ sections: [HomeSection]) -> Bool {
        sections.allSatisfy { albums[$0, default: []].isEmpty }
    }

    /// What a child task found. A type of its own rather than a `(HomeSection, Result)` tuple: in an
    /// optimized build the section did not survive the task group, every list came back as `.pinned`
    /// and Home stayed blank.
    private struct Answer: Sendable {
        let section: HomeSection
        var albums: [AlbumID3] = []
        var error: UserFacingError?
    }

    /// Reads the album lists of `sections` and nothing else: a hidden section costs no request.
    func load(_ sections: [HomeSection]) async {
        isLoading = true
        error = nil
        await withTaskGroup(of: Answer.self) { group in
            for section in sections where section.isAlbumList {
                group.addTask { [libraryService] in
                    do {
                        return Answer(section: section, albums: try await Self.albums(of: section, from: libraryService))
                    } catch {
                        return Answer(section: section, error: UserFacingError.from(error))
                    }
                }
            }
            for await answer in group {
                if let failure = answer.error {
                    error = failure
                } else {
                    albums[answer.section] = answer.albums
                }
            }
        }
        isLoading = false
    }

    private static func albums(of section: HomeSection, from library: any LibraryServiceProtocol) async throws -> [AlbumID3] {
        switch section {
        case .pinned, .library: []
        case .recentlyAdded: try await library.recentlyAddedAlbums(size: 60)
        case .recentlyPlayed: try await library.recentlyPlayedAlbums(size: 20)
        case .mostPlayed: try await library.mostPlayedAlbums(size: 20)
        case .favorites: try await library.getStarred2().album ?? []
        }
    }
}
