// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import CarPlay
import OSLog
import SwiftData
import SwiftSonic
import UIKit

/// Cassette's CarPlay interface: Home, Recents, Library and Search.
///
/// CarPlay wants its templates synchronously, so every tab is handed over empty and filled by
/// `updateSections` once the server answers. A driver sees the tab bar immediately rather than a
/// frozen screen, and a tab that fails says so instead of staying blank.
@MainActor
final class CarPlayLibrary {
    let container: AppContainer
    let interfaceController: CPInterfaceController

    private let homeTemplate: CPListTemplate
    private let recentsTemplate: CPListTemplate
    private let libraryTemplate: CPListTemplate
    private let searchTemplate = CPSearchTemplate()
    /// The tab itself is a list: CPTabBarTemplate only accepts certain template classes, and a
    /// search template handed to it directly takes the whole root down with it.
    private let searchTabTemplate: CPListTemplate
    private var search: CarPlaySearch?
    private var nowPlaying: CarPlayNowPlaying?
    private var limits: CarPlaySessionLimits?

    /// Never hardcoded: CarPlay refuses a list longer than this, and the cap moves between releases.
    var itemLimit: Int { CPListTemplate.maximumItemCount }

    /// How many covers go in a top row. CarPlay drops the extras silently, and this is the only
    /// number here that is not read from an API — confirm it against CPListImageRowItem's own cap.
    private let imageRowCount = 8

    /// Past this many rows, a list opens on its letters instead.
    private let flatListLimit = 40

    init(container: AppContainer, interfaceController: CPInterfaceController) {
        self.container = container
        self.interfaceController = interfaceController

        homeTemplate = CPListTemplate(title: "Home", sections: [])
        homeTemplate.tabTitle = "Home"
        homeTemplate.tabImage = UIImage(systemName: "house")

        recentsTemplate = CPListTemplate(title: "Recents", sections: [])
        recentsTemplate.tabTitle = "Recents"
        recentsTemplate.tabImage = UIImage(systemName: "clock")

        libraryTemplate = CPListTemplate(title: "Library", sections: [])
        libraryTemplate.tabTitle = "Library"
        libraryTemplate.tabImage = UIImage(systemName: "music.note.house")

        searchTabTemplate = CPListTemplate(title: "Search", sections: [])
        searchTabTemplate.tabTitle = "Search"
        searchTabTemplate.tabImage = UIImage(systemName: "magnifyingglass")
    }

    func start() {
        let search = CarPlaySearch(library: self)
        self.search = search
        searchTemplate.delegate = search

        let nowPlaying = CarPlayNowPlaying(library: self)
        self.nowPlaying = nowPlaying
        nowPlaying.configure()

        limits = CarPlaySessionLimits { [weak self] in self?.buildSearchTab() }
        buildSearchTab()

        let tabBar = CPTabBarTemplate(templates: [homeTemplate, recentsTemplate, libraryTemplate, searchTabTemplate])
        interfaceController.setRootTemplate(tabBar, animated: false) { success, error in
            // CarPlay rejects a root it does not like and leaves a blank screen behind, with no
            // crash and nothing in the app's own logs. This is the only place it says why.
            if let error {
                Logger.carPlay.error("Root template refused: \(String(describing: error), privacy: .public)")
            } else {
                Logger.carPlay.notice("Root template set: \(success, privacy: .public)")
            }
        }

        buildLibraryMenu()
        for template in [homeTemplate, recentsTemplate] {
            template.updateSections([CPListSection(items: [CPListItem(text: "Loading…", detailText: nil)])])
        }

        Task { await loadHome() }
        Task { await loadRecents() }
    }

    // MARK: - Home

    private func loadHome() async {
        do {
            let recent = Array(try await container.libraryService.recentlyAddedAlbums(size: itemLimit)
                .prefix(itemLimit))
            guard !recent.isEmpty else {
                fill(homeTemplate, with: [], emptyMessage: "Nothing here yet")
                return
            }

            // The list goes up with no covers at all, then the covers land on it. Waiting for the
            // artwork would leave a driver looking at a spinner over a mobile connection.
            let items = recent.map(albumItem)
            homeTemplate.updateSections([section(items, header: "Recently added")])

            let heads = Array(recent.prefix(imageRowCount))
            if let row = await coverRow(for: heads, title: "Jump back in") {
                homeTemplate.updateSections([CPListSection(items: [row]), section(items, header: "Recently added")])
            }
        } catch {
            fail(homeTemplate, error, what: "home")
        }
    }

