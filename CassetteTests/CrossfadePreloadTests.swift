// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AVFAudio
import Testing
@testable import Cassette

// MARK: - crossfadeVolume (equal-power curve)

@Suite("PlayerService.crossfadeVolume")
struct CrossfadeVolumeTests {

    @Test func fadeOutStartsAtBase() {
        #expect(PlayerService.crossfadeVolume(base: 1.0, progress: 0, phase: .fadeOut) == 1.0)
    }

    @Test func fadeOutEndsAtZero() {
        #expect(PlayerService.crossfadeVolume(base: 1.0, progress: 1, phase: .fadeOut) < 0.001)
    }

    @Test func fadeInStartsAtZero() {
        #expect(PlayerService.crossfadeVolume(base: 1.0, progress: 0, phase: .fadeIn) < 0.001)
    }

    @Test func fadeInEndsAtBase() {
        #expect(PlayerService.crossfadeVolume(base: 1.0, progress: 1, phase: .fadeIn) > 0.999)
    }

    @Test func midpointSumGreaterThanLinear() {
        // Equal-power: cos²(45°) + sin²(45°) = 1, each ≈ 0.707 vs 0.5 linear
        let out = PlayerService.crossfadeVolume(base: 1.0, progress: 0.5, phase: .fadeOut)
        let inV = PlayerService.crossfadeVolume(base: 1.0, progress: 0.5, phase: .fadeIn)
        #expect(Double(out) > 0.7 && Double(inV) > 0.7)
    }

    @Test func progressClampedBelow() {
        let v = PlayerService.crossfadeVolume(base: 0.8, progress: -1.0, phase: .fadeOut)
        #expect(v == PlayerService.crossfadeVolume(base: 0.8, progress: 0, phase: .fadeOut))
    }

    @Test func progressClampedAbove() {
        let v = PlayerService.crossfadeVolume(base: 0.8, progress: 2.0, phase: .fadeIn)
        #expect(v == PlayerService.crossfadeVolume(base: 0.8, progress: 1, phase: .fadeIn))
    }
}

// MARK: - shouldSchedulePrefetch

@Suite("PlayerService.shouldSchedulePrefetch")
struct ShouldSchedulePrefetchTests {

    @Test func dormantWhenDurationIsZero() {
        // Default crossfade duration = 0 → prefetch must never fire
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 0, remaining: 0) == false)
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 0, remaining: 5) == false)
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 0, remaining: 100) == false)
    }

    @Test func firesWhenRemainingWithinThreshold() {
        // threshold = duration + 15; remaining=20 with duration=8 → 20 <= 23 → true
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 8, remaining: 20) == true)
    }

    @Test func exactlyAtThreshold() {
        // remaining == crossfadeDuration + 15 → should fire (≤)
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 5, remaining: 20) == true)
    }

    @Test func doesNotFireBeyondThreshold() {
        // remaining=21 with duration=5 → 21 > 20 → false
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 5, remaining: 21) == false)
    }

    @Test func firesNearEndOfTrack() {
        #expect(PlayerService.shouldSchedulePrefetch(crossfadeDuration: 3, remaining: 2) == true)
    }
}

// MARK: - crossfadeDelay

@Suite("PlayerService.crossfadeDelay")
struct CrossfadeDelayTests {

    // 120 s: never hits the short-track guard (2 * 5 = 10)
    private func delay(
        crossfade: Double = 5, remaining: Double, hasNext: Bool = true, track: Double = 120, repeatOne: Bool = false
    ) -> Double? {
        PlayerService.crossfadeDelay(
            crossfadeDuration: crossfade, remaining: remaining, hasNext: hasNext, trackDuration: track, repeatOne: repeatOne
        )
    }

    @Test func dormantWhenDurationIsZero() {
        #expect(delay(crossfade: 0, remaining: 0.5) == nil)
    }

    @Test func dormantWhenNoNextTrack() {
        #expect(delay(remaining: 3, hasNext: false) == nil)
    }

    @Test func dormantWhenRemainingIsZero() {
        #expect(delay(remaining: 0) == nil)
    }

    @Test func dormantBeforeTheWindow() {
        #expect(delay(remaining: 7.1) == nil)
    }

    @Test func waitsForTheExactMomentWhenAhead() throws {
        // Seen 6.5 s before the end: the next track must start 5.3 s before it.
        #expect(abs(try #require(delay(remaining: 6.5)) - 1.2) < 0.001)
    }

    @Test func startsAtOnceInsideTheWindow() {
        // After a seek close to the end.
        #expect(delay(remaining: 4) == 0)
    }

    @Test func shortestCrossfadeIsSeenInTime() {
        // The position is sampled every 0.5 s: a 0.5 s crossfade has to be scheduled ahead.
        #expect(delay(crossfade: 0.5, remaining: 1.3) != nil)
    }

