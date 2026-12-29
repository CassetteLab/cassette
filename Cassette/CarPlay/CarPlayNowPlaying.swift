// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import CarPlay
import OSLog
import UIKit

/// The Now Playing screen's extra controls.
///
/// Artwork, title, scrubber and transport come from `NowPlayingService` through
/// MPNowPlayingInfoCenter — none of that is rebuilt here. This adds only what CarPlay cannot infer:
/// favourite, shuffle, repeat, the way to the album, and the queue behind Up Next.
@MainActor
final class CarPlayNowPlaying: NSObject, CPNowPlayingTemplateObserver {
    private weak var library: CarPlayLibrary?

    init(library: CarPlayLibrary) {
        self.library = library
        super.init()
    }

    func configure() {
        let template = CPNowPlayingTemplate.shared
        template.add(self)
        template.isUpNextButtonEnabled = true
        template.upNextTitle = "Queue"
        template.isAlbumArtistButtonEnabled = true
        refreshButtons()
        observeTrack()
    }

    /// The heart belongs to the track, so it is drawn again whenever the track changes.
    private func observeTrack() {
        guard let state = library?.container.playerState else { return }
        withObservationTracking {
            _ = state.currentTrack?.id
            _ = state.isLiveStream
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshButtons()
                self?.observeTrack()
            }
        }
    }

    func refreshButtons() {
        CPNowPlayingTemplate.shared.updateNowPlayingButtons(
            [shuffleButton(), favoriteButton(), repeatButton()].compactMap { $0 }
        )
    }

    // MARK: - Buttons

    private func shuffleButton() -> CPNowPlayingShuffleButton {
        CPNowPlayingShuffleButton { [weak self] _ in
            Task { @MainActor in
                guard let library = self?.library else { return }
                await library.container.playerService.toggleShuffle()
                self?.refreshButtons()
            }
        }
    }

    /// CarPlay draws no button for the system's like command, so the app brings its own.
    private func favoriteButton() -> CPNowPlayingButton? {
        guard let container = library?.container,
              !container.playerState.isLiveStream,
              let songId = container.playerState.currentTrack?.id else { return nil }
        let isFavorite = container.favoritesService.isFavorite(itemType: .song, itemId: songId)
        guard let image = UIImage(systemName: isFavorite ? "heart.fill" : "heart") else { return nil }
        return CPNowPlayingImageButton(image: image) { [weak self] _ in
            Task { @MainActor in
                do {
                    try await container.nowPlayingService.setCurrentTrackFavorite(!isFavorite)
                } catch {
                    self?.library?.log(error, what: "favourite")
                }
                self?.refreshButtons()
            }
        }
    }

    private func repeatButton() -> CPNowPlayingRepeatButton {
        CPNowPlayingRepeatButton { [weak self] _ in
            Task { @MainActor in
                guard let library = self?.library else { return }
                // Same cycle as the phone's queue control, so the two surfaces never disagree
                // about what the next press does.
                let next: RepeatMode = switch library.container.playerState.repeatMode {
                case .off: .all
                case .all: .one
                case .one: .off
                }
                await library.container.playerService.setRepeatMode(next)
                self?.refreshButtons()
            }
        }
    }

    // MARK: - Album

    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let library, let track = library.container.playerState.currentTrack else { return }
        Task { @MainActor in
            if let albumId = track.albumId {
                await library.openAlbum(id: albumId, name: track.albumName ?? track.title)
            } else if let artistId = track.artistId {
                await library.openArtist(id: artistId, name: track.artist ?? "Artist")
            }
        }
    }

    // MARK: - Up Next

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let library else { return }
        let state = library.container.playerState
        // What is left to play, not the whole queue: the driver asked what is coming, and the
        // tracks already behind them are noise on a car screen.
        let upcoming = Array(state.queue.dropFirst(state.currentIndex + 1).prefix(library.itemLimit))
        guard !upcoming.isEmpty else {
            Logger.carPlay.notice("Up Next tapped with nothing queued")
            return
        }
        let template = CPListTemplate(title: "Queue", sections: [
            CPListSection(items: library.songItems(upcoming)),
        ])
        library.interfaceController.pushTemplate(template, animated: true, completion: nil)
    }
}
#endif
