// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AVFoundation
import AudioStreaming
import os

/// One AudioStreaming player with its own ReplayGain node, so that two overlapping tracks
/// each keep their own gain.
// @unchecked: constant references; AudioPlayer synchronises itself on its internal queues.
nonisolated final class PlaybackDeck: @unchecked Sendable {
    let player: AudioPlayer
    let replayGainNode = AVAudioUnitEQ()

    init(volume: Float, delegate: any AudioPlayerDelegate) {
        player = AudioPlayer(configuration: AudioPlayerConfiguration(
            flushQueueOnSeek: true,
            bufferSizeInSeconds: 20,
            secondsRequiredToStartPlaying: 1,
            gracePeriodAfterSeekInSeconds: 0.5,
            secondsRequiredToStartPlayingAfterBufferUnderrun: 1,
            enableLogs: false
        ))
        player.attach(node: replayGainNode)
        player.volume = volume
        player.delegate = delegate
    }
}

/// The players behind `PlayerService`. Everything plays on `active`. The standby deck exists only once
/// crossfade is on: the next track starts on it, and the two swap roles.
nonisolated final class PlaybackDecks: Sendable {
    private struct Decks: Sendable {
        var active: PlaybackDeck
        var standby: PlaybackDeck?
    }

    private let decks: OSAllocatedUnfairLock<Decks>

    init(active: PlaybackDeck) {
        decks = OSAllocatedUnfairLock(initialState: Decks(active: active))
    }

    var active: PlaybackDeck { decks.withLock { $0.active } }
    var standby: PlaybackDeck? { decks.withLock { $0.standby } }
    var all: [PlaybackDeck] { decks.withLock { [$0.active] + ($0.standby.map { [$0] } ?? []) } }

    func addStandby(_ deck: PlaybackDeck) {
        decks.withLock { $0.standby = deck }
    }

    /// Makes the standby deck the active one. Does nothing without a standby deck.
    func swap() {
        decks.withLock { decks in
            guard let next = decks.standby else { return }
            decks.standby = decks.active
            decks.active = next
        }
    }

    /// Whether an engine callback comes from the deck playing the current track.
    func isActive(_ playerId: ObjectIdentifier) -> Bool {
        ObjectIdentifier(active.player) == playerId
    }
}