    @Test func shortTrackSkipsCrossfade() {
        #expect(delay(remaining: 3, track: 8) == nil)
        // Exactly twice the crossfade is still not long enough.
        #expect(delay(remaining: 3, track: 10) == nil)
        #expect(delay(remaining: 3, track: 10.1) != nil)
    }

    @Test func repeatOneSkipsCrossfade() {
        #expect(delay(remaining: 3, repeatOne: true) == nil)
    }
}

// MARK: - nextQueueIndex

@Suite("PlayerService.nextQueueIndex")
struct NextQueueIndexTests {

    @Test func followsTheQueue() {
        #expect(PlayerService.nextQueueIndex(after: 0, count: 3, repeatMode: .off) == 1)
        #expect(PlayerService.nextQueueIndex(after: 1, count: 3, repeatMode: .all) == 2)
    }

    @Test func endsWithTheQueue() {
        #expect(PlayerService.nextQueueIndex(after: 2, count: 3, repeatMode: .off) == nil)
        #expect(PlayerService.nextQueueIndex(after: 0, count: 0, repeatMode: .all) == nil)
    }

    @Test func wrapsWhenTheQueueRepeats() {
        #expect(PlayerService.nextQueueIndex(after: 2, count: 3, repeatMode: .all) == 0)
    }
}

// MARK: - PlaybackDecks

@Suite("PlaybackDecks")
struct PlaybackDecksTests {

    private func makeDeck() -> PlaybackDeck {
        PlaybackDeck(volume: 0.5, delegate: AudioStreamingDelegate())
    }

    @Test func swapWithoutStandbyKeepsTheActiveDeck() {
        let deck = makeDeck()
        let decks = PlaybackDecks(active: deck)
        decks.swap()
        #expect(decks.active === deck)
        #expect(decks.standby == nil)
    }

    @Test func swapExchangesTheDecks() {
        let first = makeDeck(), second = makeDeck()
        let decks = PlaybackDecks(active: first)
        decks.addStandby(second)
        decks.swap()
        #expect(decks.active === second)
        #expect(decks.standby === first)
        #expect(decks.isActive(ObjectIdentifier(second.player)))
        #expect(!decks.isActive(ObjectIdentifier(first.player)))
        #expect(decks.all.count == 2)
    }

    @Test func eachDeckHasItsOwnReplayGain() {
        let first = makeDeck(), second = makeDeck()
        first.replayGainNode.globalGain = -6
        #expect(second.replayGainNode.globalGain == 0)
    }
}

// MARK: - shouldProceedWithPrefetch

@Suite("PlayerService.shouldProceedWithPrefetch")
struct ShouldProceedWithPrefetchTests {

    @Test func proceedsOnWifi() {
        #expect(PlayerService.shouldProceedWithPrefetch(isExpensive: false, allowCellular: false) == true)
    }

    @Test func proceedsOnCellularWhenAllowed() {
        #expect(PlayerService.shouldProceedWithPrefetch(isExpensive: true, allowCellular: true) == true)
    }

    @Test func blockedOnCellularWhenNotAllowed() {
        #expect(PlayerService.shouldProceedWithPrefetch(isExpensive: true, allowCellular: false) == false)
    }

    @Test func proceedsWhenNotExpensiveRegardlessOfAllowCellular() {
        // isExpensive=false means we're on Wi-Fi; allowCellular flag is irrelevant
        #expect(PlayerService.shouldProceedWithPrefetch(isExpensive: false, allowCellular: true) == true)
        #expect(PlayerService.shouldProceedWithPrefetch(isExpensive: false, allowCellular: false) == true)
    }
}

// MARK: - isGaplessPair

@Suite("PlayerService.isGaplessPair")
struct IsGaplessPairTests {

    @Test func sameAlbumConsecutiveIsGapless() {
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: "A", currentTrackNumber: 3,
            nextAlbumId: "A", nextTrackNumber: 4
        ) == true)
    }

    @Test func differentAlbumIsNotGapless() {
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: "A", currentTrackNumber: 3,
            nextAlbumId: "B", nextTrackNumber: 4
        ) == false)
    }

    @Test func nonConsecutiveIsNotGapless() {
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: "A", currentTrackNumber: 3,
            nextAlbumId: "A", nextTrackNumber: 5
        ) == false)
    }

    @Test func nilAlbumIdIsNotGapless() {
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: nil, currentTrackNumber: 3,
            nextAlbumId: "A", nextTrackNumber: 4
        ) == false)
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: "A", currentTrackNumber: 3,
            nextAlbumId: nil, nextTrackNumber: 4
        ) == false)
    }

    @Test func nilTrackNumberIsNotGapless() {
        #expect(PlayerService.isGaplessPair(
            currentAlbumId: "A", currentTrackNumber: nil,
            nextAlbumId: "A", nextTrackNumber: 4
        ) == false)
    }
}
