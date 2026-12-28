// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AudioStreaming

#if os(macOS)
import AVFoundation
import OSLog

typealias PlaybackEngine = MacPlaybackEngine

/// macOS playback engine: `AVPlayer` first, AudioStreaming for whatever `AVPlayer` cannot open.
///
/// On macOS an app has no audio session to route. `AVRoutePickerView` only ever moves an `AVPlayer`,
/// so audio rendered by AudioStreaming's `AVAudioEngine` stays on the system output no matter which
/// AirPlay speaker the user ticks. Playing through `AVPlayer` is what makes the picker work.
///
/// It exposes the subset of `AudioPlayer` that `PlayerService` uses, with the same state semantics,
/// so the service does not need to know which backend is playing. iOS keeps using `AudioPlayer`.
///
/// AudioStreaming takes over for a single track when `AVPlayer` fails before producing any sound
/// (Ogg containers, servers without byte-range support). Such a track plays on the system output.
nonisolated final class MacPlaybackEngine: @unchecked Sendable {
    /// The player to hand to `AVRoutePickerView`. One instance for the session, so the chosen route
    /// survives track changes.
    let routingPlayer = AVPlayer()

    private let fallbackPlayer: AudioPlayer

    private struct Storage {
        var state: AudioPlayerState = .ready
        var item: AVPlayerItem?
        var url: URL?
        var headers: [String: String] = [:]
        var usesFallback = false
        var hasPlayed = false
        /// Position asked for but not reached yet. Reported as the progress so the UI does not jump back.
        var seekTarget: Double?
        /// End of the audio track, once known. See `boundToAudioTrack(_:)`.
        var audioEnd: Double?
        var volume: Float = 1
        var replayGain: Float = 0
        var itemObservers: [NSObjectProtocol] = []
        var statusObservation: NSKeyValueObservation?
    }

    /// Never held while calling into `AVPlayer`: its KVO callbacks can fire synchronously.
    private let storage = OSAllocatedUnfairLock(uncheckedState: Storage())
    private var timeControlObservation: NSKeyValueObservation?

    /// Set once, right after init.
    weak var delegate: AudioStreamingDelegate? {
        didSet { fallbackPlayer.delegate = delegate }
    }

    init(configuration: AudioPlayerConfiguration) {
        fallbackPlayer = AudioPlayer(configuration: configuration)
        // The end is handled by `PlayerService`. Pausing there would look like a lost route.
        routingPlayer.actionAtItemEnd = .none
        // Stream the decoded audio from this Mac instead of handing the server URL to the speaker,
        // which may not be able to reach it (VPN, custom headers).
        routingPlayer.allowsExternalPlayback = false
        timeControlObservation = routingPlayer.observe(\.timeControlStatus) { [weak self] _, _ in
            self?.timeControlStatusChanged()
        }
    }

    // MARK: - State

    var state: AudioPlayerState {
        let (usesFallback, state) = storage.withLockUnchecked { ($0.usesFallback, $0.state) }
        return usesFallback ? fallbackPlayer.state : state
    }

    var progress: Double {
        let (usesFallback, seekTarget) = storage.withLockUnchecked { ($0.usesFallback, $0.seekTarget) }
        if usesFallback { return fallbackPlayer.progress }
        if let seekTarget { return seekTarget }
        let seconds = routingPlayer.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    /// Seconds, or 0 while unknown and for live streams.
    var duration: Double {
        let (usesFallback, item, audioEnd) = storage.withLockUnchecked { ($0.usesFallback, $0.item, $0.audioEnd) }
        if usesFallback { return fallbackPlayer.duration }
        if let audioEnd { return audioEnd }
        guard let seconds = item?.duration.seconds, seconds.isFinite else { return 0 }
        return max(0, seconds)
    }

    var isSeekable: Bool {
        let (usesFallback, item) = storage.withLockUnchecked { ($0.usesFallback, $0.item) }
        if usesFallback { return fallbackPlayer.isSeekable }
        return item == nil || duration > 0
    }

    var volume: Float {
        get { storage.withLockUnchecked { $0.volume } }
        set {
            storage.withLockUnchecked { $0.volume = newValue }
            applyVolume()
        }
    }

    /// ReplayGain in dB for `AVPlayer`, which has no gain stage: it scales the volume instead, so a
    /// positive gain is limited to the headroom the volume slider leaves. The fallback player gets
    /// its gain from the EQ node attached through `attach(node:)`.
    var replayGain: Float {
        get { storage.withLockUnchecked { $0.replayGain } }
        set {
            storage.withLockUnchecked { $0.replayGain = newValue }
            applyVolume()
        }
    }

    /// Volume to set on a player without a gain stage. Clamped: `AVPlayer` does not amplify.
    static func effectiveVolume(_ volume: Float, replayGain: Float) -> Float {
        min(1, max(0, volume * pow(10, replayGain / 20)))
    }

    private func applyVolume() {
        let (volume, gain) = storage.withLockUnchecked { ($0.volume, $0.replayGain) }
        routingPlayer.volume = Self.effectiveVolume(volume, replayGain: gain)
        fallbackPlayer.volume = volume
    }

    func attach(node: AVAudioNode) {
        fallbackPlayer.attach(node: node)
    }

    // MARK: - Transport

    func play(url: URL, headers: [String: String]) {
        tearDownItem()

        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL]
        if !headers.isEmpty {
            // No public constant exists for this key.
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        storage.withLockUnchecked {
            $0.item = item
            $0.url = url
            $0.headers = headers
            $0.state = .bufferring
        }
        observe(item)
        applyVolume()
        routingPlayer.replaceCurrentItem(with: item)
        routingPlayer.play()
    }

    func pause() {
        let (usesFallback, shouldPause) = storage.withLockUnchecked { storage -> (Bool, Bool) in
            guard !storage.usesFallback else { return (true, false) }
            guard storage.state == .playing || storage.state == .bufferring else { return (false, false) }
            storage.state = .paused
            return (false, true)
        }
        if usesFallback {
            fallbackPlayer.pause()
        } else if shouldPause {
            routingPlayer.pause()
        }
    }

    func resume() {
        let (usesFallback, shouldResume) = storage.withLockUnchecked { storage -> (Bool, Bool) in
            guard !storage.usesFallback else { return (true, false) }
            guard storage.state == .paused else { return (false, false) }
            storage.state = .bufferring
            return (false, true)
        }
        if usesFallback {
            fallbackPlayer.resume()
        } else if shouldResume {
            routingPlayer.play()
        }
    }

    func stop() {
        tearDownItem()
        storage.withLockUnchecked { $0.state = .stopped }
        routingPlayer.pause()
        routingPlayer.replaceCurrentItem(with: nil)
    }

    func seek(to time: Double) {
        let (usesFallback, item) = storage.withLockUnchecked { storage -> (Bool, AVPlayerItem?) in
            if !storage.usesFallback, storage.item != nil { storage.seekTarget = time }
            return (storage.usesFallback, storage.item)
        }
        if usesFallback {
            fallbackPlayer.seek(to: time)
        } else if let item, item.status == .readyToPlay {
            performSeek(to: time, in: item)
        }
        // Otherwise the item is still loading, and `itemStatusChanged` applies the target.
    }

    private func performSeek(to time: Double, in item: AVPlayerItem) {
        let target = CMTime(seconds: time, preferredTimescale: 1000)
        item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            // An unfinished seek was replaced by a newer one, which owns the target now.
            guard finished else { return }
            self?.storage.withLockUnchecked {
                if $0.item === item { $0.seekTarget = nil }
            }
        }
    }

    // MARK: - Item lifecycle

    private func tearDownItem() {
        let old = storage.withLockUnchecked { storage -> Storage in
            let old = storage
            storage.item = nil
            storage.usesFallback = false
            storage.hasPlayed = false
            storage.seekTarget = nil
            storage.audioEnd = nil
            storage.itemObservers = []
            storage.statusObservation = nil
            return old
        }
        old.statusObservation?.invalidate()
        old.itemObservers.forEach(NotificationCenter.default.removeObserver)
        if old.usesFallback { fallbackPlayer.stop() }
    }

    private func observe(_ item: AVPlayerItem) {
        let center = NotificationCenter.default
        let didEnd = center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil
        ) { [weak self] _ in
            guard let self, self.isCurrent(item), let service = self.delegate?.service else { return }
            Task { await service.handleEndOfTrack() }
        }
        let didFail = center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: nil
        ) { [weak self] _ in
            self?.itemFailed(item)
        }
        let status = item.observe(\.status) { [weak self] item, _ in
            self?.itemStatusChanged(item)
        }
        storage.withLockUnchecked {
            $0.itemObservers = [didEnd, didFail]
            $0.statusObservation = status
        }
    }

    private func isCurrent(_ item: AVPlayerItem) -> Bool {
        storage.withLockUnchecked { $0.item === item }
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard isCurrent(item) else { return }
        switch item.status {
        case .readyToPlay:
            if let target = storage.withLockUnchecked({ $0.seekTarget }) {
                performSeek(to: target, in: item)
            }
            boundToAudioTrack(item)
            // Between two tracks the player can stay in `.playing` without a KVO change.
            timeControlStatusChanged()
        case .failed:
            itemFailed(item)
        default:
            break
        }
    }

    /// Ends playback with the audio. Embedded cover art shows up as a video track that can outlast
    /// the audio, and `AVPlayer` would otherwise wait for it before reporting the end of the track.
    private func boundToAudioTrack(_ item: AVPlayerItem) {
        Task { [weak self] in
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let range = try? await track.load(.timeRange),
                  range.end.seconds.isFinite, range.end.seconds > 0,
                  let self, self.isCurrent(item) else { return }
            item.forwardPlaybackEndTime = range.end
            self.storage.withLockUnchecked {
                if $0.item === item { $0.audioEnd = range.end.seconds }
            }
        }
    }

    private func itemFailed(_ item: AVPlayerItem) {
        let reason = item.error?.localizedDescription ?? "unknown"
        let failed = storage.withLockUnchecked { storage -> Storage? in
            guard storage.item === item else { return nil }
            return storage
        }
        guard let failed, let url = failed.url else { return }

        guard !failed.hasPlayed else {
            Logger.player.error("[ENGINE] AVPlayer failed mid-track: \(reason, privacy: .public)")
            setState(.error)
            return
        }

        Logger.player.warning("[ENGINE] AVPlayer cannot play this source, using AudioStreaming (no AirPlay): \(reason, privacy: .public)")
        tearDownItem()
        storage.withLockUnchecked { $0.usesFallback = true }
        routingPlayer.replaceCurrentItem(with: nil)
        fallbackPlayer.volume = failed.volume
        fallbackPlayer.play(url: url, headers: failed.headers)
        if let target = failed.seekTarget { fallbackPlayer.seek(to: target) }
        if failed.state == .paused { fallbackPlayer.pause() }
    }

    private func timeControlStatusChanged() {
        let status = routingPlayer.timeControlStatus
        let (item, state) = storage.withLockUnchecked { ($0.item, $0.state) }
        guard let item, state == .playing || state == .bufferring else { return }
        switch status {
        case .playing:
            // Until then the status can still be about the previous item.
            guard item.status == .readyToPlay else { return }
            storage.withLockUnchecked { $0.hasPlayed = true }
            setState(.playing)
        case .waitingToPlayAtSpecifiedRate:
            setState(.bufferring)
        case .paused:
            pauseIfRouteWasLost(item)
        @unknown default:
            break
        }
    }

    /// `AVPlayer` pauses by itself when its AirPlay speaker goes away. It also reports a short pause
    /// between two items, so only a pause that lasts is passed on.
    private func pauseIfRouteWasLost(_ item: AVPlayerItem) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.isCurrent(item), self.routingPlayer.timeControlStatus == .paused,
                  self.state == .playing || self.state == .bufferring else { return }
            Logger.player.info("[ENGINE] AVPlayer paused on its own — route lost")
            await self.delegate?.service?.pause()
        }
    }

    private func setState(_ newState: AudioPlayerState) {
        let changed = storage.withLockUnchecked { storage -> Bool in
            guard storage.state != newState else { return false }
            storage.state = newState
            return true
        }
        guard changed, let service = delegate?.service else { return }
        Task { await service.handleAudioStateChanged(newState) }
    }
}
#else
typealias PlaybackEngine = AudioPlayer
#endif
