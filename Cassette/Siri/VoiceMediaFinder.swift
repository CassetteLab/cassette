// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// Turns a spoken request into the items it most likely means, best first.
nonisolated struct VoiceMediaFinder: Sendable {
    let catalog: any VoiceCatalog

    struct Match: Sendable, Equatable {
        let item: VoiceMediaItem
        let score: Double
    }

    private static let resultLimit = 10
    /// From here on a reading is right, and the looser ones are not worth a request.
    private static let certain = 0.95

    // MARK: - Entry points

    func find(_ request: VoiceMediaRequest) async throws -> [VoiceMediaItem] {
        try await matches(for: request).map(\.item)
    }

    /// For a request that comes as a sentence. Every reading is tried until one is certain.
    func find(query: String) async throws -> [VoiceMediaItem] {
        var best: [Match] = []
        for reading in VoiceMediaRequest.readings(of: query) {
            let found = try await matches(for: reading)
            if (found.first?.score ?? 0) > (best.first?.score ?? 0) { best = found }
            if (best.first?.score ?? 0) >= Self.certain { break }
        }
        return best.map(\.item)
    }

    /// The playlist a song should be added to.
    func playlist(named name: String) async throws -> VoiceMediaReference? {
        try await catalog.playlists()
            .map { (playlist: $0, score: VoiceText.similarity(name, $0.title)) }
            .filter { $0.score >= VoiceText.threshold }
            .max { $0.score < $1.score }?.playlist
    }

    // MARK: - By kind of request

    func matches(for request: VoiceMediaRequest) async throws -> [Match] {
        if let name = request.name, !name.isEmpty {
            let found = try await named(name, request: request)
            if !found.isEmpty { return found }
        } else if let album = request.album, !album.isEmpty {
            let found = try await named(album, request: VoiceMediaRequest(kind: .album, artist: request.artist))
            if !found.isEmpty { return found }
        } else if let artist = request.artist, !artist.isEmpty {
            return try await byArtist(artist, request: request)
        }

        let styles = request.genres + request.moods
        if !styles.isEmpty { return try await inStyle(styles) }

        if request.order == .newest, request.name == nil {
            return try await catalog.newestAlbums(byArtist: nil).map { Match(item: .album($0), score: 1) }
        }
        return request.isOpenEnded ? [Match(item: .shuffledLibrary, score: 1)] : []
    }

    private func byArtist(_ name: String, request: VoiceMediaRequest) async throws -> [Match] {
        let artists = try await named(name, request: VoiceMediaRequest(kind: .artist))
        guard request.kind == .album || request.order == .newest,
              case .artist(let artist)? = artists.first?.item
        else { return artists }
        let albums = try await catalog.newestAlbums(byArtist: artist.id)
        return albums.isEmpty ? artists : albums.prefix(Self.resultLimit).map { Match(item: .album($0), score: 1) }
    }

    private func inStyle(_ styles: [String]) async throws -> [Match] {
        let genres = try await catalog.genres()
        for style in styles {
            if let genre = Self.genre(style, among: genres) { return [Match(item: .genre(genre), score: 1)] }
        }
        // Moods are not tags most libraries carry; the genres that go with them are.
        for style in styles {
            let wanted = VoiceText.key(style)
            let mood = Mood.allCases.first { mood in
                VoiceText.key(mood.rawValue) == wanted
                    || VoiceText.key(String(localized: mood.title)) == wanted
                    || MoodTagMatcher.moodKeywords(mood).contains { VoiceText.key($0) == wanted }
            }
            guard let mood else { continue }
            for name in MoodTagMatcher.genres(mood) {
                if let genre = Self.genre(name, among: genres) { return [Match(item: .genre(genre), score: 0.8)] }
            }
        }
        return []
    }

    /// The library's own spelling: "hip hop" is "Hip-Hop" here and "Hip-Hop/Rap" there.
    private static func genre(_ spoken: String, among genres: [String]) -> String? {
        genres
            .map { (name: $0, score: VoiceText.similarity(spoken, $0)) }
            .filter { $0.score >= VoiceText.threshold }
            .max { $0.score < $1.score }?.name
    }

    // MARK: - By name

    private func named(_ name: String, request: VoiceMediaRequest) async throws -> [Match] {
        let wantsPlaylists = request.artist == nil && (request.kind == .any || request.kind == .playlist)
        let wantsStations = request.artist == nil && (request.kind == .any || request.kind == .station)

        async let foundPlaylists = wantsPlaylists ? catalog.playlists() : []
        // A server without radio stations answers with an error; that is not a reason to play nothing.
        async let foundStations = wantsStations ? ((try? catalog.stations()) ?? []) : []
        async let foundWithArtist = searchWithArtist(name, artist: request.artist)

        var results = try await catalog.search(name)
        let more = try await foundWithArtist
        results.songs += more.songs
        results.albums += more.albums
        let playlists = try await foundPlaylists
        let stations = await foundStations

        var found = rank(name, request: request, results: results, playlists: playlists, stations: stations)
        if found.isEmpty, let word = Self.mostTellingWord(of: name) {
            // One misheard word empties the server's search. The longest one finds the title again.
            let wider = try await catalog.search(word)
            found = rank(name, request: request, results: wider, playlists: playlists, stations: stations)
        }
        if found.isEmpty, request.artist == nil, request.kind == .any || request.kind == .artist {
            let everyone = VoiceSearchResults(artists: try await catalog.artists())
            found = rank(name, request: request, results: everyone, playlists: [], stations: [])
        }
        if found.isEmpty, request.kind == .any, request.artist == nil {
            found = try await inStyle([name])
        }
        if found.isEmpty, request.kind != .any {
            // Siri took "album" out of a title, or the listener called a playlist an album.
            var open = request
            open.kind = .any
            return try await named(name, request: open)
        }
        return found
    }

    /// Some servers only look for the title, others need the artist to sort out twenty "Intro"s.
    private func searchWithArtist(_ name: String, artist: String?) async throws -> VoiceSearchResults {
        guard let artist, !artist.isEmpty else { return VoiceSearchResults() }
        return try await catalog.search("\(name) \(artist)")
    }

    private static func mostTellingWord(of name: String) -> String? {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard words.count > 1, let longest = words.max(by: { $0.count < $1.count }), longest.count >= 4 else { return nil }
        return String(longest)
    }

    // MARK: - Ranking

    private func rank(
        _ name: String,
        request: VoiceMediaRequest,
        results: VoiceSearchResults,
        playlists: [VoiceMediaReference],
        stations: [VoiceMediaReference]
    ) -> [Match] {
        func wants(_ kind: VoiceMediaRequest.Kind) -> Bool { request.kind == .any || request.kind == kind }

        /// Nil when the artist asked for is not on it: the right title by someone else is the wrong song.
        func artistShare(_ names: [String?]) -> Double? {
            guard let wanted = request.artist, !wanted.isEmpty else { return 1 }
            let score = names.compactMap { $0 }.map { VoiceText.similarity(wanted, $0) }.max() ?? 0
            return score >= VoiceText.threshold ? score : nil
        }

        // Between equals, the order they are listed in: a name the listener chose first, then the artist
        // over the record named after them, then the song over its album.
        var candidates: [Match] = []
        func add(_ item: VoiceMediaItem, _ score: Double) {
            guard score >= VoiceText.threshold else { return }
            candidates.append(Match(item: item, score: score))
        }

        for playlist in playlists { add(.playlist(playlist), VoiceText.similarity(name, playlist.title)) }
        if request.artist == nil, wants(.playlist), VoiceMediaRequest.namesFavorites(name) { add(.favorites, 1) }
        for station in stations { add(.station(station), VoiceText.similarity(name, station.title)) }
        if wants(.artist), request.artist == nil {
            for artist in results.artists { add(.artist(artist), VoiceText.similarity(name, artist.title)) }
        }
        if wants(.song) {
            for song in results.songs {
                let credited = [song.artist] + (song.artists ?? []).map(\.name)
                guard let share = artistShare(credited) else { continue }
                var score = VoiceText.similarity(name, song.title) * share
                if let album = request.album, !album.isEmpty {
                    score *= 0.8 + 0.2 * VoiceText.similarity(album, song.albumName ?? "")
                }
                add(.song(song), score)
            }
        }
        if wants(.album) {
            for album in results.albums {
                guard let share = artistShare([album.artist]) else { continue }
                add(.album(album), VoiceText.similarity(name, album.title) * share)
            }
        }

        var seen: Set<String> = []
        return candidates.enumerated()
            .sorted { lhs, rhs in
                lhs.element.score == rhs.element.score ? lhs.offset < rhs.offset : lhs.element.score > rhs.element.score
            }
            .map(\.element)
            .filter { seen.insert($0.item.identifier).inserted }
            .prefix(Self.resultLimit)
            .map { $0 }
    }
}
