// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(iOS)
import Intents
import Testing
import UIKit
@testable import Cassette

@Suite("SiriKit requests")
struct SiriKitTests {
    private func search(
        _ type: INMediaItemType, name: String? = nil, artist: String? = nil, order: INMediaSortOrder = .unknown,
        reference: INMediaReference = .unknown
    ) -> INMediaSearch {
        INMediaSearch(
            mediaType: type, sortOrder: order, mediaName: name, artistName: artist, albumName: nil, genreNames: nil,
            moodNames: nil, releaseDate: nil, reference: reference, mediaIdentifier: nil
        )
    }

    @Test("“Play Cassette” and “play music” ask for nothing in particular")
    func openEnded() {
        #expect(VoiceMediaRequest(nil as INMediaSearch?)?.isOpenEnded == true)
        #expect(VoiceMediaRequest(search(.music))?.isOpenEnded == true)
    }

    @Test("What Siri heard reaches the request")
    func fields() {
        #expect(VoiceMediaRequest(search(.song, name: "Hello", artist: "Adele"))
            == VoiceMediaRequest(kind: .song, name: "Hello", artist: "Adele"))
        #expect(VoiceMediaRequest(search(.album, artist: "Adele", order: .newest))
            == VoiceMediaRequest(kind: .album, artist: "Adele", order: .newest))
        #expect(VoiceMediaRequest(search(.song, reference: .currentlyPlaying))?.refersToCurrent == true)
    }

    @Test("Podcasts and films are not for Cassette", arguments: [INMediaItemType.podcastShow, .audioBook, .movie])
    func unsupported(type: INMediaItemType) {
        #expect(VoiceMediaRequest(search(type, name: "Anything")) == nil)
    }

    @Test("Shuffle, repeat and queue position")
    func options() {
        let plain = VoicePlaybackOptions(INPlayMediaIntent())
        #expect(plain == VoicePlaybackOptions())
        let full = VoicePlaybackOptions(INPlayMediaIntent(
            playShuffled: true, playbackRepeatMode: .one, playbackQueueLocation: .later
        ))
        #expect(full == VoicePlaybackOptions(shuffled: true, repeatMode: .one, position: .later))
    }

    @Test("Siri learns the album or artist that was chosen, not just its first song")
    func donated() {
        let one = DisplayableSong.voiceFixture("1", "Changes", artist: "David Bowie", album: "Hunky Dory")
        let two = DisplayableSong.voiceFixture("2", "Oh! You Pretty Things", artist: "David Bowie", album: "Hunky Dory")
        let three = DisplayableSong.voiceFixture("3", "Heroes", artist: "David Bowie", album: "Heroes")
        let four = DisplayableSong.voiceFixture("4", "Hello", artist: "Adele", album: "25")
        #expect(SiriFamiliarity.container(of: [one, two], startIndex: 0)?.identifier == "album|al-Hunky Dory")
        #expect(SiriFamiliarity.container(of: [one, two, three], startIndex: 0)?.identifier == "artist|ar-David Bowie")
        #expect(SiriFamiliarity.container(of: [one, four], startIndex: 1)?.identifier == "song|4")
        #expect(SiriFamiliarity.container(of: [one], startIndex: 0)?.identifier == "song|1")
        #expect(SiriFamiliarity.container(of: [], startIndex: 0) == nil)
    }

    @Test("The app takes the music intents and leaves the others")
    @MainActor
    func handler() {
        let delegate = AppDelegate()
        let app = UIApplication.shared
        #expect(delegate.application(app, handlerFor: INPlayMediaIntent()) is SiriMediaHandler)
        #expect(delegate.application(app, handlerFor: INUpdateMediaAffinityIntent(mediaItems: nil, mediaSearch: nil, affinityType: .like)) is SiriMediaHandler)
        #expect(delegate.application(app, handlerFor: INSearchForMediaIntent(mediaItems: nil, mediaSearch: nil)) == nil)
    }
}
#endif