    private func loadRecents() async {
        do {
            let albums = Array(try await container.libraryService.recentlyPlayedAlbums(size: itemLimit)
                .prefix(itemLimit))
            fill(recentsTemplate, with: albums.map(albumItem), emptyMessage: "Nothing played yet")
        } catch {
            fail(recentsTemplate, error, what: "recents")
        }
    }

    private func buildSearchTab() {
        guard limits?.isKeyboardAvailable ?? true else {
            // Saying why beats a row that looks tappable and opens nothing.
            let blocked = CPListItem(text: "Search is unavailable while driving", detailText: "Ask Siri, or search once you have stopped")
            blocked.setImage(UIImage(systemName: "hand.raised"))
            searchTabTemplate.updateSections([CPListSection(items: [blocked])])
            return
        }

        let item = CPListItem(text: "Search your library", detailText: nil)
        item.setImage(UIImage(systemName: "magnifyingglass"))
        item.handler = { [weak self] _, completion in
            guard let self else { completion(); return }
            interfaceController.pushTemplate(searchTemplate, animated: true) { _, error in
                if let error {
                    Logger.carPlay.error("Search template refused: \(String(describing: error), privacy: .public)")
                }
                completion()
            }
        }
        searchTabTemplate.updateSections([CPListSection(items: [item])])
    }

    // MARK: - Library

    private func buildLibraryMenu() {
        let entries: [(String, String, @MainActor () async -> Void)] = [
            ("Playlists", "music.note.list", { [weak self] in await self?.showPlaylists() }),
            ("Albums", "square.stack", { [weak self] in await self?.showAlbums() }),
            ("Artists", "person", { [weak self] in await self?.showArtists() }),
            ("Favourites", "heart", { [weak self] in await self?.showFavourites() }),
            ("Downloads", "arrow.down.circle", { [weak self] in await self?.showDownloads() }),
        ]
        let items = entries.map { title, symbol, action -> CPListItem in
            let item = CPListItem(text: title, detailText: nil)
            item.setImage(UIImage(systemName: symbol))
            item.handler = { _, completion in
                Task { @MainActor in
                    await action()
                    completion()
                }
            }
            return item
        }
        libraryTemplate.updateSections([CPListSection(items: items)])
    }

    private func showPlaylists() async {
        await push(title: "Playlists", loading: {
            let playlists = try await self.container.libraryService.playlists()
            return playlists.prefix(self.itemLimit).map(self.playlistItem)
        })
    }

    private func showAlbums() async {
        await push(title: "Albums", loading: {
            let albums = try await self.container.libraryService.allAlbums()
            return self.byLetter(
                AlphabeticalGroups.make(albums, name: \.name), title: "Albums", row: self.albumItem
            )
        })
    }

    private func showArtists() async {
        await push(title: "Artists", loading: {
            // The server's own index, which already files "The Beatles" under B.
            let groups = try await self.container.libraryService.artists()
                .map { AlphabeticalGroups.Group(letter: $0.name, items: $0.artist) }
            return self.byLetter(groups, title: "Artists", row: self.artistItem)
        })
    }

    /// A short list as it is, a long one as a list of letters. Turning a car's knob through hundreds
    /// of rows takes minutes, and CarPlay cuts whatever goes past its own limit.
    private func byLetter<Item>(
        _ groups: [AlphabeticalGroups.Group<Item>],
        title: String,
        row: @escaping @MainActor (Item) -> CPListItem
    ) -> [CPListItem] {
        let count = groups.reduce(0) { $0 + $1.items.count }
        // Some cars allow so few rows that the letters themselves would not fit.
        guard count > flatListLimit, groups.count <= itemLimit else {
            return groups.flatMap(\.items).prefix(itemLimit).map(row)
        }
        return groups.map { group in
            item(title: group.letter, subtitle: "\(group.items.count)") { [weak self] in
                await self?.push(title: "\(title) – \(group.letter)", loading: {
                    group.items.prefix(self?.itemLimit ?? 0).map(row)
                })
            }
        }
    }

    // MARK: - Downloads

