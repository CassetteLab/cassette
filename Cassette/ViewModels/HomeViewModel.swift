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

    /// Reads the album lists of `sections` and nothing else: a hidden section costs no request.
    func load(_ sections: [HomeSection]) async {
        isLoading = true
        error = nil
        await withTaskGroup(of: (HomeSection, Result<[AlbumID3], any Error>).self) { group in
            for section in sections where section.isAlbumList {
                group.addTask { [libraryService] in
                    do {
                        return (section, .success(try await Self.albums(of: section, from: libraryService)))
                    } catch {
                        return (section, .failure(error))
                    }
                }
            }
            for await (section, result) in group {
                switch result {
                case .success(let list): albums[section] = list
                case .failure(let failure): error = UserFacingError.from(failure)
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
