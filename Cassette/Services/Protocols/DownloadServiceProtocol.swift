// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic

nonisolated struct DownloadProgress: Sendable {
    let songId: String
    let serverId: UUID
    let progress: Double    // 0.0 → 1.0
    let totalBytes: Int64?
    let receivedBytes: Int64
}

nonisolated struct LocalAlbumData: Sendable {
    let albumId: String
    let albumName: String
    let artistName: String?
    let coverArtId: String?
    let songs: [DisplayableSong]
}

/// An artist reconstructed from what is on disk. `albums` carries each downloaded album with its tracks;
/// `tracks` is the same set flattened, in album/track order, for playback.
nonisolated struct LocalArtistData: Sendable {
    let artistId: String
    let artistName: String
    let coverArtId: String?
    let albums: [LocalAlbumData]
    let tracks: [DisplayableSong]
}

nonisolated struct LocalPlaylistData: Sendable {
    let playlistId: String
    let name: String
    let coverArtId: String?
    let songs: [DisplayableSong]
}

/// The file tags kept with a download. `nil` means the server does not know the value.
nonisolated struct SongTags: Equatable, Sendable {
    var bpm: Int?
    var year: Int?
    var bitRate: Int?

    var isEmpty: Bool { bpm == nil && year == nil && bitRate == nil }
}

protocol DownloadServiceProtocol: AnyObject, Sendable {
    /// Live stream of in-progress downloads for UI progress display.
    var progressStream: AsyncStream<[DownloadProgress]> { get }

    func downloadedURL(forSongId songId: String, serverId: UUID) async -> URL?
    func isDownloaded(songId: String, serverId: UUID) async -> Bool
    /// Returns all song IDs that have been fully downloaded for a given server.
    func downloadedSongIds(serverId: UUID) async -> Set<String>

    /// Returns the local file URL for a downloaded cover art, or nil if not cached.
    func localCoverArtURL(forId coverArtId: String) async -> URL?

    /// Persists cover image data to the shared cover art directory (best-effort, errors are logged).
    func persistCover(_ data: Data, forId coverArtId: String) async

    /// Removes the cached cover art file for the given ID. No-op if not on disk.
    func removeCover(forId coverArtId: String) async

    /// Deletes only the re-fetchable `{id}@thumb` / `{id}@hero` tier files, never the bare
    /// `{id}` covers kept for offline downloads. Returns count deleted.
    @discardableResult
    func clearStreamingCovers() async -> Int
    /// Re-fetches the offline covers in `referencedIds` that are missing from disk, bounded and
    /// silent. Returns count repaired.
    @discardableResult
    func healMissingCovers(referencedIds: Set<String>) async -> Int

    /// Deletes orphaned cover files whose name is not in `referencedIds`. Returns count deleted.
    @discardableResult
    func garbageCollectOrphanedCovers(referencedIds: Set<String>) async -> Int

    /// Returns offline-playable album data assembled from persisted tracks, or nil if not downloaded.
    func localAlbumData(albumId: String, serverId: UUID) async -> LocalAlbumData?
    /// Returns offline-playable playlist data assembled from persisted tracks, or nil if not downloaded.
    func localPlaylistData(playlistId: String, serverId: UUID) async -> LocalPlaylistData?
    /// Returns the artist's downloaded albums and tracks, or nil if nothing of theirs is on disk.
    /// `artistName` is a fallback matcher for tracks whose server omitted `artistId`.
    func localArtistData(artistId: String, artistName: String?, serverId: UUID) async -> LocalArtistData?

    /// Every downloaded track of a server, for browsing offline.
    func localSongs(serverId: UUID) async -> [DisplayableSong]
    /// Writes tags onto tracks already on disk — those downloaded before the fields existed, or
    /// retagged since. `tagsBySongId` comes from the server's song list.
    func backfillTags(_ tagsBySongId: [String: SongTags], serverId: UUID) async

    /// Repairs a downloaded playlist whose `songIds` is empty (e.g. records written before the
    /// field existed) by persisting the authoritative track order intersected with the tracks
    /// actually on disk. No-op when `songIds` is already populated or the record is absent.
    /// Lets pre-migration downloads become readable offline after one online open.
    func backfillPlaylistSongIds(playlistId: String, serverId: UUID, orderedSongIds: [String]) async

    // TODO(v1.x): switch to background URLSession with resume support.
    // v1 uses foreground URLSession — user must keep the app open during download.
    func download(song: Song, serverId: UUID) async throws
    func download(album: AlbumID3, serverId: UUID) async throws
    func download(playlist: PlaylistWithSongs, serverId: UUID) async throws

    /// Returns `true` if a download task is currently in-flight for this song.
    func isDownloading(songId: String, serverId: UUID) async -> Bool
    func isDownloadingAlbum(_ albumId: String) async -> Bool
    func isDownloadingPlaylist(_ playlistId: String) async -> Bool
    func cancelDownload(songId: String, serverId: UUID) async
    func remove(songId: String, serverId: UUID) async throws
    func remove(albumId: String, serverId: UUID) async throws
    func remove(playlistId: String, serverId: UUID) async throws
}

extension DownloadServiceProtocol {
    func localSongs(serverId: UUID) async -> [DisplayableSong] { [] }
    func backfillTags(_ tagsBySongId: [String: SongTags], serverId: UUID) async {}
}