    /// What this device holds, read from its own database: it opens without a network.
    private func showDownloads() async {
        await push(title: "Downloads", loading: {
            guard let serverId = self.container.serverState.activeServer?.id else { return [] }
            let context = self.container.modelContainer.mainContext
            let playlists = try context.fetch(FetchDescriptor<DownloadedPlaylist>(
                predicate: #Predicate { $0.serverId == serverId }, sortBy: [SortDescriptor(\.name)]
            ))
            let albums = try context.fetch(FetchDescriptor<DownloadedAlbum>(
                predicate: #Predicate { $0.serverId == serverId }, sortBy: [SortDescriptor(\.name)]
            ))
            let tracks = try context.fetch(FetchDescriptor<DownloadedTrack>(
                predicate: #Predicate { $0.serverId == serverId }, sortBy: [SortDescriptor(\.title)]
            )).map { DisplayableSong(from: $0) }
            guard !tracks.isEmpty else { return [] }

            let bySongId = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var rows = [self.item(title: "All downloaded tracks", subtitle: self.trackCount(tracks.count)) { [weak library = self] in
                await library?.showTracks(tracks, title: "Downloads")
            }]
            rows += playlists.map { playlist in
                let songs = playlist.songIds.compactMap { bySongId[$0] }
                return self.item(title: playlist.name, subtitle: "Playlist", coverArtId: playlist.coverArtId) { [weak library = self] in
                    await library?.showTracks(songs, title: playlist.name)
                }
            }
            rows += albums.map { album in
                let songs = tracks.filter { $0.albumId == album.albumId }
                    .sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                return self.item(title: album.name, subtitle: album.artist, coverArtId: album.coverArtId) { [weak library = self] in
                    await library?.showTracks(songs, title: album.name)
                }
            }
            return Array(rows.prefix(self.itemLimit))
        })
    }

    private func showTracks(_ tracks: [DisplayableSong], title: String) async {
        await push(title: title, loading: {
            self.playAllHeader(tracks) + self.songItems(Array(tracks.prefix(self.itemLimit - 1)))
        })
    }

    private func showFavourites() async {
        await push(title: "Favourites", loading: {
            let tracks = (try await self.container.libraryService.getStarred2().song ?? [])
                .map { DisplayableSong(from: $0) }
            return self.songItems(Array(tracks.prefix(self.itemLimit)))
        })
    }

    // MARK: - Detail screens

    private func openPlaylist(_ playlist: Playlist) async {
        await push(title: playlist.name, loading: {
            let tracks = (try await self.container.libraryService.playlist(id: playlist.id).entry ?? [])
                .map { DisplayableSong(from: $0) }
            return self.playAllHeader(tracks) + self.songItems(Array(tracks.prefix(self.itemLimit)))
        })
    }

    func openAlbum(_ album: AlbumID3) async {
        await openAlbum(id: album.id, name: album.name)
    }

    func openAlbum(id: String, name: String) async {
        await push(title: name, loading: {
            let album = try await self.container.libraryService.album(id: id)
            let tracks = (album.song ?? []).map { DisplayableSong(from: $0) }
            var rows = self.playAllHeader(tracks) + self.songItems(Array(tracks.prefix(self.itemLimit - 2)))
            if let artistId = album.artistId, let artist = album.artist {
                rows.append(self.item(title: "More by \(artist)", subtitle: nil) { [weak library = self] in
                    await library?.openArtist(id: artistId, name: artist)
                })
            }
            return rows
        })
    }

    func openArtist(_ artist: ArtistID3) async {
        await openArtist(id: artist.id, name: artist.name)
    }

    func openArtist(id: String, name: String) async {
        await push(title: name, loading: {
            let albums = try await self.container.libraryService.artist(id: id).album ?? []
            return albums.prefix(self.itemLimit).map(self.albumItem)
        })
    }

