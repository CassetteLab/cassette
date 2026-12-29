// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftData
import SwiftSonic
import OSLog

actor LibraryService: LibraryServiceProtocol {
    private let serverService: any ServerServiceProtocol
    private let modelContainer: ModelContainer
    private let downloadService: any DownloadServiceProtocol
    private let statsService: StatsService
    private var lastClient: SwiftSonicClient?
    private var artistNameIndex: [String: ArtistID3]?
    private var indexBuildTask: Task<Void, Never>?
    private var artistInfoCache: [String: ArtistInfo] = [:]
    /// The library browsing is scoped to, cached on the actor. Reading it from `ServerState` per
    /// call would put a MainActor hop on every library request, including the ones auto-extend
    /// makes during playback — the stall the client cache above exists to avoid. Resolved once,
    /// then refreshed only when the user picks a different library.
    private var cachedMusicFolderId: String?
    private var hasResolvedMusicFolderId = false

    init(
        serverService: any ServerServiceProtocol,
        modelContainer: ModelContainer,
        downloadService: any DownloadServiceProtocol,
        statsService: StatsService
    ) {
        self.serverService = serverService
        self.modelContainer = modelContainer
        self.downloadService = downloadService
        self.statsService = statsService
    }

    /// `nil` means every library, which is both the default and the behaviour before scoping
    /// existed — so a server exposing one library is unaffected.
    private func musicFolderScope() async -> String? {
        await noticeServerChange()
        if hasResolvedMusicFolderId { return cachedMusicFolderId }
        let scope = await MainActor.run { serverService.state.activeServer?.selectedMusicFolderId }
        cachedMusicFolderId = scope
        hasResolvedMusicFolderId = true
        return scope
    }

    /// Seed the new scope before publishing the selection to views, so their reloads cannot
    /// race cache invalidation and fetch the previous library.
    func reloadMusicFolderScope(_ folderId: String?) async {
        cachedMusicFolderId = folderId
        hasResolvedMusicFolderId = true
        artistNameIndex = nil
        artistInfoCache = [:]
        Logger.library.info("Music folder scope updated")
    }

    /// The active server's client, dropping everything cached here when it is no longer the one
    /// those caches were filled from.
    ///
    /// `ServerService` owns the client and hands out the same instance until the server changes, from
    /// its own actor: no MainActor hop on this path. The periodic player time observer fires on the
    /// MainActor every 0.5s during playback, and a hop per request here caused multi-second stalls.
    private func client() async throws -> SwiftSonicClient {
        let current = try await serverService.makeSwiftSonicClient()
        if current !== lastClient {
            Logger.library.debug("[CLIENT] new client — dropping per-server caches")
            // The first client of the session follows no other, so there is nothing stale to drop —
            // and the scope may already have been resolved for the request that is asking.
            if lastClient != nil {
                hasResolvedMusicFolderId = false
                cachedMusicFolderId = nil
            }
            lastClient = current
            artistInfoCache = [:]
            artistNameIndex = nil
            // Forgotten, not cancelled: this can run inside that very task. A build for the previous
            // server notices by itself that it is out of date.
            indexBuildTask = nil
        }
        return current
    }

    /// To be called before answering from a cache: a server switch only shows when the client is
    /// asked for, and a cached answer would otherwise never ask.
    private func noticeServerChange() async {
        _ = try? await client()
    }

    /// The server's configured libraries. A single-library server reports one entry (or none on
    /// older servers), which is what lets the UI stay out of the way for almost everybody.
    func musicFolders() async throws -> [MusicFolder] {
        let folders = try await client().getMusicFolders()
        Logger.library.info("musicFolders() → \(folders.count, privacy: .public) folder(s)")
        return folders
    }

    func artists() async throws -> [ArtistIndex] {
        let scope = await musicFolderScope()
        return try await client().getArtists(musicFolderId: scope)
    }

    func artist(id: String) async throws -> ArtistID3 {
        Logger.library.debug("[ARTIST] artist(id:) START id=\(id, privacy: .public)")
        let c = try await client()
        Logger.library.debug("[ARTIST] → client().getArtist")
        let t0 = Date()
        let result = try await c.getArtist(id: id)
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(t0))
        Logger.library.debug("[ARTIST] ← client().getArtist done \(elapsed, privacy: .public)s")
        return result
    }

    func album(id: String) async throws -> AlbumID3 {
        try await client().getAlbum(id: id)
    }

    func song(id: String) async throws -> Song {
        try await client().getSong(id: id)
    }

    func genres() async throws -> [Genre] {
        try await client().getGenres()
    }

    func playlists() async throws -> [Playlist] {
        try await client().getPlaylists()
    }

    func playlist(id: String) async throws -> PlaylistWithSongs {
        try await client().getPlaylist(id: id)
    }

    func search(_ query: String) async throws -> SearchResult3 {
        let scope = await musicFolderScope()
        return try await client().search3(query, musicFolderId: scope)
    }

    func coverArtURL(id: String, size: Int?) async -> URL? {
        guard let c = try? await client() else { return nil }
        return c.coverArtURL(id: id, size: size)
    }

    func coverArtRequest(id: String, size: Int?) async -> URLRequest? {
        guard let url = await coverArtURL(id: id, size: size) else { return nil }
        var request = URLRequest(url: url)
        if let creds = try? await serverService.activeCredentials() {
            for (k, v) in creds.customHeaders { request.setValue(v, forHTTPHeaderField: k) }
        }
        return request
    }

    func streamURL(songId: String) async -> URL? {
        guard let c = try? await client() else { return nil }
        return c.streamURL(id: songId)
    }

    func star(songIds: [String], albumIds: [String], artistIds: [String]) async throws {
        try await client().star(songIds: songIds, albumIds: albumIds, artistIds: artistIds)
    }

    func unstar(songIds: [String], albumIds: [String], artistIds: [String]) async throws {
        try await client().unstar(songIds: songIds, albumIds: albumIds, artistIds: artistIds)
    }

    func getStarred2() async throws -> Starred2 {
        let scope = await musicFolderScope()
        return try await client().getStarred2(musicFolderId: scope)
    }

    func recentlyAddedAlbums(size: Int) async throws -> [AlbumID3] {
        let scope = await musicFolderScope()
        return try await client().getAlbumList2(type: .newest, size: size, musicFolderId: scope)
    }

    /// `getAlbumList2` returns at most 500 albums per call (Navidrome and the reference server
    /// both cap `size` there), so a whole library takes several pages.
    nonisolated static let albumPageSize = 500
    /// Backstop against a server that ignores `offset` without repeating ids.
    nonisolated static let albumSafetyCap = 100_000

    /// Fetches `fetch(offset)` page after page until the list ends. Stops on a short or empty
    /// page, on a page that adds no new ids (a server ignoring `offset` sends page one again),
    /// and at `cap`. Duplicates across pages are dropped, keeping the first.
    nonisolated static func fetchAllPages<T>(
        pageSize: Int,
        cap: Int = albumSafetyCap,
        idOf: (T) -> String,
        fetch: (Int) async throws -> [T]
    ) async throws -> [T] {
        var all: [T] = []
        var seen: Set<String> = []
        var offset = 0
        while all.count < cap {
            let page = try await fetch(offset)
            var added = 0
            for item in page where seen.insert(idOf(item)).inserted {
                all.append(item)
                added += 1
            }
            if page.count < pageSize || added == 0 { break }
            offset += page.count
        }
        return all.count > cap ? Array(all.prefix(cap)) : all
    }

    /// Every album in the library, in name order.
    ///
    /// Asked for once with `size: 500`, this silently returned the first 500 albums of a bigger
    /// library: the Albums screen ended partway through the alphabet, and the rest were
    /// unreachable from it.
    func allAlbums() async throws -> [AlbumID3] {
        Logger.library.info("allAlbums() called")
        do {
            let scope = await musicFolderScope()
            let c = try await client()
            let result = try await Self.fetchAllPages(pageSize: Self.albumPageSize, idOf: \.id) { offset in
                try await c.getAlbumList2(type: .alphabeticalByName, size: Self.albumPageSize, offset: offset, musicFolderId: scope)
            }
            Logger.library.info("allAlbums() done — \(result.count, privacy: .public) items")
            return result
        } catch {
            Logger.library.error("allAlbums() getAlbumList2 error: \(String(describing: error), privacy: .public)")
            Logger.library.error("allAlbums() error type: \(type(of: error), privacy: .public)")
            throw error
        }
    }

    func allSongs(offset: Int, count: Int) async throws -> [Song] {
        // The scope filters server-side; offset/count paging is unchanged by it.
        let scope = await musicFolderScope()
        return try await client().search3(
            "",
            artistCount: 0,
            albumCount: 0,
            songCount: count,
            songOffset: offset,
            musicFolderId: scope
        ).song ?? []
    }

    func savePlayQueue(songIds: [String], currentIndex: Int, positionSeconds: Double) async throws {
        let current = songIds.indices.contains(currentIndex) ? songIds[currentIndex] : nil
        try await client().savePlayQueue(
            ids: songIds,
            current: current,
            position: max(0, positionSeconds)
        )
    }

    func getPlayQueue() async throws -> SavedPlayQueue? {
        try await client().getPlayQueue()
    }

    // MARK: - Artist tracks

    func fetchAllTracks(forArtistID artistID: String) async throws -> [DisplayableSong] {
        let artistDetail = try await artist(id: artistID)
        let albums = (artistDetail.album ?? []).sorted { lhs, rhs in
            switch (lhs.year, rhs.year) {
            case let (y1?, y2?): return y1 > y2
            case (_?, nil):      return true
            case (nil, _?):      return false
            case (nil, nil):     return lhs.name < rhs.name
            }
        }
        guard !albums.isEmpty else { return [] }

        var collected: [(index: Int, songs: [DisplayableSong])] = []

        await withTaskGroup(of: (Int, [DisplayableSong]?).self) { group in
            var submitted = 0

            while submitted < min(5, albums.count) {
                let i = submitted
                let albumId = albums[i].id
                group.addTask { await self.fetchAlbumTracks(albumId: albumId, index: i) }
                submitted += 1
            }

            while let (index, songs) = await group.next() {
                if let songs { collected.append((index, songs)) }
                if submitted < albums.count {
                    let i = submitted
                    let albumId = albums[i].id
                    group.addTask { await self.fetchAlbumTracks(albumId: albumId, index: i) }
                    submitted += 1
                }
            }
        }

        guard !collected.isEmpty else {
            Logger.library.error("[ARTIST-TRACKS] all fetches failed artistId=\(artistID, privacy: .public)")
            throw CassetteError.artistTracksUnavailable
        }

        Logger.library.debug("[ARTIST-TRACKS] fetched \(collected.count)/\(albums.count) albums artistId=\(artistID, privacy: .public)")
        return collected.sorted { $0.index < $1.index }.flatMap { $0.songs }
    }

    private func fetchAlbumTracks(albumId: String, index: Int) async -> (Int, [DisplayableSong]?) {
        do {
            let detail = try await album(id: albumId)
            let serverId = await MainActor.run { serverService.state.activeServer?.id }
            var songs: [DisplayableSong] = []
            for song in detail.song ?? [] {
                var downloaded = false
                if let serverId {
                    downloaded = await downloadService.isDownloaded(songId: song.id, serverId: serverId)
                }
                songs.append(DisplayableSong(from: song, isDownloaded: downloaded))
            }
            return (index, songs)
        } catch {
            Logger.library.error("[ARTIST-TRACKS] album \(albumId) fetch failed: \(error, privacy: .public)")
            return (index, nil)
        }
    }

    // MARK: - Discover

    func scrobble(songId: String, submission: Bool) async {
        do {
            try await client().scrobble(id: songId, submission: submission)
            Logger.library.debug("Scrobbled '\(songId, privacy: .public)' submission=\(submission)")
        } catch {
            // Silent failure per Subsonic convention. Log at debug level only — scrobble errors
            // are common (network blips, auth races) and should never surface to the user.
            Logger.library.debug("Scrobble failed for '\(songId, privacy: .public)' submission=\(submission): \(error, privacy: .public)")
        }
    }

    func reportPlayback(songId: String, positionMs: Int, state: PlaybackReportState) async {
        do {
            let sonicClient = try await client()
            let capabilities = try await sonicClient.loadCapabilities()
            guard capabilities.supports(.playbackReport) else {
                Logger.library.debug("Playback report skipped — server does not advertise the extension")
                return
            }
            try await sonicClient.reportPlayback(
                mediaId: songId,
                positionMs: max(0, positionMs),
                state: Self.swiftSonicPlaybackReportState(for: state),
                ignoreScrobble: true
            )
            Logger.library.debug("Playback report sent for '\(songId, privacy: .public)' state=\(state.rawValue, privacy: .public) positionMs=\(positionMs, privacy: .public)")
        } catch {
            // Playback reporting is an optional server extension and must never interrupt audio.
            Logger.library.debug("Playback report failed for '\(songId, privacy: .public)': \(error, privacy: .public)")
        }
    }

    nonisolated static func swiftSonicPlaybackReportState(
        for state: PlaybackReportState
    ) -> SwiftSonicClient.PlaybackReportState {
        switch state {
        case .starting: return .starting
        case .playing: return .playing
        case .paused: return .paused
        case .stopped: return .stopped
        }
    }

    func recentlyPlayedAlbums(size: Int) async throws -> [AlbumID3] {
        let scope = await musicFolderScope()
        return try await client().getAlbumList2(type: .recent, size: size, musicFolderId: scope)
    }

    func mostPlayedAlbums(size: Int) async throws -> [AlbumID3] {
        let scope = await musicFolderScope()
        return try await client().getAlbumList2(type: .frequent, size: size, musicFolderId: scope)
    }

    func songsByGenre(_ genre: String, count: Int) async throws -> [Song] {
        let scope = await musicFolderScope()
        return try await client().getSongsByGenre(genre, count: count, musicFolderId: scope)
    }

    func randomSongs(size: Int) async throws -> [Song] {
        let scope = await musicFolderScope()
        return try await client().getRandomSongs(size: size, musicFolderId: scope)
    }

    func smartShuffleQueue(targetSize: Int) async throws -> [DisplayableSong] {
        let isOnline = await MainActor.run { serverService.state.isOnline }
        if isOnline {
            return try await onlineSmartShuffle(targetSize: targetSize)
        } else {
            return await offlineSmartShuffle(targetSize: targetSize)
        }
    }

    private func onlineSmartShuffle(targetSize: Int) async throws -> [DisplayableSong] {
        // Product rule: rediscover is TRULY random — no recency weighting,
        // no `played` filtering. The server picks uniformly across the library.
        let songs = try await client().getRandomSongs(size: targetSize, musicFolderId: await musicFolderScope())
        Logger.library.debug("Smart shuffle online: \(songs.count) random tracks (target \(targetSize))")
        return songs.map { DisplayableSong(from: $0) }
    }

    // MARK: - Auto-extend similar backfill

    /// Most recent distinct seed values win; bounds keep the candidate fan-out cheap
    /// (each artist seed costs one discography fetch, each genre one getSongsByGenre).
    nonisolated static let backfillMaxSeedArtists = 5
    nonisolated static let backfillMaxSeedGenres = 3
    nonisolated static let backfillGenreFetchCount = 100

    /// Extracts distinct artist ids and genres from recent plays, newest first.
    nonisolated static func similaritySeeds(
        from events: [PlaybackEventDTO],
        maxArtists: Int = backfillMaxSeedArtists,
        maxGenres: Int = backfillMaxSeedGenres
    ) -> (artistIds: [String], genres: [String]) {
        var artistIds: [String] = []
        var genres: [String] = []
        for event in events {
            if let id = event.artistId, !id.isEmpty, artistIds.count < maxArtists, !artistIds.contains(id) {
                artistIds.append(id)
            }
            if let genre = event.genre, !genre.isEmpty, genres.count < maxGenres, !genres.contains(genre) {
                genres.append(genre)
            }
        }
        return (artistIds, genres)
    }

    /// Shuffles the candidate pool, drops excluded and duplicate ids, and caps at
    /// `targetSize`. Pure — the network-facing caller assembles the inputs.
    nonisolated static func assembleBackfill(
        pool: [DisplayableSong],
        excludedIds: Set<String>,
        targetSize: Int
    ) -> [DisplayableSong] {
        var seen = excludedIds
        var result: [DisplayableSong] = []
        for song in pool.shuffled() where !seen.contains(song.id) {
            seen.insert(song.id)
            result.append(song)
            if result.count == targetSize { break }
        }
        return result
    }

    func similarBackfillQueue(targetSize: Int, excludedIds: Set<String>) async throws -> [DisplayableSong] {
        let isOnline = await MainActor.run { serverService.state.isOnline }
        guard isOnline else {
            // Offline: keep the downloads-only fallback, still honoring exclusions.
            let downloads = await offlineSmartShuffle(targetSize: targetSize + excludedIds.count)
            return Self.assembleBackfill(pool: downloads, excludedIds: excludedIds, targetSize: targetSize)
        }
        guard let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else {
            return []
        }

        let recent = await statsService.recentEvents(limit: 20, serverId: serverId.uuidString)
        // Never re-serve what the user just heard.
        var excluded = excludedIds
        for event in recent { excluded.insert(event.trackId) }

        // No ≥30s listening history yet → degrade to pure random.
        let seeds = Self.similaritySeeds(from: recent)
        var pool: [DisplayableSong] = []
        if !recent.isEmpty {
            // Artist candidates: full discographies via the existing bounded fetcher.
            // Deliberately NOT getTopSongs — popularity-backed per spec, empty on bare
            // self-hosted servers; kept out so the heuristic works everywhere.
            for artistId in seeds.artistIds {
                if let tracks = try? await fetchAllTracks(forArtistID: artistId) {
                    pool.append(contentsOf: tracks)
                }
            }
            // Genre candidates from local tags.
            for genre in seeds.genres {
                if let songs = try? await client().getSongsByGenre(genre, count: Self.backfillGenreFetchCount, musicFolderId: await musicFolderScope()) {
                    pool.append(contentsOf: songs.map { DisplayableSong(from: $0) })
                }
            }
        }

        var result = Self.assembleBackfill(pool: pool, excludedIds: excluded, targetSize: targetSize)

        // Thin pool (small library, empty genres) or no history: top up with random.
        if result.count < targetSize {
            let randomSongs = (try? await client().getRandomSongs(size: targetSize + excluded.count, musicFolderId: await musicFolderScope())) ?? []
            excluded.formUnion(result.map(\.id))
            let topUp = Self.assembleBackfill(
                pool: randomSongs.map { DisplayableSong(from: $0) },
                excludedIds: excluded,
                targetSize: targetSize - result.count
            )
            result.append(contentsOf: topUp)
        }

        Logger.library.debug("Similar backfill: \(result.count)/\(targetSize) tracks (seeds: \(seeds.artistIds.count) artists, \(seeds.genres.count) genres, recent: \(recent.count))")
        return result
    }

    func endlessExtension(seedTrackId: String, targetSize: Int, excludedIds: Set<String>) async throws -> [DisplayableSong] {
        // Prefer a sonic Instant Mix of the track playing now. Over-fetch (2×) so that dropping what
        // is already queued still leaves a full batch. instantMix preserves the server's similarity
        // order, so the extension flows naturally from what is playing.
        let mix = (try? await instantMix(from: .song(id: seedTrackId), count: targetSize * 2)) ?? []
        let fresh = mix.filter { !excludedIds.contains($0.id) }

        // No similarity data at all (no AudioMuse, no Navidrome agent) → same fallback as Instant Mix:
        // the library heuristic built from history, discographies and genres.
        guard !fresh.isEmpty else {
            Logger.library.debug("Endless extension: no similarity for seed \(seedTrackId, privacy: .public) → library fallback")
            return try await similarBackfillQueue(targetSize: targetSize, excludedIds: excludedIds)
        }
        if fresh.count >= targetSize {
            Logger.library.debug("Endless extension: \(fresh.count) similar to seed \(seedTrackId, privacy: .public), using \(targetSize)")
            return Array(fresh.prefix(targetSize))
        }

        // A short similar set (small library) is topped up from the same heuristic so the queue keeps
        // growing rather than stalling a few tracks on.
        var excluded = excludedIds
        excluded.formUnion(fresh.map { $0.id })
        let topUp = (try? await similarBackfillQueue(targetSize: targetSize - fresh.count, excludedIds: excluded)) ?? []
        Logger.library.debug("Endless extension: \(fresh.count) similar + \(topUp.count) library top-up for seed \(seedTrackId, privacy: .public)")
        return fresh + topUp
    }

    // MARK: - Similar artists support

    func topSongs(artist: String, count: Int) async throws -> [DisplayableSong] {
        try await client().getTopSongs(artist: artist, count: count).map { DisplayableSong(from: $0) }
    }

    func instantMix(from seed: InstantMixSeed, count: Int) async throws -> [DisplayableSong] {
        let tStart = Date()
        let c = try await client()

        // 1) Base similar songs from the seed. A good similarity service (AudioMuse, via Navidrome's
        //    plugin) returns a full list ALREADY ORDERED by relevance — that ordering is the whole
        //    value, so it must be preserved verbatim, never reshuffled.
        let tBase = Date()
        let base: [Song]
        switch seed {
        case .song(let id), .album(let id):
            base = try await c.getSimilarSongs(id: id, count: count)
        case .artist(let id):
            base = try await c.getSimilarSongs2(id: id, count: count)
        }
        let baseMs = Int(Date().timeIntervalSince(tBase) * 1000)
        guard !base.isEmpty else {
            Logger.library.info("[MIX-TIMING] base=\(baseMs, privacy: .public)ms → empty, aborting")
            return []
        }

        // The base already fills the request → return it exactly as the server ordered it. No fan-out
        // (which would fire a getSimilarArtists per artist and waste round-trips) and no reordering.
        // This is the common case with AudioMuse, and it is what makes Cassette's mix match the
        // server's own.
        if base.count >= count {
            let totalMs = Int(Date().timeIntervalSince(tStart) * 1000)
            Logger.library.info("[MIX-TIMING] total=\(totalMs, privacy: .public)ms base=\(baseMs, privacy: .public)ms(\(base.count, privacy: .public) tracks) — full, used verbatim in server order")
            return Array(base.prefix(count)).map { DisplayableSong(from: $0) }
        }

        // 2) Weak server: the base came back short (often just the seed's own neighbourhood). Broaden
        //    by fanning out on the artists we found. These are APPENDED behind the base so the base
        //    keeps its order and still leads — variety is added at the tail, not by reshuffling.
        var fanArtists: [String] = []
        var seenArtists = Set<String>()
        if case .artist(let id) = seed, seenArtists.insert(id).inserted { fanArtists.append(id) }
        for song in base {
            guard let aid = song.artistId, seenArtists.insert(aid).inserted else { continue }
            fanArtists.append(aid)
        }
        fanArtists = Array(fanArtists.prefix(Self.instantMixFanOutArtists))

        let tFan = Date()
        var expansions: [Song] = []
        await withTaskGroup(of: [Song].self) { group in
            for aid in fanArtists {
                group.addTask {
                    (try? await c.getSimilarSongs2(id: aid, count: Self.instantMixFanOutCount)) ?? []
                }
            }
            for await songs in group {
                expansions.append(contentsOf: songs)
            }
        }
        let fanMs = Int(Date().timeIntervalSince(tFan) * 1000)

        // 3) Base first (in order), then the deduped fan-out tail, trimmed to count.
        let assembled = Self.assembleMix(base: base, expansions: expansions, count: count)
        let totalMs = Int(Date().timeIntervalSince(tStart) * 1000)
        Logger.library.info("[MIX-TIMING] total=\(totalMs, privacy: .public)ms base=\(baseMs, privacy: .public)ms(\(base.count, privacy: .public) tracks) fanout=\(fanMs, privacy: .public)ms(\(fanArtists.count, privacy: .public) calls) → \(assembled.count, privacy: .public) tracks (base order preserved)")
        return assembled.map { DisplayableSong(from: $0) }
    }

    /// Base first — in the exact order the server returned it — then the fan-out expansions, deduped
    /// by song id, trimmed to `count`. The base ordering is never disturbed; the point of the fan-out
    /// is only to lengthen a short mix, at the tail.
    nonisolated static func assembleMix(base: [Song], expansions: [Song], count: Int) -> [Song] {
        var seen = Set<String>()
        let merged = (base + expansions).filter { seen.insert($0.id).inserted }
        return Array(merged.prefix(count))
    }

    /// Fan-out tuning for Instant Mix diversity. `nonisolated` so the actor's `instantMix` can read them
    /// synchronously (the module defaults types to MainActor isolation).
    nonisolated private static let instantMixFanOutArtists = 8
    nonisolated private static let instantMixFanOutCount = 25


    func getArtistInfo(forArtistID artistID: String, count: Int) async throws -> ArtistInfo {
        await noticeServerChange()
        if let cached = artistInfoCache[artistID] {
            Logger.library.debug("[ARTIST-INFO] cache hit artistId=\(artistID, privacy: .public) similarCount=\(cached.similarArtist?.count ?? 0, privacy: .public)")
            return cached
        }
        Logger.library.debug("[ARTIST-INFO] cache miss — network call artistId=\(artistID, privacy: .public) count=\(count, privacy: .public)")
        let started = Date()
        do {
            let info = try await client().getArtistInfo2(id: artistID, count: count)
            let elapsed = Date().timeIntervalSince(started)
            Logger.library.debug("[ARTIST-INFO] success artistId=\(artistID, privacy: .public) \(String(format: "%.2f", elapsed), privacy: .public)s similarCount=\(info.similarArtist?.count ?? 0, privacy: .public)")
            artistInfoCache[artistID] = info
            return info
        } catch {
            let elapsed = Date().timeIntervalSince(started)
            Logger.library.warning("[ARTIST-INFO] FAILED after \(String(format: "%.2f", elapsed), privacy: .public)s artistId=\(artistID, privacy: .public): \(error, privacy: .public)")
            throw error
        }
    }

    func getArtistMBID(forArtistID artistID: String) async throws -> String? {
        try await getArtistInfo(forArtistID: artistID, count: 20).musicBrainzId
    }

    func findArtist(byName name: String) async -> ArtistID3? {
        await noticeServerChange()
        if artistNameIndex == nil {
            if indexBuildTask == nil {
                Logger.library.debug("[FIND-ARTIST] index not built — starting build name=\(name, privacy: .public)")
                indexBuildTask = Task { await self.buildArtistNameIndex() }
            } else {
                Logger.library.debug("[FIND-ARTIST] awaiting in-progress build name=\(name, privacy: .public)")
            }
            _ = await indexBuildTask?.value
            indexBuildTask = nil
        } else {
            Logger.library.debug("[FIND-ARTIST] index ready entries=\(self.artistNameIndex?.count ?? 0, privacy: .public) name=\(name, privacy: .public)")
        }
        let normalized = Self.normalizeArtistName(name)
        if let found = artistNameIndex?[normalized] {
            Logger.library.debug("[FIND-ARTIST] FOUND '\(name, privacy: .public)' → id=\(found.id, privacy: .public)")
            return found
        }
        Logger.library.debug("[FIND-ARTIST] NOT FOUND '\(name, privacy: .public)'")
        return nil
    }

    private func buildArtistNameIndex() async {
        guard let source = try? await client(), let indices = try? await artists() else { return }
        let all = indices.flatMap { $0.artist }
        var index: [String: ArtistID3] = [:]
        index.reserveCapacity(all.count)
        for (i, a) in all.enumerated() {
            let key = Self.normalizeArtistName(a.name)
            if index[key] == nil { index[key] = a }
            if i % 200 == 0 && i > 0 { await Task.yield() }
        }
        guard source === lastClient else { return }
        artistNameIndex = index
        Logger.library.info("[FIND-ARTIST] index built: \(all.count, privacy: .public) entries")
    }

    /// Applies diacritics-insensitive folding, lowercasing, and whitespace trimming.
    /// `internal` so it is accessible from the test target via `@testable import`.
    nonisolated static func normalizeArtistName(_ name: String) -> String {
        name
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func offlineSmartShuffle(targetSize: Int) async -> [DisplayableSong] {
        guard let activeServerId = await MainActor.run(body: { serverService.state.activeServer?.id }) else {
            Logger.library.debug("Smart shuffle offline: no active server, returning empty")
            return []
        }

        let songs: [DisplayableSong] = await MainActor.run {
            let context = ModelContext(modelContainer)
            let descriptor = FetchDescriptor<DownloadedTrack>(
                predicate: #Predicate<DownloadedTrack> { $0.serverId == activeServerId }
            )
            let downloads = (try? context.fetch(descriptor)) ?? []
            guard !downloads.isEmpty else {
                Logger.library.debug("Smart shuffle offline: no downloads available")
                return []
            }
            let selected = Array(downloads.shuffled().prefix(targetSize))
            Logger.library.debug("Smart shuffle offline: \(selected.count) tracks from \(downloads.count) downloads")
            return selected.map { DisplayableSong(from: $0) }
        }

        return songs
    }
}