    /// A driver should not have to pick a first track to start a record. This is always the top row.
    private func playAllHeader(_ tracks: [DisplayableSong]) -> [CPListItem] {
        guard !tracks.isEmpty else { return [] }
        let item = CPListItem(text: "Play all", detailText: trackCount(tracks.count))
        item.setImage(UIImage(systemName: "play.fill"))
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.play(tracks, startIndex: 0)
                completion()
            }
        }
        return [item]
    }

    // MARK: - Playback

    func play(_ tracks: [DisplayableSong], startIndex: Int) async {
        guard !tracks.isEmpty else { return }
        do {
            try await container.playerService.play(tracks: tracks, startIndex: startIndex)
            nowPlaying?.refreshButtons()
            showNowPlaying()
        } catch {
            log(error, what: "playback")
        }
    }

    private func showNowPlaying() {
        // Pushing again when it is already on top would stack a second copy, and the driver would
        // need two taps to get back to the list.
        guard interfaceController.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    // MARK: - Building blocks

    func playlistItem(_ playlist: Playlist) -> CPListItem {
        item(title: playlist.name, subtitle: trackCount(playlist.songCount), coverArtId: playlist.coverArt) { [weak self] in
            await self?.openPlaylist(playlist)
        }
    }

    func artistItem(_ artist: ArtistID3) -> CPListItem {
        item(title: artist.name, subtitle: nil, coverArtId: artist.coverArt) { [weak self] in
            await self?.openArtist(artist)
        }
    }

    func albumItem(_ album: AlbumID3) -> CPListItem {
        item(title: album.name, subtitle: album.artist, coverArtId: album.coverArt) { [weak self] in
            await self?.openAlbum(album)
        }
    }

    /// Every track starts the whole list at its own index, so the queue carries on afterwards
    /// instead of stopping after one song.
    func songItems(_ tracks: [DisplayableSong]) -> [CPListItem] {
        tracks.enumerated().map { index, track in
            item(title: track.title, subtitle: track.artist, coverArtId: track.coverArtId) { [weak self] in
                await self?.play(tracks, startIndex: index)
            }
        }
    }

    func item(
        title: String,
        subtitle: String?,
        coverArtId: String? = nil,
        action: @escaping @MainActor () async -> Void
    ) -> CPListItem {
        let listItem = CPListItem(text: title, detailText: subtitle)
        listItem.handler = { _, completion in
            Task { @MainActor in
                await action()
                completion()
            }
        }
        CarPlayArtwork.attach(
            to: listItem,
            coverArtId: coverArtId,
            cache: container.artworkImageCache,
            size: CPListItem.maximumImageSize
        )
        return listItem
    }

    private func coverRow(for albums: [AlbumID3], title: String) async -> CPListImageRowItem? {
        let ids = albums.compactMap(\.coverArt)
        guard !ids.isEmpty else { return nil }
        let images = await CarPlayArtwork.load(
            coverArtIds: ids,
            cache: container.artworkImageCache,
            size: CPListImageRowItem.maximumImageSize
        )
        // A partial fetch would misalign images and albums, and the driver would tap the wrong record.
        guard images.count == ids.count else { return nil }

        let row = CPListImageRowItem(text: title, images: images)
        row.listImageRowHandler = { [weak self] _, index, completion in
            Task { @MainActor in
                guard let self, albums.indices.contains(index) else { completion(); return }
                await self.openAlbum(albums[index])
                completion()
            }
        }
        return row
    }

    /// Pushes a screen that is already on display while its contents load, so a tap never looks lost.
    private func push(title: String, loading: @escaping @MainActor () async throws -> [CPListItem]) async {
        let template = CPListTemplate(title: title, sections: [
            CPListSection(items: [CPListItem(text: "Loading…", detailText: nil)]),
        ])
        interfaceController.pushTemplate(template, animated: true) { _, error in
            if let error {
                Logger.carPlay.error("Push refused for \(title, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        do {
            let items = try await loading()
            fill(template, with: items, emptyMessage: "Nothing here")
        } catch {
            fail(template, error, what: title)
        }
    }

    // MARK: - Helpers

    private func section(_ items: [CPListItem], header: String) -> CPListSection {
        CPListSection(items: items, header: header, sectionIndexTitle: nil)
    }

    private func fill(_ template: CPListTemplate, with items: [CPListItem], emptyMessage: String) {
        guard !items.isEmpty else {
            template.updateSections([CPListSection(items: [CPListItem(text: emptyMessage, detailText: nil)])])
            return
        }
        template.updateSections([CPListSection(items: items)])
    }

    private func fail(_ template: CPListTemplate, _ error: Error, what: String) {
        log(error, what: what)
        template.updateSections([CPListSection(items: [CPListItem(text: "Unavailable", detailText: nil)])])
    }

    /// Logs the error type only. A description could carry the server URL or a credential, and
    /// nothing in Cassette puts those in a log.
    func log(_ error: Error, what: String) {
        Logger.carPlay.error("Failed to load \(what, privacy: .public): \(String(describing: type(of: error)), privacy: .public)")
    }

    func trackCount(_ count: Int?) -> String? {
        guard let count else { return nil }
        return count == 1 ? "1 track" : "\(count) tracks"
    }
}
#endif
