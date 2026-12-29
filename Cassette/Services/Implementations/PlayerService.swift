// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import AudioStreaming
import SwiftSonic
import OSLog

import AVFAudio

nonisolated enum CrossfadePhase: Sendable {
    case fadeOut
    case fadeIn
}

actor PlayerService: PlayerServiceProtocol {
    nonisolated let state: PlayerState

    private let mediaResolver: any MediaResolverProtocol
    private let serverService: any ServerServiceProtocol
    private let sessionService: PlaybackSessionService
    private let artworkImageCache: ArtworkImageCache
    private let libraryService: any LibraryServiceProtocol
    private let audioStreamCache: any AudioStreamCacheProtocol
    private let downloadService: any DownloadServiceProtocol
    private let cacheSettings: CacheSettings
    private let replayGainSettings: ReplayGainSettings
    private let crossfadeSettings: CrossfadeSettings
    private var crossfadeConfig = CrossfadeConfig(duration: 0, disableForGapless: true)
    private var nowPlayingService: (any NowPlayingServiceProtocol)?
    private var widgetSyncService: WidgetSyncService?
    private var replayGainService: ReplayGainService?
    private let toastService: ToastService
    private let statsService: StatsService
    private let listenBrainzService: ListenBrainzService

    /// AudioStreaming players, kept for the session lifetime: one, or two once crossfade is on.
    private let decks: PlaybackDecks
    /// The player of the current track.
    private nonisolated var audioPlayer: AudioPlayer { decks.active.player }
    private let audioDelegate: AudioStreamingDelegate
    private var progressTask: Task<Void, Never>?
    /// Serialises reports so a rapid pause/resume or stop/start transition cannot arrive out of order.
    private var playbackReportTask: Task<Void, Never>?
    /// Pending seek + optional pause applied once the player first reaches `.playing`.
    /// Used for session restoration and end-of-queue rewind.
    private var pendingRestoreInfo: (seekTime: Double, pause: Bool)?
    /// Source of the currently playing track; kept for repeat-one replay.
    private var currentSource: MediaSource?
    /// Seconds into the track at which the running transcoded stream starts. 0 for any other source.
    private var streamStartOffset: Double = 0
    /// Where to restart a transcoded stream on resume: set by a seek, or by a failure, while paused.
    private var pendingStreamPosition: Double?
    private var streamReconnectTask: Task<Void, Never>?
    private var streamReconnectAttempts = 0
    private var lastStreamReconnectPosition: Double = 0
    /// The queue Smart Shuffle replaced, kept so leaving the mode can put it back.
    /// Actor-private like `originalQueueOrder`: a snapshot of `@Observable` state does not belong
    /// inside that state, where writing it back would feed observation into itself.
    private var smartShuffleSnapshot: SmartShuffleSnapshot?
    private var liveStreamStallTask: Task<Void, Never>?
    private let streamStallTiming: StreamStallTiming
    private var streamStallTask: Task<Void, Never>?
    /// Bumped whenever the watchdog stops (pause, stop, a new track), so a stream failure that was
    /// being handled across an await sees that a user command took over meanwhile.
    private var streamWatchGeneration = 0
    /// Set when a stream failure stopped the engine: a late second failure report is ignored,
    /// and the next resume() starts the track again.
    private var restartAfterStreamFailure = false
    /// Set when the engine failed while the device was offline: `handleNetworkRestored()` resumes the
    /// track. Any user command clears it, through `stopStreamStallWatchdog()`.
    private var resumesWhenNetworkReturns = false

    private var audioSessionConfigured: Bool
    #if os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    /// Stored so pause()/stop() can cancel it before calling setActive(false),
    /// preventing a stale retry from reactivating the session after the user stops.
    private var sessionActivationRetryTask: Task<Void, Never>?
    /// True when the current interruption began because the output route was disconnected
    /// (AirPods in case). Per Apple guidance, never auto-resume after such an interruption
    /// — resuming would route playback to the built-in speaker.
    private var interruptionWasRouteDisconnect = false
    /// Diagnostics only (AudioSessionLog): observers that log and never react, and whether a `.began` is still
    /// waiting for its `.ended`. Nothing reads either to decide playback behavior.
    private var diagnosticObservers: [NSObjectProtocol] = []
    private var diagnosticInterruptionOpen = false
    #endif

    private var isHandlingEndOfTrack = false
    /// True when playback stopped cleanly at the END of the queue (repeat off). `resume()` reads this to restart
    /// from track 0 instead of replaying the last track (which would hit EOF and re-stop — the mini-loop).
    /// Cleared by any real playback start (`play`).
    private var stoppedAtEndOfQueue = false
    /// True during the URL-resolution phase of session restore (prepareCurrentTrackForRestoration).
    /// Blocks handleEndOfTrack() and handleNetworkRestored() during that window.
    private var isRestoringSession = false
    /// Stored handle for the 150 ms deferred-pause task during session restore.
    /// Cancelled by resume() if the user taps play before the pause fires.
    private var restorePauseTask: Task<Void, Never>?
    /// True while the player is muted for the restore seek window (150 ms).
    /// Ensures volume is restored whether the pause fires or the user taps play first.
    private var isMutedForRestore = false
    /// Last saved volume from UserDefaults, defaulting to 0.7 when the key was never written.
    /// setVolume() never persists 0, so a missing key and an intentional-0 are indistinguishable
    /// here — using 0.7 as the initial default is correct.
    nonisolated static func persistedVolume() -> Float {
        guard UserDefaults.standard.object(forKey: "cassette.lastVolume") != nil else { return 0.7 }
        return Float(UserDefaults.standard.double(forKey: "cassette.lastVolume"))
    }
    nonisolated var restoredVolume: Float { Self.persistedVolume() }
    private var positionSaveTask: Task<Void, Never>?
    private var lastServerQueueSaveAt = Date.distantPast
    private var isCheckingRemoteContinuation = false
    /// Task reserved for the playing-now notification. Cancelled on track change.
    private var playingNowTask: Task<Void, Never>?
    private var detector = ScrobbleThresholdDetector()
    /// Task scheduled to download and cache the current track at +30s of playback.
    /// Cancelled when track changes via cancelPendingCacheDownload().
    private var cacheDownloadTask: Task<Void, Never>?
    private let cacheSession: URLSession
    /// Task that prefetches the next queued track into cache ahead of the crossfade window.
    /// Cancelled on every track transition via cancelPendingPrefetch().
    private var prefetchTask: Task<Void, Never>?
    private var prefetchScheduled = false
    private let prefetchSession: URLSession
    /// Waits for the crossfade window, then starts the next track over the end of the current one.
    /// Stays set once it has run, so that a crossfade that could not start is not tried again on every tick.
    private var crossfadeTask: Task<Void, Never>?
    /// Set while the previous track still sounds under the current one.
    private var overlap: CrossfadeOverlap?
    // Saved before a shuffle activation; nil when shuffle is off.
    private var originalQueueOrder: [DisplayableSong]?
    /// Single-slot guard preventing concurrent auto-extend fetches.
    private var autoExtendFetchTask: Task<Void, Never>?
    /// True while an Instant Mix is still assembling its tracks behind the already-playing seed.
    /// While set, auto-extend is suppressed: the seed plays as a one-track queue, and without this an
    /// already-enabled endless mode would see "0 remaining" and immediately backfill 50 generic
    /// library tracks — racing the mix, duplicating the queue, and jumping ahead of the real similar
    /// songs. Cleared the moment the mix lands (or its build fails / is abandoned).
    private var isBuildingInstantMix = false
    private nonisolated static let autoExtendUserDefaultsKey = "cassette.player.autoExtendEnabled"

    /// Wall-clock time when the current track first started (used as event timestamp). Nil before first track.
    private var trackPlayStartDate: Date?
    /// Seconds of actual (non-paused) playback accumulated for the current track.
    private var accumulatedPlayedSeconds: TimeInterval = 0
    /// Wall-clock start of the current play segment; nil when paused or stopped.
    private var currentPlaySegmentStart: Date?
    /// Set to true by handleEndOfTrack before a natural completion transition; reset after recording.
    private var wasTrackCompletedNaturally: Bool = false

    init(
        state: PlayerState,
        mediaResolver: any MediaResolverProtocol,
        serverService: any ServerServiceProtocol,
        sessionService: PlaybackSessionService,
        artworkImageCache: ArtworkImageCache,
        libraryService: any LibraryServiceProtocol,
        audioStreamCache: any AudioStreamCacheProtocol,
        downloadService: any DownloadServiceProtocol,
        cacheSettings: CacheSettings,
        replayGainSettings: ReplayGainSettings,
        crossfadeSettings: CrossfadeSettings,
        toastService: ToastService,
        statsService: StatsService,
        listenBrainzService: ListenBrainzService,
        streamStallTiming: StreamStallTiming = StreamStallTiming()
    ) {
        self.state = state
        self.streamStallTiming = streamStallTiming
        self.mediaResolver = mediaResolver
        self.serverService = serverService
        self.sessionService = sessionService
        self.artworkImageCache = artworkImageCache
        self.libraryService = libraryService
        self.audioStreamCache = audioStreamCache
        self.downloadService = downloadService
        self.cacheSettings = cacheSettings
        self.replayGainSettings = replayGainSettings
        self.crossfadeSettings = crossfadeSettings
        self.toastService = toastService
        self.statsService = statsService
        self.listenBrainzService = listenBrainzService
        let cacheConfig = URLSessionConfiguration.default
        cacheConfig.timeoutIntervalForRequest = 30
        cacheConfig.timeoutIntervalForResource = 30
        self.cacheSession = URLSession(configuration: cacheConfig)

        let prefetchConfig = URLSessionConfiguration.default
        prefetchConfig.timeoutIntervalForRequest = 30
        prefetchConfig.timeoutIntervalForResource = 300
        prefetchConfig.networkServiceType = .background
        self.prefetchSession = URLSession(configuration: prefetchConfig)

        // Post the audio category here rather than on first play: taking it out of the
        // playback path is what stops a failure from being retried on every track transition.
        // Activation stays in `configureAudioSessionIfNeeded` — see `postPlaybackCategory`.
        //
        // Assigned exactly once, and the property declares no default so that this counts as
        // initialisation. An actor's initializer is nonisolated, so assigning an isolated
        // property again once `self` is fully formed is an error in the Swift 6 language mode.
        #if os(iOS)
        audioSessionConfigured = Self.postPlaybackCategory()
        #else
        audioSessionConfigured = false
        #endif

        let delegate = AudioStreamingDelegate()
        // A freshly created player defaults to full volume; seed it with the saved level so the very
        // first track after a cold launch honours a low volume slider instead of blasting at 1.0.
        self.decks = PlaybackDecks(active: PlaybackDeck(volume: Self.persistedVolume(), delegate: delegate))
        self.audioDelegate = delegate
        // Wire delegate after all stored properties are initialised.
        delegate.service = self
    }

    /// Call from AppContainer after both PlayerService and NowPlayingService are created.
    func setNowPlayingService(_ service: any NowPlayingServiceProtocol) {
        nowPlayingService = service
    }

    func setWidgetSyncService(_ service: WidgetSyncService) {
        widgetSyncService = service
    }

    func setReplayGainService(_ service: ReplayGainService) async {
        replayGainService = service
    }

    // MARK: - Play

    func play(tracks: [DisplayableSong], startIndex: Int) async throws {
        try await play(tracks: tracks, startIndex: startIndex, markShuffled: false)
    }

    /// Plays `tracks` shuffled and marks the session shuffled in one step, so the queue toggle
    /// reflects ON immediately. The original (unshuffled) order is recorded in `originalQueueOrder`
    /// (so the toggle can restore it) only AFTER `play` commits the new queue — a failed start
    /// (e.g. server unavailable, which throws before any mutation) must leave the existing
    /// session's shuffle state untouched, and `originalQueueOrder` is only ever consistent with the
    /// live queue once playback has actually taken it.
    func playShuffled(tracks: [DisplayableSong]) async throws {
        guard !tracks.isEmpty else { return }
        try await play(tracks: tracks.shuffled(), startIndex: 0, markShuffled: true)
        originalQueueOrder = tracks
    }

    private func play(tracks: [DisplayableSong], startIndex: Int, markShuffled: Bool) async throws {
        guard tracks.indices.contains(startIndex) else { return }
        // A crossfade about to start must not swap players while this track is being resolved.
        crossfadeTask?.cancel()

        // Resolve the target server BEFORE mutating any queue/shuffle state, so an early failure
        // leaves the current session fully intact (no half-applied shuffle/smart-shuffle flags).
        guard let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else {
            await MainActor.run { state.playbackState = .error(.serverNotConfigured) }
            throw CassetteError.serverNotConfigured
        }

        stoppedAtEndOfQueue = false

        // Reset shuffle only when starting a genuinely new queue, not on internal skips
        // (skipToNext/skipToPrevious pass state.queue unchanged, so IDs match). markShuffled makes
        // this the shuffle entry point: the new queue is already shuffled, so adopt isShuffled=true
        // in the same MainActor block as the reset (playShuffled records the original order after).
        let currentQueueIds = await MainActor.run { state.queue.map(\.id) }
        if tracks.map(\.id) != currentQueueIds {
            originalQueueOrder = nil
            await MainActor.run {
                state.isShuffled = markShuffled
                state.originalQueueEndIndex = nil
                if state.isSmartShuffleActive {
                    state.isSmartShuffleActive = false
                    Logger.player.debug("Ending Smart Shuffle session — starting new explicit queue")
                }
            }
        }

        await MainActor.run {
            if state.currentRadio != nil {
                Logger.player.debug("Ending live stream session — switching to queue playback")
            }
            state.queue = tracks
            state.currentIndex = startIndex
            state.currentRadio = nil
            state.playbackState = .loading
        }

        let song = tracks[startIndex]
        let source: MediaSource
        do {
            source = try await mediaResolver.resolve(songId: song.id, serverId: serverId)
        } catch let e as CassetteError {
            await reportPlaybackError(e)
            throw e
        } catch {
            await MainActor.run { state.playbackState = .idle }
            throw error
        }

        await startPlayback(song: song, source: source, serverId: serverId)
    }

    private func startPlayback(song: DisplayableSong, source: MediaSource, serverId: UUID) async {
        // Record the previous track before transitioning (state.currentTrack still holds it here).
        await recordCurrentTrackPlayback(trigger: wasTrackCompletedNaturally ? "track_completed" : "user_skipped")
        wasTrackCompletedNaturally = false
        resetTrackAccumulator(isPlaying: true)

        // Cancel any pending +30s scrobble, cache download, and prefetch from the previous track.
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        endCrossfade()

        let config = await MainActor.run { replayGainSettings.config }
        await replayGainService?.apply(track: song, config: config, to: decks.active)

        await announcePlayingNow(song: song, source: source, serverId: serverId)

        Logger.player.info("[TRANSITION] advancing to '\(song.title, privacy: .public)' (id=\(song.id, privacy: .public)) — starting AudioStreaming")

        stopProgressTimer()
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        let startingPosition = pendingRestoreInfo?.seekTime ?? 0
        currentSource = source
        restartAfterStreamFailure = false
        pendingRestoreInfo = nil
        // Starting a new track can interrupt a muted parking play (end-of-queue rewind)
        // without going through resume()/stop() — cancel the deferred pause and unmute,
        // otherwise the new track would start silent or get paused 150 ms in.
        restorePauseTask?.cancel()
        restorePauseTask = nil
        if isMutedForRestore {
            audioPlayer.volume = restoredVolume
            isMutedForRestore = false
        }

        #if os(iOS)
        configureAudioSessionIfNeeded()
        #endif

        // Reassert the saved volume right before play() — the one reliably-effective moment. Without
        // it, a cold-launched player (default 1.0) plays the first track loud, ignoring a low slider.
        audioPlayer.volume = restoredVolume
        enqueuePlaybackReport(.starting, track: song, position: startingPosition)
        streamReconnectAttempts = 0
        lastStreamReconnectPosition = 0
        startEngine(source)

        let duration = song.duration
        await MainActor.run {
            state.currentTrack = song
            state.duration = duration
            state.position = 0
            state.playbackState = .playing
            state.isPlaybackAvailable = true
        }

        enqueuePlaybackReport(.playing, track: song, position: startingPosition)

        startProgressTimer()
        startStreamStallWatchdog()

        startPositionSaveTimer()
        await publishTrackStart(song: song)
    }

    /// Tells the server and ListenBrainz what plays now, and schedules the +30s cache download.
    private func announcePlayingNow(song: DisplayableSong, source: MediaSource, serverId: UUID) async {
        let songId = song.id
        Task { [libraryService] in
            await libraryService.scrobble(songId: songId, submission: false)
        }
        playingNowTask = Task { [listenBrainzService, weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            let stillActive = await MainActor.run { self.state.playbackState == .playing && self.state.currentTrack?.id == song.id }
            guard stillActive else { return }
            await listenBrainzService.notifyTrackStarted(song: song)
        }
        // Schedule cache download for stream sources only. Same +30s threshold as scrobble.
        // Phase 3: reads cacheSettings for format and cellular policy.
        if case .stream(let streamURL, let customHeaders) = source {
            // Capture settings at task-creation time — in-flight tasks use values from when they were scheduled.
            let (allowCellular, cacheFormat) = await MainActor.run {
                (cacheSettings.cacheOverCellular, cacheSettings.cacheFormat)
            }

            let cacheStreamURL: URL?
            if cacheFormat == .matchStream {
                cacheStreamURL = streamURL
            } else {
                cacheStreamURL = (try? await serverService.makeSwiftSonicClient())?.streamURL(
                    id: songId,
                    maxBitRate: cacheFormat.subsonicMaxBitRate,
                    format: cacheFormat.subsonicFormat
                )
            }

            if let cacheStreamURL {
                cacheDownloadTask = Task { [audioStreamCache, downloadService, serverService, cacheSession, weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    if await audioStreamCache.cachedURL(forSongId: songId, serverId: serverId) != nil { return }
                    if await downloadService.isDownloaded(songId: songId, serverId: serverId) { return }
                    let isExpensive = await MainActor.run { serverService.state.isExpensive }
                    if isExpensive && !allowCellular {
                        Logger.player.debug("Cache skipped — cellular for '\(songId, privacy: .public)'")
                        return
                    }
                    do {
                        // TODO(crossfade-followup): cacheSession 30s resource timeout caps large-file caching on slow links
                        try await self?.downloadAndCache(
                            songId: songId,
                            serverId: serverId,
                            streamURL: cacheStreamURL,
                            customHeaders: customHeaders,
                            using: cacheSession
                        )
                    } catch {
                        Logger.player.debug("Cache download failed for '\(songId, privacy: .public)': \(error, privacy: .public)")
                    }
                }
            } else {
                Logger.player.debug("Cache: no URL for '\(songId, privacy: .public)' in \(cacheFormat.rawValue) — skipping")
            }
        }
    }

    /// Shows the track that just started on the lock screen and widgets, and saves the session.
    private func publishTrackStart(song: DisplayableSong) async {
        let artworkURL = await resolveArtworkURL(for: song)
        Logger.player.debug("[TRANSITION] attempting credentials fetch for NowPlaying headers")
        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeCredentials().customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        // A pause can arrive while the artwork address and headers are fetched.
        let isPlaying = await MainActor.run { state.playbackState == .playing }
        let snapshot = NowPlayingSnapshot(
            title: song.title,
            artist: song.artist,
            album: song.albumName,
            duration: song.duration,
            position: 0,
            playbackRate: isPlaying ? 1.0 : 0.0,
            artworkURL: artworkURL,
            artworkHeaders: artworkHeaders,
            coverArtId: song.coverArtId,
            isLiveStream: false,
            radioStationName: nil,
            songId: song.id
        )
        await nowPlayingService?.update(with: snapshot)
        await saveSession()
        preloadNextTrackArtwork()
        await evaluateAutoExtend()
        if let ws = widgetSyncService {
            Task { await ws.onTrackStarted(song) }
        }
        if let ws = widgetSyncService {
            Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: isPlaying, currentSong: song) }
        }
    }

    // MARK: - Live Stream

    func playRadio(_ station: InternetRadioStation) async throws {
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        endCrossfade()
        let source = try await mediaResolver.resolveRadio(station)

        let codecResult = await checkCodecSupport(url: source.url, headers: source.customHeaders)
        if case .unsupported(let contentType) = codecResult {
            Logger.player.warning("[RADIO-CODEC] rejected stream, content-type=\(contentType, privacy: .public)")
            await MainActor.run {
                toastService.show(
                    "This radio uses an unsupported audio format. Cassette can play MP3 and AAC live streams currently.",
                    style: .error,
                    duration: 5.0
                )
            }
            return
        }

        stopProgressTimer()
        stopStreamStallWatchdog()
        // Again: one may have been scheduled while the stream was being checked.
        endCrossfade()
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        currentSource = source
        restartAfterStreamFailure = false
        pendingRestoreInfo = nil
        // Same recovery as startPlayback(): a radio start can interrupt a muted
        // parking play — cancel the deferred pause and unmute before playing.
        restorePauseTask?.cancel()
        restorePauseTask = nil
        if isMutedForRestore {
            audioPlayer.volume = restoredVolume
            isMutedForRestore = false
        }

        #if os(iOS)
        configureAudioSessionIfNeeded()
        #endif

        await MainActor.run {
            state.currentTrack = nil
            state.currentRadio = station
            state.isSmartShuffleActive = false
            state.originalQueueEndIndex = nil
            state.playbackState = .loading
            state.position = 0
            state.duration = 0
        }

        startEngine(source)

        await MainActor.run {
            state.playbackState = .playing
            state.isPlaybackAvailable = true
        }

        startProgressTimer()
        startLiveStreamStallMonitor(stationName: station.name)

        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeCredentials().customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        await nowPlayingService?.update(with: NowPlayingSnapshot(
            title: station.name,
            artist: "Live Radio",
            album: nil,
            duration: 0,
            position: 0,
            playbackRate: 1.0,
            artworkURL: nil,
            artworkHeaders: artworkHeaders,
            coverArtId: station.coverArt,
            isLiveStream: true,
            radioStationName: station.name,
            songId: nil
        ))

        startPositionSaveTimer()
        Logger.player.info("Started live stream radio '\(station.name, privacy: .public)'")
    }

    // MARK: - Live Stream Codec Check & Failsafe

    private nonisolated enum LiveStreamCodecResult {
        case supported
        case unsupported(contentType: String)
        case ambiguous
    }

    private func checkCodecSupport(url: URL, headers: [String: String]) async -> LiveStreamCodecResult {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringCacheData, timeoutInterval: 2.0)
        request.httpMethod = "HEAD"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse else {
            Logger.player.debug("[RADIO-CODEC] HEAD request failed or timed out — letting player try")
            return .ambiguous
        }
        let rawType = (httpResponse.allHeaderFields["Content-Type"] as? String ?? "").lowercased()
        let contentType = rawType.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""

        let whitelist: Set<String> = ["audio/mpeg", "audio/mp4", "audio/aac", "audio/x-aac", "audio/aacp"]
        let blacklist: Set<String> = ["audio/flac", "audio/x-flac", "audio/opus", "audio/ogg", "audio/vorbis"]

        if whitelist.contains(contentType) {
            Logger.player.debug("[RADIO-CODEC] content-type=\(contentType, privacy: .public) → supported")
            return .supported
        }
        if blacklist.contains(contentType) {
            return .unsupported(contentType: contentType)
        }
        Logger.player.debug("[RADIO-CODEC] content-type=\(contentType.isEmpty ? "(empty)" : contentType, privacy: .public) → ambiguous, letting player try")
        return .ambiguous
    }

    private func startLiveStreamStallMonitor(stationName: String) {
        liveStreamStallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            let (isStillLive, position) = await MainActor.run { (self.state.isLiveStream, self.state.position) }
            guard isStillLive, position < 1.0 else { return }
            await self.handleLiveStreamFailure(stationName: stationName, error: nil)
        }
    }

    private func handleLiveStreamFailure(stationName: String, error: Error?) async {
        let isStillLive = await MainActor.run { state.isLiveStream }
        guard isStillLive else { return }

        Logger.player.error("[RADIO-FAILSAFE] live stream '\(stationName, privacy: .public)' failed: \(error?.localizedDescription ?? "stall timeout", privacy: .public)")

        stopProgressTimer()
        audioPlayer.stop()

        await MainActor.run {
            state.currentRadio = nil
            state.playbackState = .idle
            toastService.show(
                "Stream unavailable. The radio may be down or use an unsupported format.",
                style: .error,
                duration: 5.0
            )
        }
    }

    // MARK: - Stream Stall

    /// How long a playing stream may stand still. Injected so tests never wait on the real clock.
    nonisolated struct StreamStallTiming: Equatable, Sendable {
        /// A started stream that stops moving counts as failed after this long.
        var timeout: Duration = .seconds(15)
        /// A stream that has not started yet. A non-faststart m4a needs several range requests
        /// before its first sample, 6 to over 11 s on Wi-Fi.
        var startTimeout: Duration = .seconds(30)
        /// A stream that has not started is opened again once after this long.
        var restartAfter: Duration = .seconds(12)
        /// Back online, a stream that still does not move after this long gets a new connection:
        /// the old one can hang until its request times out.
        var reconnectAfter: Duration = .seconds(5)
        /// How often the watchdog samples the engine.
        var interval: Duration = .seconds(1)
    }

    nonisolated struct StreamStallWatch: Equatable, Sendable {
        var lastProgress: TimeInterval?
        var stalledFor: Duration = .zero
        /// The stream ran dry while offline and has not moved since.
        var waitsForNetwork = false
    }

    nonisolated enum StreamStallStep: Equatable, Sendable {
        case wait
        /// AudioStreaming drops a failed first request without retrying or reporting it.
        case restartSource
        /// Back online after running dry, and still not moving.
        case reconnect
        case failOffline
        case failUnreachable
    }

    /// AudioStreaming retries an unreachable server forever without reporting it, so a playing stream
    /// that does not move counts as failed: at once when the device is offline, else after `timing.timeout`
    /// (`timing.startTimeout` before its first sample). Offline is reported once, and the time spent
    /// offline does not count against the server.
    nonisolated static func streamStallTick(
        _ watch: StreamStallWatch,
        progress: TimeInterval,
        isPlaying: Bool,
        isOnline: Bool,
        elapsed: Duration,
        timing: StreamStallTiming
    ) -> (watch: StreamStallWatch, step: StreamStallStep) {
        guard isPlaying, let last = watch.lastProgress, abs(progress - last) < 0.05 else {
            return (StreamStallWatch(lastProgress: progress), .wait)
        }
        if !isOnline {
            let waiting = StreamStallWatch(lastProgress: last, waitsForNetwork: true)
            return (waiting, watch.waitsForNetwork ? .wait : .failOffline)
        }
        let before = watch.stalledFor
        let stalledFor = before + elapsed
        let next = StreamStallWatch(lastProgress: last, stalledFor: stalledFor, waitsForNetwork: watch.waitsForNetwork)
        let neverStarted = progress < 0.05
        if stalledFor >= (neverStarted ? timing.startTimeout : timing.timeout) { return (next, .failUnreachable) }
        if neverStarted, before < timing.restartAfter, stalledFor >= timing.restartAfter {
            return (next, .restartSource)
        }
        if !neverStarted, watch.waitsForNetwork, before < timing.reconnectAfter, stalledFor >= timing.reconnectAfter {
            return (next, .reconnect)
        }
        return (next, .wait)
    }

    nonisolated enum StreamFailureAction: Equatable, Sendable {
        case ignore
        /// The stream moved again (a seek, or data arrived) while the failure was handled: watch it afresh.
        case watchAgain
        case playLocal
        /// Offline with an engine that still runs: AudioStreaming continues once data arrives. Stopping
        /// it would also let iOS suspend the app in the background, and nothing would resume playback.
        case waitForNetwork
        case stop
    }

    nonisolated static func streamFailureAction(
        source: MediaSource?,
        alreadyStopped: Bool,
        playbackState: PlaybackState,
        interrupted: Bool,
        progressMoved: Bool,
        localCopy: MediaSource?,
        isOnline: Bool = true,
        engineState: AudioPlayerState = .bufferring
    ) -> StreamFailureAction {
        guard case .stream = source, !alreadyStopped else { return .ignore }
        // A pause or stop, before or while the failure was handled, is the user's: start no audio, show no error.
        if interrupted || playbackState == .paused || playbackState == .idle { return .ignore }
        if progressMoved { return .watchAgain }
        switch localCopy {
        case .downloaded?, .cached?: return .playLocal
        default: break
        }
        switch engineState {
        case .running, .playing, .bufferring: return isOnline ? .stop : .waitForNetwork
        default: return .stop
        }
    }

    /// Whether resume() has to start the current source again: the engine has nothing to resume
    /// once it was stopped or failed, and `audioPlayer.resume()` would stay silent.
    nonisolated static func resumeRestartsSource(engineState: AudioPlayerState, source: MediaSource?) -> Bool {
        guard let source, !source.isLiveStream else { return false }
        switch engineState {
        case .ready, .stopped, .error: return true
        default: return false
        }
    }

    private func startStreamStallWatchdog() {
        stopStreamStallWatchdog()
        guard case .stream = currentSource else { return }
        let timing = streamStallTiming
        streamStallTask = Task { [weak self] in
            var watch = StreamStallWatch()
            var lastTick = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: timing.interval)
                guard !Task.isCancelled, let self else { return }
                let (isPlaying, isOnline) = await self.streamStallSample()
                let now = ContinuousClock.now
                let tick = Self.streamStallTick(
                    watch,
                    progress: self.audioPlayer.progress,
                    isPlaying: isPlaying,
                    isOnline: isOnline,
                    elapsed: now - lastTick,
                    timing: timing
                )
                lastTick = now
                watch = tick.watch
                switch tick.step {
                case .wait:
                    continue
                case .restartSource:
                    await self.restartStalledStream()
                case .reconnect:
                    await self.reconnectStalledStream()
                case .failOffline:
                    guard await self.handleStreamFailure(reason: "offline") == .waitForNetwork else { return }
                case .failUnreachable:
                    await self.handleStreamFailure(reason: "no progress")
                    return
                }
            }
        }
    }

    private func streamStallSample() async -> (isPlaying: Bool, isOnline: Bool) {
        await MainActor.run { (state.playbackState == .playing, serverService.state.isOnline) }
    }

    private func stopStreamStallWatchdog() {
        streamStallTask?.cancel()
        streamStallTask = nil
        streamWatchGeneration &+= 1
        resumesWhenNetworkReturns = false
    }

    /// Opens the current stream again; a pending start position is applied once it plays.
    /// No await before play(): a pause or stop that got the actor first has cleared `streamStallTask`
    /// (and cancelled the watchdog calling this), so the check below is final.
    private func restartStalledStream() async {
        guard !Task.isCancelled, streamStallTask != nil else { return }
        guard case .stream = currentSource, let source = currentSource, audioPlayer.progress < 0.05 else { return }
        Logger.player.notice("[STALL] stream has not started — opening it again")
        startEngine(source)
    }

    /// Requests the rest of the current stream over a new connection. Same rule as `restartStalledStream()`:
    /// no await before the seek.
    private func reconnectStalledStream() {
        guard !Task.isCancelled, streamStallTask != nil else { return }
        guard case .stream = currentSource, audioPlayer.isSeekable else { return }
        Logger.player.notice("[STALL] back online but the stream does not move — opening a new connection")
        audioPlayer.seek(to: audioPlayer.progress)
    }

    /// Continues the current track from its download or cache file, waits for the network when offline,
    /// or stops it with a visible error.
    @discardableResult
    private func handleStreamFailure(reason: String) async -> StreamFailureAction {
        guard case .stream(let streamURL, _) = currentSource, !restartAfterStreamFailure else { return .ignore }
        let generation = streamWatchGeneration
        let progressBefore = audioPlayer.progress
        let (track, serverId, position, isOnline, playbackState) = await MainActor.run {
            (state.currentTrack, serverService.state.activeServer?.id, state.position, serverService.state.isOnline, state.playbackState)
        }
        guard let track, let serverId else { return .ignore }
        let localCopy = try? await mediaResolver.resolve(songId: track.id, serverId: serverId)
        // No await from here to the effects below: a skip, pause, stop or second failure report that
        // ran during the awaits above owns the engine now.
        guard case .stream(let currentURL, _) = currentSource, currentURL == streamURL else { return .ignore }
        let action = Self.streamFailureAction(
            source: currentSource,
            alreadyStopped: restartAfterStreamFailure,
            playbackState: playbackState,
            interrupted: generation != streamWatchGeneration,
            progressMoved: abs(audioPlayer.progress - progressBefore) >= 0.05,
            localCopy: localCopy,
            isOnline: isOnline,
            engineState: audioPlayer.state
        )
        switch action {
        case .ignore:
            break
        case .watchAgain:
            Logger.player.notice("[STALL] stream of '\(track.id, privacy: .public)' moved again while its failure was handled — watching it again")
            startStreamStallWatchdog()
        case .playLocal:
            guard let localCopy else { break }
            Logger.player.notice("[STALL] stream of '\(track.id, privacy: .public)' failed (\(reason, privacy: .public)) — continuing from local copy at \(position, format: .fixed(precision: 1))s")
            currentSource = localCopy
            stopStreamStallWatchdog()
            pendingRestoreInfo = (seekTime: position, pause: false)
            startEngine(localCopy)
            // A network error put the engine, and with it playbackState, into .error first.
            await MainActor.run { state.playbackState = .playing }
        case .waitForNetwork:
            Logger.player.notice("[STALL] stream of '\(track.id, privacy: .public)' ran dry offline — waiting for the network")
            let message = UserFacingError.from(CassetteError.offlineUnavailable(songId: track.id)).displayMessage
            await MainActor.run { toastService.show(message, style: .error, duration: 5.0) }
        case .stop:
            Logger.player.error("[STALL] stream of '\(track.id, privacy: .public)' failed (\(reason, privacy: .public)) — stopping")
            restartAfterStreamFailure = true
            stopStreamStallWatchdog()
            resumesWhenNetworkReturns = !isOnline
            stopProgressTimer()
            finalizePlaySegment()
            audioPlayer.stop()
            await reportPlaybackError(isOnline ? .serverUnreachable : .offlineUnavailable(songId: track.id))
            await pushPositionSnapshot(rate: 0.0)
            await saveSession()
            if let ws = widgetSyncService {
                Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: false, currentSong: track) }
            }
        }
        return action
    }

    // MARK: - Playback Errors

    /// Sets the error state and tells the user; callers of play() only log.
    private func reportPlaybackError(_ error: CassetteError) async {
        await MainActor.run {
            state.playbackState = .error(error)
            toastService.show(UserFacingError.from(error).displayMessage, style: .error, duration: 5.0)
        }
    }

    // MARK: - Smart Shuffle

    /// Everything needed to put playback back exactly where it was before Smart Shuffle replaced
    /// the queue. `originalQueueOrder` and `originalQueueEndIndex` travel with it because
    /// `play(tracks:)` clears both on the way in, and a restored queue that had a regular shuffle
    /// applied must still be able to un-shuffle itself afterwards.
    /// `nonisolated` + `Sendable` stated rather than inferred: it is built inside `MainActor.run`
    /// and stored on the actor, so it crosses an isolation boundary, and this module defaults to
    /// MainActor isolation — the same inference that produced errors on Xcode 26.6 and not on 27.
    private nonisolated struct SmartShuffleSnapshot: Sendable {
        let queue: [DisplayableSong]
        let currentIndex: Int
        let currentTrack: DisplayableSong?
        let position: TimeInterval
        let wasPlaying: Bool
        let isShuffled: Bool
        let originalQueueOrder: [DisplayableSong]?
        let originalQueueEndIndex: Int?
    }

    func playSmartShuffle() async throws {
        let tracks = try await libraryService.smartShuffleQueue(targetSize: 50)
        guard !tracks.isEmpty else {
            Logger.player.info("Smart shuffle returned empty — library too small or no downloads offline")
            throw CassetteError.smartShuffleEmpty
        }

        // Capture what is playing BEFORE play(tracks:) overwrites the queue, so leaving the mode
        // can restore it. A radio is deliberately not captured: playRadio leaves a stale queue
        // behind with no current track, so a snapshot taken over one would restore a phantom
        // queue rather than the station. Leaving the mode from a radio just leaves the mode.
        // `originalQueueOrder` is actor state, so it is read here rather than inside the hop.
        let queueOrderBeforeSmartShuffle = originalQueueOrder
        smartShuffleSnapshot = await MainActor.run {
            guard state.currentRadio == nil, !state.queue.isEmpty else { return nil }
            return SmartShuffleSnapshot(
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTrack: state.currentTrack,
                position: state.position,
                wasPlaying: state.playbackState == .playing,
                isShuffled: state.isShuffled,
                originalQueueOrder: queueOrderBeforeSmartShuffle,
                originalQueueEndIndex: state.originalQueueEndIndex
            )
        }

        // play(tracks:) resets isSmartShuffleActive via the new-queue check, so set the flag after.
        try await play(tracks: tracks, startIndex: 0)
        await MainActor.run { state.isSmartShuffleActive = true }

        Logger.player.info("Started Smart Shuffle session with \(tracks.count) tracks (snapshot: \(self.smartShuffleSnapshot != nil, privacy: .public))")
    }

    /// Enters Smart Shuffle, or leaves it and puts the previous queue back.
    ///
    /// One method behind all three entry points so the mode has a single way in and out: before
    /// this, `playSmartShuffle` was one-way and nothing anywhere cleared `isSmartShuffleActive`,
    /// which left the sparkles badge stuck until the user started something else from the library.
    func toggleSmartShuffle() async throws {
        if await MainActor.run(body: { state.isSmartShuffleActive }) {
            await exitSmartShuffle()
        } else {
            try await playSmartShuffle()
        }
    }

    /// Leaves Smart Shuffle, restoring the queue, track and position captured on the way in.
    ///
    /// Restoring re-resolves and restarts the audio, so the exit is audible. That is inherent —
    /// the current track is being replaced — and acceptable for an explicit undo.
    private func exitSmartShuffle() async {
        // (C) An auto-extend fetch in flight would append smart-similar tracks and a boundary
        // belonging to the queue being torn down, straight into the restored one.
        autoExtendFetchTask?.cancel()
        autoExtendFetchTask = nil

        guard let snapshot = smartShuffleSnapshot else {
            // Entered from a radio or from nothing playing: there is no queue to go back to, so
            // just leave the mode and let whatever is playing carry on.
            await MainActor.run { state.isSmartShuffleActive = false }
            await saveSession()
            Logger.player.info("Left Smart Shuffle — no previous queue to restore")
            return
        }
        smartShuffleSnapshot = nil

        do {
            try await play(tracks: snapshot.queue, startIndex: snapshot.currentIndex)
        } catch {
            Logger.player.error("Leaving Smart Shuffle: restoring the queue failed — \(error, privacy: .public)")
            await MainActor.run { state.isSmartShuffleActive = false }
            return
        }

        // (B) startPlayback consumes and clears pendingRestoreInfo, so the deferred seek can only
        // be armed once play() has returned — before AudioStreaming reports .playing, which is
        // where the seek is applied. If it reported already, that hook has been and gone and the
        // seek has to be issued directly.
        if audioPlayer.state == .playing {
            await seek(to: snapshot.position)
            if !snapshot.wasPlaying { await pause() }
        } else {
            pendingRestoreInfo = (seekTime: snapshot.position, pause: !snapshot.wasPlaying)
        }

        // (A) play(tracks:) treats this as a new queue and clears all three; they describe the
        // queue being restored, so they go back afterwards, the way playSmartShuffle sets its own
        // flag after play() rather than before.
        originalQueueOrder = snapshot.originalQueueOrder
        await MainActor.run {
            state.isShuffled = snapshot.isShuffled
            state.originalQueueEndIndex = snapshot.originalQueueEndIndex
            state.isSmartShuffleActive = false
        }
        await saveSession()
        Logger.player.info("Left Smart Shuffle — restored \(snapshot.queue.count, privacy: .public) tracks at index \(snapshot.currentIndex, privacy: .public), pos=\(snapshot.position, format: .fixed(precision: 1))s, wasPlaying=\(snapshot.wasPlaying, privacy: .public)")
    }

    // MARK: - Instant Mix

    /// Starts an Instant Mix. When the caller can supply the seed TRACK (song seeds — every menu that
    /// offers "Instant Mix" on a song already holds it), that track starts immediately and the mix is
    /// built behind it. Album and artist seeds have no track in hand and keep the blocking path.
    ///
    /// This removes the wait rather than shortening it. Measured against a real AudioMuse server, the
    /// blocking path costs 36 s of silence — 12.8 s for the seed query, then 23 s for the fan-out —
    /// and the fan-out calls slow each other down by ~70% while they run.
    func playInstantMix(from seed: InstantMixSeed, startingWith seedTrack: DisplayableSong?) async throws {
        // `??` cannot host an async right-hand side (autoclosures are not concurrency-aware).
        let resolved: DisplayableSong?
        if let seedTrack {
            resolved = seedTrack
        } else {
            resolved = await starterTrack(for: seed)
        }
        guard let starter = resolved else {
            try await buildThenPlayInstantMix(from: seed)
            return
        }
        // Set BEFORE play(): starting a one-track queue re-evaluates auto-extend at once, and if
        // endless mode is already on from an earlier mix it would fire a library backfill into the
        // gap. The flag suppresses that until the mix itself has landed. Cleared inside appendInstantMix.
        isBuildingInstantMix = true
        do {
            try await play(tracks: [starter], startIndex: 0)
        } catch {
            isBuildingInstantMix = false
            throw error
        }
        Logger.player.info("[MIX-TIMING] seed '\(starter.id, privacy: .public)' playing immediately — mix building behind it")
        // The seed is already playing, so the audio background mode covers this on its own — the
        // assertion is the safety net for the user who hits pause while the mix is still building.
        Task { await BackgroundActivity.run("instant-mix") { await self.appendInstantMix(from: seed, behind: starter) } }
    }

    /// A track to start on when the caller had none. Album and artist mixes are offered from menus and
    /// headers that hold no song, so resolving one here — rather than at each call site — is what makes
    /// the instant start universal instead of song-only.
    ///
    /// Costs one or two catalogue calls, ~100 ms each measured, against a mix build of 30 s and more.
    /// Returning nil falls back to the blocking path, so a failure here is never worse than before.
    private func starterTrack(for seed: InstantMixSeed) async -> DisplayableSong? {
        switch seed {
        case .song:
            // Every song entry point already passes the track it was invoked on, and LibraryService
            // has no single-song fetch to fall back on.
            return nil
        case .album(let id):
            guard let song = (try? await libraryService.album(id: id))?.song?.first else { return nil }
            return DisplayableSong(from: song)
        case .artist(let id):
            guard let albumId = (try? await libraryService.artist(id: id))?.album?.first?.id,
                  let song = (try? await libraryService.album(id: albumId))?.song?.first
            else { return nil }
            return DisplayableSong(from: song)
        }
    }

    /// Builds the mix off the critical path and grafts it behind the already-playing seed.
    private func appendInstantMix(from seed: InstantMixSeed, behind seedTrack: DisplayableSong) async {
        // Whatever the outcome — appended, empty, abandoned, or thrown — the build is over, so stop
        // suppressing auto-extend. Safety net for the paths that return before the explicit clears below.
        defer { isBuildingInstantMix = false }
        do {
            let tracks = try await libraryService.instantMix(from: seed, count: 100)
            // The build takes tens of seconds. If the user moved on in the meantime, appending would
            // graft the mix onto an unrelated queue.
            guard await MainActor.run(body: { state.currentTrack?.id == seedTrack.id }) else {
                Logger.player.info("[INSTANT-MIX] built mix discarded — playback moved on during the build")
                return
            }
            let fresh = tracks.filter { $0.id != seedTrack.id }
            guard !fresh.isEmpty else {
                // A server with no similarity data (no AudioMuse, no Navidrome agent) answers empty.
                // Endless play still works there — it is built on listening history, discographies and
                // genres, not on the similarity endpoints — so fall through to it rather than leaving
                // the seed to play alone and stop. Clear the guard FIRST: here we *want* the immediate
                // re-evaluation to backfill the otherwise-lone seed.
                isBuildingInstantMix = false
                Logger.player.info("[INSTANT-MIX] no similarity data for seed — continuing with the library-based endless queue")
                await setAutoExtendEnabled(true)
                await MainActor.run {
                    toastService.show("No Instant Mix data for this track — continuing from your library.", style: .info, duration: 4.0)
                }
                return
            }
            await appendToQueue(fresh)
            // Mix is in the queue now; re-enable evaluation before turning auto-extend on. With ~100
            // tracks queued, the immediate re-evaluation sees plenty remaining and will not fetch —
            // the library backfill only fires later, once the mix is nearly spent.
            isBuildingInstantMix = false
            await setAutoExtendEnabled(true)
            Logger.player.info("[INSTANT-MIX] appended \(fresh.count, privacy: .public) tracks behind the seed (auto-extend on)")
        } catch {
            Logger.player.error("[INSTANT-MIX] background build failed: \(error, privacy: .public)")
            await MainActor.run { toastService.showError("Couldn't build the Instant Mix.") }
        }
    }

    /// The original blocking path: nothing plays until the whole mix is built. Still used for album and
    /// artist seeds, where there is no track to start from.
    private func buildThenPlayInstantMix(from seed: InstantMixSeed) async throws {
        // End-to-end latency, which is what the user waits through: the whole mix is built before a
        // single note plays. Split into build vs start so the two are attributable separately.
        let tStart = Date()
        let tracks = try await libraryService.instantMix(from: seed, count: 100)
        let buildMs = Int(Date().timeIntervalSince(tStart) * 1000)
        guard !tracks.isEmpty else {
            Logger.player.info("Instant Mix returned empty — no similarity data for seed")
            throw CassetteError.instantMixEmpty
        }
        let tPlay = Date()
        try await play(tracks: tracks, startIndex: 0)
        Logger.player.info("[MIX-TIMING] end-to-end=\(Int(Date().timeIntervalSince(tStart) * 1000), privacy: .public)ms (build=\(buildMs, privacy: .public)ms, start=\(Int(Date().timeIntervalSince(tPlay) * 1000), privacy: .public)ms)")
        // An Instant Mix is meant to be endless — turn on auto-extend so the queue keeps growing with
        // similar tracks (same mechanism as the automix) instead of running in circles on a short seed set.
        await setAutoExtendEnabled(true)
        Logger.player.info("Started Instant Mix with \(tracks.count) tracks (auto-extend on)")
    }

    func setVolume(_ volume: Float) async {
        let clamped = max(0, min(1, volume))
        if overlap != nil {
            overlap?.volume = clamped
            applyCrossfadeVolumes()
        } else {
            audioPlayer.volume = clamped
        }
        // Don't persist 0 — muting should not overwrite the saved restore volume.
        if clamped > 0 {
            UserDefaults.standard.set(clamped, forKey: "cassette.lastVolume")
        }
    }

    func replayGainSettingsDidChange() async {
        let (track, config) = await MainActor.run { (state.currentTrack, replayGainSettings.config) }
        await replayGainService?.apply(currentTrack: track, config: config, to: decks.active)
    }

    func crossfadeSettingsDidChange() async {
        crossfadeConfig = await MainActor.run { crossfadeSettings.config }
        // Created ahead of the first crossfade: a player opens its audio unit asynchronously.
        if crossfadeConfig.duration > 0, decks.standby == nil {
            decks.addStandby(PlaybackDeck(volume: restoredVolume, delegate: audioDelegate))
        }
    }

    func setAutoExtendEnabled(_ enabled: Bool) async {
        if enabled {
            // Endless play owns the queue order, so loop and shuffle are turned off rather than left
            // to conflict with it. Repeat especially: evaluateAutoExtend refuses to run while a loop
            // mode is active, which used to leave the infinity toggle lit and doing nothing. Clearing
            // them here makes the exclusivity visible in the UI instead of silent.
            // Done BEFORE the flag is set so setRepeatMode's own re-evaluation still sees it disabled
            // and cannot fire a fetch early.
            if await MainActor.run(body: { state.repeatMode != .off }) {
                await setRepeatMode(.off)
            }
            if await MainActor.run(body: { state.isShuffled }) {
                await toggleShuffle()
            }
        }
        await MainActor.run { state.isAutoExtendEnabled = enabled }
        UserDefaults.standard.set(enabled, forKey: Self.autoExtendUserDefaultsKey)
        if enabled {
            // State is updated before re-evaluation so the guards inside read fresh values.
            await evaluateAutoExtend()
        } else {
            await truncateExtensions()
        }
        Logger.player.info("Auto-extend \(enabled ? "enabled" : "disabled", privacy: .public)")
    }

    // MARK: - Auto-extend

    /// The pure trigger decision, factored out so it can be tested without driving the whole actor
    /// (same rationale as `truncationTarget`). The single-slot fetch guard stays in the caller: it is
    /// live runtime state, not a property of the queue.
    ///
    /// `isBuildingInstantMix` is the key addition — it holds back the fetch while a mix assembles
    /// behind its lone seed, so an already-enabled endless mode cannot backfill generic library
    /// tracks into the gap ahead of the real similar songs.
    nonisolated static func shouldAutoExtend(
        isEnabled: Bool,
        repeatMode: RepeatMode,
        hasRadio: Bool,
        isBuildingInstantMix: Bool,
        remaining: Int
    ) -> Bool {
        guard isEnabled, repeatMode == .off, !hasRadio, !isBuildingInstantMix else { return false }
        // Trigger threshold : 15 or fewer tracks remaining (including zero — covers singles
        // and starting from the last track of an album).
        return remaining <= 15
    }

    /// Reads queue position and fires a background fetch + append when ≤15 tracks remain.
    /// Called at the end of every startPlayback(). Guarded by a single-slot task to prevent
    /// parallel fetches when tracks advance rapidly. Errors are swallowed — natural queue
    /// end is the graceful fallback.
    private func evaluateAutoExtend() async {
        let (isEnabled, repeatMode, currentRadio, remaining, queueIds, seedTrackId) = await MainActor.run {
            let remaining = state.queue.count - state.currentIndex - 1
            return (state.isAutoExtendEnabled, state.repeatMode, state.currentRadio, remaining, Set(state.queue.map(\.id)), state.currentTrack?.id)
        }
        guard Self.shouldAutoExtend(
            isEnabled: isEnabled,
            repeatMode: repeatMode,
            hasRadio: currentRadio != nil,
            isBuildingInstantMix: isBuildingInstantMix,
            remaining: remaining
        ) else { return }
        guard autoExtendFetchTask == nil else { return }

        Logger.player.info("Auto-extend triggered: \(remaining) tracks remaining, fetching 50 similar")

        autoExtendFetchTask = Task { [libraryService, weak self] in
            defer { Task { await self?.clearAutoExtendFetchTask() } }
            do {
                // Seed on the track playing now: the extension is a sonic Instant Mix of it, with the
                // library heuristic as fallback. No current track (edge case) uses the heuristic directly.
                let tracks: [DisplayableSong]
                if let seedTrackId {
                    tracks = try await libraryService.endlessExtension(seedTrackId: seedTrackId, targetSize: 50, excludedIds: queueIds)
                } else {
                    tracks = try await libraryService.similarBackfillQueue(targetSize: 50, excludedIds: queueIds)
                }
                guard !tracks.isEmpty else {
                    Logger.player.debug("Auto-extend fetch returned empty — library exhausted or offline without downloads")
                    return
                }
                await self?.anchorOriginalQueueBoundaryIfNeeded()
                await self?.appendToQueue(tracks)
                Logger.player.info("Auto-extend appended \(tracks.count) tracks to queue")
            } catch {
                Logger.player.debug("Auto-extend fetch failed: \(error, privacy: .public)")
            }
        }
    }

    private func clearAutoExtendFetchTask() {
        autoExtendFetchTask = nil
    }

    /// Records the current queue count as the boundary between user-intentional and
    /// auto-extended tracks. No-op if the boundary is already set (first extend wins).
    private func anchorOriginalQueueBoundaryIfNeeded() async {
        let alreadySet = await MainActor.run { state.originalQueueEndIndex != nil }
        guard !alreadySet else { return }
        let queueCount = await MainActor.run { state.queue.count }
        await MainActor.run { state.originalQueueEndIndex = queueCount }
        Logger.player.debug("Auto-extend boundary anchored at \(queueCount)")
    }

    /// New queue count after dropping the auto-extended tail, or `nil` when there is nothing to drop.
    ///
    /// Turning endless play off means "stop growing my queue", and the tracks it already grew are just
    /// as unwanted as the ones it would have added next — so they go too. The one thing never removed is
    /// the track currently playing: yanking it out mid-listen would stop the music on a toggle that says
    /// nothing about stopping. So inside the original zone the whole tail goes; inside the extended zone
    /// the current track survives as the new last entry and playback ends naturally after it.
    nonisolated static func truncationTarget(boundary: Int?, currentIndex: Int, queueCount: Int) -> Int? {
        guard let boundary, boundary < queueCount else { return nil }
        let target = currentIndex < boundary ? boundary : currentIndex + 1
        return target < queueCount ? target : nil
    }

    /// Drops the tracks auto-extend appended, keeping whatever is playing right now.
    private func truncateExtensions() async {
        let (boundary, currentIndex, queueCount) = await MainActor.run {
            (state.originalQueueEndIndex, state.currentIndex, state.queue.count)
        }
        guard let target = Self.truncationTarget(boundary: boundary, currentIndex: currentIndex, queueCount: queueCount) else {
            // Still clear the boundary: with endless play off it no longer marks anything, and leaving it
            // set would make a later re-enable anchor onto a stale index.
            await MainActor.run { state.originalQueueEndIndex = nil }
            return
        }
        await MainActor.run {
            state.queue = Array(state.queue[0..<target])
            state.originalQueueEndIndex = nil
        }
        Logger.player.info("Auto-extend tail truncated to \(target) of \(queueCount) (currentIndex=\(currentIndex), boundary=\(boundary ?? -1))")
    }

    // MARK: - Pause / Resume

    func pause() async {
        logPlaybackCommand("pause")
        endCrossfade()
        finalizePlaySegment()
        stopStreamStallWatchdog()
        if streamReconnectTask != nil {
            cancelStreamReconnect()
            pendingStreamPosition = lastStreamReconnectPosition
        }
        audioPlayer.pause()
        #if os(iOS)
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        await MainActor.run { state.playbackState = .paused }
        await pushPositionSnapshot(rate: 0.0)
        stopProgressTimer()
        stopPositionSaveTimer()
        await saveSession()
        let (pauseTrack, pausePosition) = await MainActor.run { (state.currentTrack, state.position) }
        if let pauseTrack {
            enqueuePlaybackReport(.paused, track: pauseTrack, position: pausePosition)
        }
        if let ws = widgetSyncService {
            Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: false, currentSong: pauseTrack) }
        }
    }

    func resume() async {
        logPlaybackCommand("resume")
        let restoredPosition = pendingRestoreInfo?.seekTime
        // User explicitly pressed play — cancel any pending restore auto-pause and lift eof guard.
        restorePauseTask?.cancel()
        restorePauseTask = nil
        if isMutedForRestore {
            audioPlayer.volume = restoredVolume
            isMutedForRestore = false
        }
        isRestoringSession = false
        #if os(iOS)
        configureAudioSessionIfNeeded()
        #endif
        // Lazily start the accumulator for session-restored tracks that resume for the first time.
        if trackPlayStartDate == nil { trackPlayStartDate = Date() }
        if currentPlaySegmentStart == nil { currentPlaySegmentStart = Date() }

        // Resuming after the queue ended (stopped cleanly at the end, repeat off): restart from track 0, NOT
        // the last track — replaying it would hit EOF immediately and re-stop (the mini-loop). A normal mid-track
        // pause leaves this flag false and falls through to the regular resume below.
        if stoppedAtEndOfQueue {
            stoppedAtEndOfQueue = false
            pendingRestoreInfo = nil
            let queue = await MainActor.run { state.queue }
            if !queue.isEmpty {
                AudioSessionLog.log("[CMD] resume path=end-of-queue → play(tracks:) from track 0 origin=\(PlaybackCommandOrigin.current.rawValue)")
                try? await play(tracks: queue, startIndex: 0)
                return
            }
        }

        // Restored-track path: the track was prepared but playback was deferred, so the engine was
        // never started for it — or a stream failure stopped the engine. Start fresh now that the
        // user has explicitly triggered playback.
        if resumeNeedsFreshStart, let source = currentSource {
            if pendingRestoreInfo == nil {
                let position = await MainActor.run { state.position }
                pendingRestoreInfo = (seekTime: position, pause: false)
            }
            restartAfterStreamFailure = false
            if let info = pendingRestoreInfo, info.pause {
                pendingRestoreInfo = (seekTime: info.seekTime, pause: false)
            }
            // Re-resolve through MediaResolver — the stored source was resolved at
            // launch and may be hours old; a stale stream URL fails silently. This
            // mirrors the always-re-resolve invariant every other playback start holds.
            let freshSource = await refreshedColdStartSource() ?? source
            currentSource = freshSource
            AudioSessionLog.log("[CMD] resume path=cold-start → play(url:) origin=\(PlaybackCommandOrigin.current.rawValue)")
            if freshSource.isTranscodedStream, let info = pendingRestoreInfo {
                // Start the stream at the saved position, there is nothing to seek in afterwards.
                pendingRestoreInfo = nil
                startEngine(freshSource, at: pendingStreamPosition ?? info.seekTime)
            } else {
                startEngine(freshSource)
            }
        } else if let position = pendingStreamPosition, let source = currentSource {
            AudioSessionLog.log("[CMD] resume path=transcoded-stream-restart origin=\(PlaybackCommandOrigin.current.rawValue)")
            startEngine(source, at: position)
        } else {
            // AudioStreaming's resume() only acts from its paused state; any other state makes it a silent no-op.
            AudioSessionLog.log("[CMD] resume path=engine-resume engine=\(audioPlayer.state) origin=\(PlaybackCommandOrigin.current.rawValue)")
            audioPlayer.resume()
        }
        await MainActor.run { state.playbackState = .playing }
        await pushPositionSnapshot(rate: 1.0)
        startProgressTimer()
        startStreamStallWatchdog()
        startPositionSaveTimer()
        await saveSession()
        let (resumeTrack, resumePosition) = await MainActor.run { (state.currentTrack, state.position) }
        if let resumeTrack {
            enqueuePlaybackReport(.playing, track: resumeTrack, position: restoredPosition ?? resumePosition)
        }
        if let ws = widgetSyncService {
            Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: true, currentSong: resumeTrack) }
        }
    }

    /// Whether `resume()` has to start the prepared track itself, because the engine has nothing to
    /// resume: `audioPlayer.resume()` only acts from its paused state and is a silent no-op otherwise.
    ///
    /// The engine is `.ready` after a cold launch, and `.stopped` when the queue was adopted from
    /// another device, since `continuePlayback` tears local playback down first. A stopped engine
    /// alone is not enough: without a pending restore or a failed stream there is nothing to start.
    var resumeNeedsFreshStart: Bool {
        guard Self.resumeRestartsSource(engineState: audioPlayer.state, source: currentSource) else { return false }
        // A plainly stopped engine only restarts when something is waiting to be played.
        return audioPlayer.state != .stopped || pendingRestoreInfo != nil || restartAfterStreamFailure
    }

    /// Fresh download > cache > stream resolution for the cold-start resume path.
    /// Returns nil (caller keeps the stored source) when the track or server is
    /// unknown or resolution fails — local copies resolve without any network.
    private func refreshedColdStartSource() async -> MediaSource? {
        guard let track = await MainActor.run(body: { state.currentTrack }),
              let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else { return nil }
        do {
            return try await mediaResolver.resolve(songId: track.id, serverId: serverId)
        } catch {
            Logger.player.warning("[RESTORE] cold-start re-resolve failed — keeping stored source: \(error, privacy: .public)")
            return nil
        }
    }

    func togglePlayPause() async {
        let isPlaying = await MainActor.run { state.playbackState == .playing }
        if isPlaying { await pause() } else { await resume() }
    }

    /// Diagnostics only (AudioSessionLog): who asked, the engine state now, and again about 500 ms later, which
    /// shows whether AudioStreaming actually followed. When the log is off: one flag read, no string, no task.
    private func logPlaybackCommand(_ command: String) {
        #if os(iOS)
        guard AudioSessionLog.isEnabled else { return }
        let origin = PlaybackCommandOrigin.current.rawValue
        AudioSessionLog.log("[CMD] \(command) origin=\(origin) engine=\(audioPlayer.state) engineRunning=\(audioPlayer.isEngineRunning) interruptionOpen=\(diagnosticInterruptionOpen)")
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            AudioSessionLog.log("[CMD] \(command) +500ms origin=\(origin) engine=\(self.audioPlayer.state) engineRunning=\(self.audioPlayer.isEngineRunning) \(AudioSessionLog.activitySummary())")
        }
        #endif
    }

    // MARK: - Stop

    func stop() async {
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        endCrossfade()
        stopProgressTimer()
        stopPositionSaveTimer()
        restorePauseTask?.cancel()
        restorePauseTask = nil
        if isMutedForRestore {
            audioPlayer.volume = restoredVolume
            isMutedForRestore = false
        }
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        stopStreamStallWatchdog()
        restartAfterStreamFailure = false
        cancelStreamReconnect()
        pendingStreamPosition = nil
        audioPlayer.stop()
        let (stoppedTrack, stoppedPosition) = await MainActor.run { (state.currentTrack, state.position) }
        if let stoppedTrack {
            enqueuePlaybackReport(.stopped, track: stoppedTrack, position: stoppedPosition)
        }
        #if os(iOS)
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        accumulatedPlayedSeconds = 0
        currentPlaySegmentStart = nil
        trackPlayStartDate = nil
        await replayGainService?.resetGain(of: decks.active)
        currentSource = nil
        pendingRestoreInfo = nil
        isRestoringSession = false
        await MainActor.run {
            state.playbackState = .idle
            state.currentTrack = nil
            state.currentRadio = nil
            state.isSmartShuffleActive = false
            state.originalQueueEndIndex = nil
            state.queue = []
            state.position = 0
            state.duration = 0
        }
    }

    // MARK: - Seek

    func seek(to position: TimeInterval) async {
        // Reject malformed targets (NaN/inf). A scrubber drag against a zero-width track produces NaN, which
        // would trap in the AudioStreaming engine's Int64(time / duration). The single chokepoint for every
        // seek caller (UI, lyrics, lock screen). A malformed seek is a silent no-op — NOT a jump to zero.
        guard position.isFinite else {
            Logger.player.warning("seek ignored — non-finite target")
            return
        }
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("seek ignored — live stream mode")
            return
        }
        // A seek during an overlap concerns the new track: the previous one stops there.
        endCrossfade()
        // Finalize the current segment and start a fresh one so that only
        // audio actually heard after the seek point is counted in played time.
        if currentPlaySegmentStart != nil {
            finalizePlaySegment()
            currentPlaySegmentStart = Date()
        }
        await seekEngine(to: position)
        await MainActor.run { state.position = position }
        await pushPositionSnapshot()
        await saveSession()
    }

    // MARK: - Skip

    func skipToNext() async throws {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("skipToNext ignored — live stream mode")
            return
        }
        let (queue, currentIndex, repeatMode) = await MainActor.run {
            (state.queue, state.currentIndex, state.repeatMode)
        }
        let nextIndex = currentIndex + 1
        Logger.player.info("[TRANSITION] skipToNext: currentIndex=\(currentIndex) nextIndex=\(nextIndex) queueCount=\(queue.count)")

        if nextIndex < queue.count {
            let next = queue[nextIndex]
            Logger.player.info("[TRANSITION] skipToNext → track id=\(next.id, privacy: .public) title=\(next.title, privacy: .public)")
            try await play(tracks: queue, startIndex: nextIndex)
        } else if repeatMode == .all {
            Logger.player.info("[TRANSITION] skipToNext → wrap-around (repeatAll), restarting queue from index 0")
            try await play(tracks: queue, startIndex: 0)
        } else {
            await pauseAtEndOfQueue()
        }
    }

    func skipToPrevious() async throws {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("skipToPrevious ignored — live stream mode")
            return
        }
        let (queue, currentIndex, position) = await MainActor.run {
            (state.queue, state.currentIndex, state.position)
        }

        // < 3 s into the track: go back; at track 0 or after 3 s: restart current.
        if position >= 3 || currentIndex == 0 {
            await seek(to: 0)
        } else {
            try await play(tracks: queue, startIndex: currentIndex - 1)
        }
    }

    // MARK: - Queue management

    func setRepeatMode(_ mode: RepeatMode) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("setRepeatMode ignored — live stream mode")
            return
        }
        let previousMode = await MainActor.run { state.repeatMode }
        await MainActor.run { state.repeatMode = mode }
        // Activating any loop mode while in the original zone truncates the auto-extended tail.
        if previousMode == .off && mode != .off {
            await truncateExtensions()
        }
        // Deactivating loop may newly satisfy the auto-extend repeat guard — re-evaluate.
        if previousMode != .off && mode == .off {
            await evaluateAutoExtend()
        }
        await saveSession()
    }

    func toggleShuffle() async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("toggleShuffle ignored — live stream mode")
            return
        }
        // A Smart Shuffle queue already is a curated shuffle: reordering it would throw that order
        // away and flip the mode badge while the session carries on. The controls are disabled
        // through `canToggleShuffle`; this covers the ones that cannot be, such as CarPlay.
        guard await MainActor.run(body: { state.canToggleShuffle }) else {
            Logger.player.debug("toggleShuffle ignored — Smart Shuffle active")
            return
        }
        let isCurrentlyShuffled = await MainActor.run { state.isShuffled }
        if isCurrentlyShuffled {
            await restoreOriginalQueueOrder()
            await MainActor.run { state.isShuffled = false }
        } else {
            await shuffleUpNext()
            await MainActor.run { state.isShuffled = true }
        }
        await saveSession()
    }

    private func shuffleUpNext() async {
        let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
        originalQueueOrder = queue
        guard currentIndex + 1 < queue.count else { return }
        let head = Array(queue[...currentIndex])
        let shuffled = Array(queue[(currentIndex + 1)...]).shuffled()
        await MainActor.run { state.queue = head + shuffled }
    }

    private func restoreOriginalQueueOrder() async {
        guard let original = originalQueueOrder,
              let currentTrack = await MainActor.run(body: { state.currentTrack }),
              let restoredIndex = original.firstIndex(where: { $0.id == currentTrack.id })
        else { return }
        await MainActor.run {
            state.queue = original
            state.currentIndex = restoredIndex
        }
        originalQueueOrder = nil
    }

    func appendToQueue(_ tracks: [DisplayableSong]) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("appendToQueue ignored — live stream mode")
            return
        }
        await MainActor.run { state.queue.append(contentsOf: tracks) }
        await saveSession()
    }

    func playNext(_ songs: [DisplayableSong]) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("playNext ignored — live stream mode")
            return
        }
        let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
        if queue.isEmpty {
            do {
                try await play(tracks: songs, startIndex: 0)
            } catch {
                Logger.player.error("[PLAYBACK] playNext: play() failed on empty queue: \(error, privacy: .public)")
            }
        } else {
            let insertAt = min(currentIndex + 1, queue.count)
            await MainActor.run { state.queue.insert(contentsOf: songs, at: insertAt) }
            Logger.player.info("Inserted \(songs.count) song(s) at queue position \(insertAt)")
            await saveSession()
            if !songs.isEmpty {
                await presentQueueConfirmation(
                    String(localized: "\(songs.count) songs playing next"),
                    coverArtId: songs.first?.coverArtId
                )
            }
        }
        // Empty-queue Play Next falls back to play() above and starts playback immediately,
        // which is its own visible feedback — no confirmation toast there, matching Play.
    }

    func playNext(_ song: DisplayableSong) async {
        await playNext([song])
    }

    func addToQueue(_ songs: [DisplayableSong]) async {
        await appendToQueue(songs)
        // appendToQueue is also the silent leaf for background auto-extend, so the confirmation
        // lives here on the user-facing path. Re-check live stream: appendToQueue no-ops on radio.
        guard !songs.isEmpty,
              await MainActor.run(body: { !state.isLiveStream }) else { return }
        await presentQueueConfirmation(
            String(localized: "\(songs.count) songs added to queue"),
            coverArtId: songs.first?.coverArtId
        )
    }

    func addToQueue(_ song: DisplayableSong) async {
        await addToQueue([song])
    }

    /// Presents an enqueue confirmation toast on the main actor. Callers guard against empty
    /// batches (failed lazy loads) and live-stream mode so those no-op paths stay silent.
    private func presentQueueConfirmation(_ message: String, coverArtId: String? = nil) async {
        await MainActor.run { toastService.showConfirmation(message, coverArtId: coverArtId) }
    }

    func removeFromQueue(at index: Int) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("removeFromQueue ignored — live stream mode")
            return
        }
        let (queueCount, currentIndex, isShuffled) = await MainActor.run {
            (state.queue.count, state.currentIndex, state.isShuffled)
        }
        guard index >= 0, index < queueCount else { return }
        guard index != currentIndex else {
            Logger.player.warning("removeFromQueue: index \(index) is current track — ignored")
            return
        }
        await MainActor.run {
            state.queue.remove(at: index)
            if index < state.currentIndex { state.currentIndex -= 1 }
        }
        if isShuffled { originalQueueOrder = nil }
        let newIdx = await MainActor.run { state.currentIndex }
        Logger.player.info("Removed track at \(index), currentIndex now \(newIdx)")
        await saveSession()
    }

    func moveInQueue(fromIndex: Int, toIndex: Int) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("moveInQueue ignored — live stream mode")
            return
        }
        let (queueCount, currentIndex, isShuffled) = await MainActor.run {
            (state.queue.count, state.currentIndex, state.isShuffled)
        }
        guard fromIndex >= 0, fromIndex < queueCount else { return }
        guard toIndex >= 0, toIndex <= queueCount else { return }
        guard fromIndex != toIndex else { return }
        await MainActor.run {
            // Replicates Array.move(fromOffsets:toOffset:) semantics without SwiftUI:
            // element ends up at toIndex-1 when fromIndex < toIndex, or toIndex otherwise.
            let song = state.queue.remove(at: fromIndex)
            let dest = fromIndex < toIndex ? toIndex - 1 : toIndex
            state.queue.insert(song, at: dest)
            if fromIndex == currentIndex {
                state.currentIndex = fromIndex < toIndex ? toIndex - 1 : toIndex
            } else if fromIndex < currentIndex && toIndex > currentIndex {
                state.currentIndex -= 1
            } else if fromIndex > currentIndex && toIndex <= currentIndex {
                state.currentIndex += 1
            }
        }
        if isShuffled { originalQueueOrder = nil }
        let newIdx = await MainActor.run { state.currentIndex }
        Logger.player.info("Moved track \(fromIndex)→\(toIndex), currentIndex now \(newIdx)")
        await saveSession()
    }

    // MARK: - Session persistence

    func continuePlayback(
        queue: [DisplayableSong],
        currentIndex: Int,
        position: TimeInterval,
        shouldResume: Bool,
        repeatMode: RepeatMode
    ) async throws {
        guard queue.indices.contains(currentIndex) else { return }
        // Re-checked here, next to the mutation it guards: between the caller's check and this
        // actor running, the user can press play — and then we would stop what they just started.
        // A device without a saved session is idle until its first local playback.
        let canContinue = await MainActor.run {
            state.playbackState == .idle || state.playbackState == .paused
        }
        guard canContinue else {
            Logger.player.debug("Playback continuation skipped: playback started locally")
            return
        }

        // Tear down any local playback before replacing its queue. `stop()` also cancels pending
        // restore/crossfade work, which prevents an old delegate callback from racing continuation.
        await stop()
        stoppedAtEndOfQueue = false

        let track = queue[currentIndex]
        let safePosition: TimeInterval
        if position.isFinite {
            safePosition = track.duration > 0
                ? min(max(0, position), max(0, track.duration - 0.25))
                : max(0, position)
        } else {
            safePosition = 0
        }

        await MainActor.run {
            state.queue = queue
            state.currentIndex = currentIndex
            state.currentTrack = track
            state.currentRadio = nil
            state.position = safePosition
            state.duration = track.duration
            state.repeatMode = repeatMode
            state.playbackState = .paused
        }

        await prepareCurrentTrackForRestoration(track: track, position: safePosition)
        let isAvailable = await MainActor.run { state.isPlaybackAvailable }
        guard isAvailable else {
            throw CassetteError.offlineUnavailable(songId: track.id)
        }

        await saveSession()
        if shouldResume {
            await resume()
        }
        Logger.player.info("Playback continued from another device: \(queue.count, privacy: .public) tracks, index \(currentIndex, privacy: .public), pos=\(safePosition, format: .fixed(precision: 1), privacy: .public)s")
    }

    /// Lightweight position-only flush — called from scenePhase .inactive on iOS
    /// to protect the current position against a fast process kill.
    func saveCurrentPosition() async {
        let pos = enginePosition
        guard pos > 0 else { return }
        await sessionService.savePosition(pos)
        Task { [weak self] in await self?.saveServerPlayQueueIfNeeded(force: true) }
    }

    private func saveSession() async {
        let snapshot = await MainActor.run {
            SessionPayload(
                currentIndex: state.currentIndex,
                currentPosition: state.position,
                queue: state.queue,
                currentTrack: state.currentTrack,
                repeatMode: state.repeatMode
            )
        }
        await sessionService.save(playerState: snapshot)
        // Throttled: saveSession() is called from a dozen places, and every upload sends the
        // whole list of queue ids. Only the backgrounding flush below skips the throttle.
        Task { [weak self] in await self?.saveServerPlayQueueIfNeeded(force: false) }
    }

    /// Adopts the queue saved by another Cassette installation on the same server account.
    ///
    /// Runs off the cold-start path (see `AppLaunchSteps.live`), so a slow server delays nothing
    /// the user is waiting for. Returns `true` only when a remote queue was actually adopted.
    func restoreFromOtherDevice() async -> Bool {
        guard PlaybackContinuationPreference.isEnabled(), !isCheckingRemoteContinuation else {
            return false
        }
        isCheckingRemoteContinuation = true
        defer { isCheckingRemoteContinuation = false }
        do {
            guard let remote = try await libraryService.getPlayQueue() else { return false }
            let local = await MainActor.run {
                (ids: state.queue.map(\.id), currentId: state.currentTrack?.id, repeatMode: state.repeatMode)
            }
            guard let plan = PlaybackContinuationPlan.make(
                from: remote,
                localQueueIds: local.ids,
                localCurrentId: local.currentId
            ) else { return false }

            // Same queue as ours keeps its repeat mode; a queue from elsewhere starts clean.
            let repeatMode: RepeatMode = local.ids == plan.songIds ? local.repeatMode : .off
            try await continuePlayback(
                queue: plan.songs,
                currentIndex: plan.currentIndex,
                position: plan.position,
                shouldResume: false,
                repeatMode: repeatMode
            )
            return true
        } catch {
            Logger.player.debug("Playback continuation unavailable; keeping local session: \(error, privacy: .public)")
            return false
        }
    }

    private func saveServerPlayQueueIfNeeded(force: Bool) async {
        guard PlaybackContinuationPreference.isEnabled() else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastServerQueueSaveAt) >= 5 else { return }

        let snapshot = await MainActor.run {
            (state.queue.map(\.id), state.currentIndex, state.position, state.currentTrack != nil)
        }
        guard snapshot.3, !snapshot.0.isEmpty else { return }
        lastServerQueueSaveAt = now
        do {
            try await libraryService.savePlayQueue(
                songIds: snapshot.0,
                currentIndex: snapshot.1,
                positionSeconds: snapshot.2
            )
        } catch {
            Logger.player.debug("Server play-queue save skipped: \(error, privacy: .public)")
        }
    }

    func restoreSession() async {
        guard let data = await sessionService.loadRestoredSession() else { return }

        let track = data.queue[data.currentIndex]
        await MainActor.run {
            state.queue = data.queue
            state.currentIndex = data.currentIndex
            state.currentTrack = track
            state.currentRadio = nil
            state.position = data.currentPosition
            state.duration = data.currentTrackDuration
            state.repeatMode = data.repeatMode
            state.playbackState = .paused
        }

        // If the saved session was parked at the END of the last track (the queue had finished, repeat off),
        // mark it so resume() restarts from track 0 instead of replaying the last track's tail and immediately
        // hitting EOF — a phantom transition at cold start. pauseAtEndOfQueue parks position exactly at duration,
        // and a mid-track pause leaves position < duration, so the tight epsilon distinguishes the two.
        if data.repeatMode == .off,
           data.currentIndex == data.queue.count - 1,
           data.currentTrackDuration > 0,
           data.currentPosition >= data.currentTrackDuration - 0.1 {
            stoppedAtEndOfQueue = true
            Logger.player.info("[RESTORE] session was parked at end of queue — resume will restart from track 0")
        }

        await prepareCurrentTrackForRestoration(track: track, position: data.currentPosition)
        Logger.player.info("Session restored: \(data.queue.count) tracks, index \(data.currentIndex), pos=\(data.currentPosition, format: .fixed(precision: 1))s")
    }

    private func prepareCurrentTrackForRestoration(track: DisplayableSong, position: TimeInterval) async {
        // Set the guard immediately — before any await — so handleNetworkRestored() cannot
        // race in during mediaResolver.resolve() and trigger a second play() call that would
        // consume pendingRestoreInfo before the deferred seek is applied.
        isRestoringSession = true

        guard let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else {
            Logger.player.warning("Session restore: no active server, skipping player prep")
            isRestoringSession = false
            return
        }

        let source: MediaSource
        do {
            source = try await mediaResolver.resolve(songId: track.id, serverId: serverId)
        } catch {
            Logger.player.error("Session restore: failed to resolve media — \(error)")
            await MainActor.run { state.isPlaybackAvailable = false }
            isRestoringSession = false
            return
        }

        stopProgressTimer()
        currentSource = source
        // Seek to saved position on first play; pause flag cleared in resume() when user
        // explicitly starts playback, or kept if user hasn't tapped play yet.
        pendingRestoreInfo = (seekTime: position, pause: true)

        // Apply ReplayGain after restore state is fully committed (no suspension between
        // currentSource and pendingRestoreInfo above). globalGain is set on the EQ node
        // and takes effect when audio flows, so applying while paused is correct.
        let config = await MainActor.run { replayGainSettings.config }
        await replayGainService?.apply(track: track, config: config, to: decks.active)
        Logger.player.debug("[RESTORE] ReplayGain applied for '\(track.title, privacy: .public)'")

        // Session activation is intentionally deferred to the first user-triggered play.
        // Activating here would grab the audio route from other devices (e.g. Mac+AirPods)
        // before the user has indicated intent to listen.

        await MainActor.run { state.isPlaybackAvailable = true }
        Logger.player.info("Session restore: '\(track.title)' queued at \(position, format: .fixed(precision: 1))s (playback deferred)")

        // Populate MPNowPlayingInfoCenter in paused state so lock screen controls appear
        // immediately when the user resumes — resume() only sends a position-only update
        // which would start from an empty dict otherwise.
        let duration = await MainActor.run { state.duration }
        let artworkURL = await resolveArtworkURL(for: track)
        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeCredentials().customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        await nowPlayingService?.update(with: NowPlayingSnapshot(
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            duration: duration,
            position: position,
            playbackRate: 0.0,
            artworkURL: artworkURL,
            artworkHeaders: artworkHeaders,
            coverArtId: track.coverArtId,
            isLiveStream: false,
            radioStationName: nil,
            songId: track.id
        ))
        isRestoringSession = false
    }

    func handleNetworkRestored() async {
        if resumesWhenNetworkReturns {
            Logger.player.info("Network restored — resuming the stream that failed offline")
            await resume()
            return
        }
        if case .stream = currentSource, streamStallTask != nil, await MainActor.run(body: { state.playbackState == .playing }) {
            await restartStalledStream()
        }
        // Don't race with an in-progress session restore; prepareCurrentTrackForRestoration
        // sets isRestoringSession before its first await so this check is reliable.
        guard !isRestoringSession else {
            Logger.player.info("Network restored — session restore already in progress, skipping re-prepare")
            return
        }
        let (isAvailable, track, position) = await MainActor.run {
            (state.isPlaybackAvailable, state.currentTrack, state.position)
        }
        guard !isAvailable, let track else { return }
        Logger.player.info("Network restored — re-preparing '\(track.title)'")
        await prepareCurrentTrackForRestoration(track: track, position: position)
    }

    // MARK: - Position save timer

    private func startPositionSaveTimer() {
        stopPositionSaveTimer()
        positionSaveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                guard !isRestoringSession else { continue }
                // Position-only update — queue/track/mode already saved at each state change. Check the
                // actor-local seekability first (no MainActor hop): a non-seekable stream can't restore a
                // position, so skip the hop entirely rather than reading state only to discard it.
                guard isEngineSeekable else { continue }
                let (isPlaying, pos) = await MainActor.run {
                    (state.playbackState == .playing, state.position)
                }
                guard isPlaying else { continue }
                await sessionService.savePosition(pos)
                await saveServerPlayQueueIfNeeded(force: false)
            }
        }
    }

    private func stopPositionSaveTimer() {
        positionSaveTask?.cancel()
        positionSaveTask = nil
    }

    // MARK: - Progress timer

    private func startProgressTimer() {
        stopProgressTimer()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { break }
                let progress = await self.enginePosition
                let audioDuration = self.audioPlayer.duration
                await MainActor.run {
                    let cur = self.state.duration
                    let clamped = cur > 0 ? min(progress, cur) : progress
                    self.state.position = clamped
                    // Refine duration when AudioStreaming parses the real value from the stream.
                    if audioDuration > 0, abs(audioDuration - cur) > 0.5 {
                        self.state.duration = audioDuration
                    }
                }
                await self.periodicNowPlayingPush(elapsed: progress)
                await self.checkScrobbleThreshold()
                await self.checkPrefetchThreshold()
                await self.checkCrossfadeThreshold()
            }
        }
    }

    private func stopProgressTimer() {
        progressTask?.cancel()
        progressTask = nil
    }

    // MARK: - Scrobble

    /// Cancels any pending playing-now task. Called when switching tracks,
    /// switching to radio, or stopping. Safe to call when no task is scheduled.
    private func cancelPendingScrobble() {
        playingNowTask?.cancel()
        playingNowTask = nil
    }

    private func checkScrobbleThreshold() async {
        guard let song = await MainActor.run(body: { state.currentTrack }) else { return }
        fireScrobbleIfThresholdMet(song: song)
    }

    // Synchronous split required by Swift 6: mutating a struct property (`detector`)
    // is only legal in a non-async actor method (no suspension points → no reentrancy window).
    private func fireScrobbleIfThresholdMet(song: DisplayableSong) {
        let duration = song.duration
        let songId = song.id
        let segmentContrib = currentPlaySegmentStart.map { Date().timeIntervalSince($0) } ?? 0
        let accumulated = accumulatedPlayedSeconds + segmentContrib
        guard detector.check(duration: duration, accumulated: accumulated) else { return }
        let startDate = trackPlayStartDate ?? Date()
        Task { [libraryService] in
            await libraryService.scrobble(songId: songId, submission: true)
        }
        Task { [listenBrainzService] in
            await listenBrainzService.notifyScrobbleThreshold(song: song, startDate: startDate)
        }
    }

    private func cancelPendingCacheDownload() {
        cacheDownloadTask?.cancel()
        cacheDownloadTask = nil
    }

    // MARK: - Crossfade prefetch

    private func cancelPendingPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchScheduled = false
    }

    nonisolated static func shouldSchedulePrefetch(crossfadeDuration: Double, remaining: Double) -> Bool {
        guard crossfadeDuration > 0 else { return false }
        return remaining <= crossfadeDuration + 15.0
    }

    nonisolated static func shouldProceedWithPrefetch(isExpensive: Bool, allowCellular: Bool) -> Bool {
        if isExpensive && !allowCellular { return false }
        return true
    }

    private func checkPrefetchThreshold() async {
        guard !prefetchScheduled else { return }
        // Snapshot only the scalars each tick — never copy the whole `state.queue` array (it can be large
        // and this runs every 500ms). The next-song element is read on MainActor only when we actually
        // proceed, in a single hop alongside the server id (also trimming one MainActor round-trip).
        let (nextIndex, duration, position) = await MainActor.run {
            (Self.nextQueueIndex(after: state.currentIndex, count: state.queue.count, repeatMode: state.repeatMode),
             state.duration, state.position)
        }
        guard duration > 0 else { return }
        let remaining = duration - position
        guard PlayerService.shouldSchedulePrefetch(crossfadeDuration: crossfadeConfig.duration, remaining: remaining) else { return }

        guard let nextIndex else { return }
        let resolved: (nextSong: DisplayableSong, serverId: UUID)? = await MainActor.run {
            guard state.queue.indices.contains(nextIndex),
                  let serverId = serverService.state.activeServer?.id else { return nil }
            return (state.queue[nextIndex], serverId)
        }
        guard let resolved else { return }

        prefetchScheduled = true
        Logger.player.debug("[PREFETCH] scheduling prefetch for '\(resolved.nextSong.title, privacy: .public)' (remaining=\(String(format: "%.1f", remaining))s)")
        await prefetchNextTrack(nextSong: resolved.nextSong, serverId: resolved.serverId)
    }

    private func prefetchNextTrack(nextSong: DisplayableSong, serverId: UUID) async {
        let songId = nextSong.id

        if await audioStreamCache.cachedURL(forSongId: songId, serverId: serverId) != nil {
            Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' already cached — skip")
            return
        }
        if await downloadService.isDownloaded(songId: songId, serverId: serverId) {
            Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' already downloaded — skip")
            return
        }

        let (isExpensive, allowCellular) = await MainActor.run {
            (serverService.state.isExpensive, cacheSettings.cacheOverCellular)
        }
        guard PlayerService.shouldProceedWithPrefetch(isExpensive: isExpensive, allowCellular: allowCellular) else {
            Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' skipped — cellular guard")
            return
        }

        guard let streamURL = (try? await serverService.makeSwiftSonicClient())?.streamURL(
            id: songId,
            maxBitRate: 0,
            format: nil
        ) else {
            Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' no stream URL — skip")
            return
        }

        let customHeaders: [String: String]
        do {
            customHeaders = try await serverService.activeCredentials().customHeaders
        } catch {
            Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' credentials unavailable — skip")
            return
        }

        prefetchTask = Task { [prefetchSession, weak self] in
            guard !Task.isCancelled else { return }
            do {
                try await self?.downloadAndCache(
                    songId: songId,
                    serverId: serverId,
                    streamURL: streamURL,
                    customHeaders: customHeaders,
                    using: prefetchSession
                )
                Logger.player.info("[PREFETCH] '\(songId, privacy: .public)' prefetch complete")
            } catch {
                Logger.player.debug("[PREFETCH] '\(songId, privacy: .public)' prefetch failed: \(error, privacy: .public)")
            }
        }
    }

    // MARK: - Crossfade

    /// The previous track, still sounding on its own player while the current one fades in.
    private struct CrossfadeOverlap {
        let outgoing: PlaybackDeck
        /// When the previous track runs out.
        let endsAt: ContinuousClock.Instant
        /// The level the user set, which both fades are relative to.
        var volume: Float
        var progress = 0.0
        /// Nil until the current track is heard: the previous one stays at full level while it loads.
        var ramp: Task<Void, Never>?
    }

    private struct CrossfadePlan {
        let current: DisplayableSong
        let next: DisplayableSong
        let duration: TimeInterval
        let serverId: UUID
    }

    /// Drops a crossfade that has not started. During an overlap, stops the previous track and
    /// puts the current one at full level.
    private func endCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        guard let ending = overlap else { return }
        overlap = nil
        ending.ramp?.cancel()
        ending.outgoing.player.stop()
        audioPlayer.volume = ending.volume
        Logger.crossfade.info("overlap END at \(ending.progress * 100, format: .fixed(precision: 0))%")
    }

    /// The track that follows in the queue. Nil at its end, unless the queue repeats.
    nonisolated static func nextQueueIndex(after currentIndex: Int, count: Int, repeatMode: RepeatMode) -> Int? {
        if currentIndex + 1 < count { return currentIndex + 1 }
        return repeatMode == .all && count > 0 ? 0 : nil
    }

    /// Returns true when the current and next track form a gapless pair (same album, consecutive track numbers).
    /// Nil albumId or track number → not a pair, so crossfade proceeds.
    nonisolated static func isGaplessPair(
        currentAlbumId: String?,
        currentTrackNumber: Int?,
        nextAlbumId: String?,
        nextTrackNumber: Int?
    ) -> Bool {
        guard let cAlbum = currentAlbumId,
              let nAlbum = nextAlbumId,
              let cTrack = currentTrackNumber,
              let nTrack = nextTrackNumber else { return false }
        return cAlbum == nAlbum && nTrack == cTrack + 1
    }

    /// How long to wait before starting the next track, or nil when no crossfade is due yet or at all.
    /// The window opens a little early, because the position is only sampled twice a second and the
    /// next track takes a moment to be heard.
    nonisolated static func crossfadeDelay(
        crossfadeDuration: Double,
        remaining: Double,
        hasNext: Bool,
        trackDuration: Double,
        repeatOne: Bool = false
    ) -> Double? {
        let startLead = 0.3
        let lookAhead = 2.0
        // Repeat-one loops the track, it does not move on to another one.
        guard crossfadeDuration > 0, hasNext, !repeatOne else { return nil }
        // Skip on short tracks to avoid starting a fade immediately after playback begins.
        guard trackDuration > 2 * crossfadeDuration else { return nil }
        guard remaining > 0, remaining <= crossfadeDuration + lookAhead else { return nil }
        return max(0, remaining - crossfadeDuration - startLead)
    }

    private func checkCrossfadeThreshold() async {
        guard crossfadeTask == nil, overlap == nil else { return }
        let crossfadeDuration = crossfadeConfig.duration
        guard crossfadeDuration > 0 else { return }
        let (duration, isPlaying, nextIndex, repeatMode) = await MainActor.run {
            (state.duration, state.playbackState == .playing,
             Self.nextQueueIndex(after: state.currentIndex, count: state.queue.count, repeatMode: state.repeatMode),
             state.repeatMode)
        }
        guard isPlaying, crossfadeTask == nil, overlap == nil,
              let delay = Self.crossfadeDelay(
                  crossfadeDuration: crossfadeDuration,
                  remaining: duration - enginePosition,
                  hasNext: nextIndex != nil,
                  trackDuration: duration,
                  repeatOne: repeatMode == .one
              ) else { return }
        crossfadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.startCrossfade()
        }
    }

    /// What a crossfade would play next, or nil when it must not happen.
    private func crossfadePlan() async -> CrossfadePlan? {
        let disableForGapless = crossfadeConfig.disableForGapless
        guard crossfadeConfig.duration > 0 else { return nil }
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType }
        guard !PlayerService.isProblematicRoute(portTypes: outputs) else {
            Logger.crossfade.debug("skip — AirPlay route")
            return nil
        }
        #endif
        return await MainActor.run {
            guard state.playbackState == .playing, state.repeatMode != .one,
                  let current = state.currentTrack,
                  let serverId = serverService.state.activeServer?.id,
                  let nextIndex = Self.nextQueueIndex(
                      after: state.currentIndex, count: state.queue.count, repeatMode: state.repeatMode
                  ) else { return nil }
            let next = state.queue[nextIndex]
            if disableForGapless, Self.isGaplessPair(
                currentAlbumId: current.albumId,
                currentTrackNumber: current.trackNumber,
                nextAlbumId: next.albumId,
                nextTrackNumber: next.trackNumber
            ) {
                Logger.crossfade.debug("skip — gapless pair (track='\(current.title, privacy: .public)')")
                return nil
            }
            return CrossfadePlan(current: current, next: next, duration: state.duration, serverId: serverId)
        }
    }

    /// Starts the next track on the standby player while the current one keeps playing. If anything is
    /// in the way, the current track simply plays to its end and `handleEndOfTrack()` moves on.
    private func startCrossfade() async {
        guard overlap == nil, let incoming = decks.standby, let plan = await crossfadePlan() else { return }
        let source: MediaSource
        do {
            source = try await mediaResolver.resolve(songId: plan.next.id, serverId: plan.serverId)
        } catch {
            Logger.crossfade.info("skip — next track unavailable: \(error, privacy: .public)")
            return
        }
        let gain = await MainActor.run { replayGainSettings.config }
        await replayGainService?.apply(track: plan.next, config: gain, to: incoming)
        // The queue, the mode or the track may have changed during the awaits above.
        guard let latest = await crossfadePlan(),
              latest.current.id == plan.current.id, latest.next.id == plan.next.id else { return }
        // No await from here until the next track is started: a command that got the actor first has
        // cancelled this task, a later one acts on the new track.
        guard !Task.isCancelled, overlap == nil else { return }
        let outgoing = decks.active
        switch outgoing.player.state {
        case .playing, .running, .bufferring: break
        default: return
        }
        let remaining = max(0, latest.duration - enginePosition)
        let listen = currentListen
        crossfadeTask = nil
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        resetTrackAccumulator(isPlaying: true)
        overlap = CrossfadeOverlap(
            outgoing: outgoing,
            endsAt: .now + .seconds(remaining),
            volume: outgoing.player.volume
        )
        decks.swap()
        currentSource = source
        restartAfterStreamFailure = false
        pendingRestoreInfo = nil
        streamReconnectAttempts = 0
        lastStreamReconnectPosition = 0
        audioPlayer.volume = 0
        startEngine(source)
        startProgressTimer()
        startStreamStallWatchdog()
        startPositionSaveTimer()
        Logger.crossfade.info("overlap START '\(plan.current.title, privacy: .public)' → '\(plan.next.title, privacy: .public)' remaining=\(remaining, format: .fixed(precision: 2))s")

        let next = plan.next
        let isCurrent = await MainActor.run {
            // Another queue is being started, or playback was stopped: that one owns the state now.
            guard state.currentTrack?.id == plan.current.id, state.playbackState != .loading else { return false }
            let index = Self.nextQueueIndex(
                after: state.currentIndex, count: state.queue.count, repeatMode: state.repeatMode
            )
            if let index, state.queue[index].id == next.id {
                state.currentIndex = index
            } else if let index = state.queue.firstIndex(where: { $0.id == next.id }) {
                state.currentIndex = index
            }
            state.currentTrack = next
            state.duration = next.duration
            state.position = 0
            state.isPlaybackAvailable = true
            return true
        }
        await recordPlayback(
            of: plan.current, listen: listen, trackDuration: latest.duration, completed: true, trigger: "crossfade"
        )
        guard isCurrent else { return }
        enqueuePlaybackReport(.starting, track: next, position: 0)
        enqueuePlaybackReport(.playing, track: next, position: 0)
        await announcePlayingNow(song: next, source: source, serverId: plan.serverId)
        await publishTrackStart(song: next)
    }

    nonisolated static func crossfadeVolume(base: Float, progress: Double, phase: CrossfadePhase) -> Float {
        let p = max(0.0, min(1.0, progress))
        switch phase {
        case .fadeOut: return base * Float(cos(p * .pi / 2))
        case .fadeIn:  return base * Float(sin(p * .pi / 2))
        }
    }

    private func applyCrossfadeVolumes() {
        guard let overlap else { return }
        overlap.outgoing.player.volume = Self.crossfadeVolume(base: overlap.volume, progress: overlap.progress, phase: .fadeOut)
        audioPlayer.volume = Self.crossfadeVolume(base: overlap.volume, progress: overlap.progress, phase: .fadeIn)
    }

    /// Runs both fades over what is left of the previous track, from the moment the current one is heard.
    private func startCrossfadeRamp() {
        guard let overlap, overlap.ramp == nil else { return }
        let start = ContinuousClock.now
        let left = start.duration(to: overlap.endsAt) / .seconds(1)
        let duration = max(0.05, min(crossfadeConfig.duration, left))
        Logger.crossfade.info("overlap fades over \(duration, format: .fixed(precision: 2))s")
        self.overlap?.ramp = Task { [weak self] in
            while !Task.isCancelled {
                let progress = min(start.duration(to: .now) / .seconds(duration), 1)
                guard let self, await self.advanceCrossfade(to: progress) else { return }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    /// Returns false once the overlap is over.
    private func advanceCrossfade(to progress: Double) -> Bool {
        guard !Task.isCancelled, overlap != nil else { return false }
        overlap?.progress = progress
        applyCrossfadeVolumes()
        guard progress < 1 else {
            endCrossfade()
            return false
        }
        return true
    }

    #if os(iOS)
    /// Returns true for routes where crossfade volume ramping sounds wrong or causes artefacts.
    /// `.airPlay` is the initial entry; add `.bluetoothA2DP` or `.carAudio` here when needed.
    nonisolated static func isProblematicRoute(portTypes: [AVAudioSession.Port]) -> Bool {
        let problematic: Set<AVAudioSession.Port> = [.airPlay]
        return portTypes.contains(where: { problematic.contains($0) })
    }

    /// Returns true when the route outputs represent a personal listening device whose
    /// disconnection must auto-pause playback (never continue on the built-in speaker).
    /// Includes AirPlay/CarPlay so their disconnects keep today's pause behavior.
    nonisolated static func isPersonalAudioRoute(portTypes: [AVAudioSession.Port]) -> Bool {
        let personal: Set<AVAudioSession.Port> = [
            .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay, .carAudio
        ]
        return portTypes.contains(where: { personal.contains($0) })
    }
    #endif

    // MARK: - Play-time accumulator

    /// Closes the current play segment and adds its duration to the accumulator.
    /// Safe to call when paused (currentPlaySegmentStart == nil) — no-op in that case.
    private func finalizePlaySegment() {
        guard let start = currentPlaySegmentStart else { return }
        accumulatedPlayedSeconds += Date().timeIntervalSince(start)
        currentPlaySegmentStart = nil
    }

    /// Resets all per-track accumulator state for the next track.
    /// Call immediately after recordCurrentTrackPlayback() in every transition site.
    private func resetTrackAccumulator(isPlaying: Bool) {
        accumulatedPlayedSeconds = 0
        trackPlayStartDate = Date()
        currentPlaySegmentStart = isPlaying ? Date() : nil
        detector.reset()
    }

    // MARK: - Stats recording

    /// When the current track started, and how many seconds of it were heard so far.
    private var currentListen: (startDate: Date?, seconds: TimeInterval) {
        let segmentContrib = currentPlaySegmentStart.map { Date().timeIntervalSince($0) } ?? 0
        return (trackPlayStartDate, accumulatedPlayedSeconds + segmentContrib)
    }

    private func recordCurrentTrackPlayback(trigger: String = "unknown") async {
        let (song, trackDuration) = await MainActor.run { (state.currentTrack, state.duration) }
        guard let song else { return }
        await recordPlayback(
            of: song,
            listen: currentListen,
            trackDuration: trackDuration,
            completed: wasTrackCompletedNaturally,
            trigger: trigger
        )
    }

    private func recordPlayback(
        of song: DisplayableSong,
        listen: (startDate: Date?, seconds: TimeInterval),
        trackDuration: TimeInterval,
        completed: Bool,
        trigger: String
    ) async {
        guard let startDate = listen.startDate else { return }
        guard let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else { return }

        let durationListened = listen.seconds
        guard durationListened >= 30 else {
            Logger.player.debug("[STATS] Skip — durationListened=\(durationListened, format: .fixed(precision: 1))s < 30s for '\(song.title, privacy: .public)'")
            return
        }

        let dto = PlaybackEventDTO(
            trackId: song.id,
            trackTitle: song.title,
            albumId: song.albumId,
            albumTitle: song.albumName,
            artistId: song.artistId,
            artistName: song.artist ?? "",
            genre: song.genre,
            timestamp: startDate,
            durationListened: durationListened,
            trackDuration: trackDuration,
            wasCompleted: completed,
            serverId: serverId.uuidString
        )
        await statsService.recordPlayback(dto, trigger: trigger)
        let artistIdForLog = song.artistId ?? "nil"
        let durationForLog = String(format: "%.1f", durationListened)
        let trackDurationForLog = String(format: "%.1f", trackDuration)
        Logger.player.debug(
            "[STATS] Recorded: trigger=\(trigger, privacy: .public) trackId=\(song.id, privacy: .public) artistId=\(artistIdForLog, privacy: .public) durationListened=\(durationForLog, privacy: .public)s trackDuration=\(trackDurationForLog, privacy: .public)s startedAt=\(startDate, privacy: .public) completed=\(completed, privacy: .public)"
        )
    }

    // MARK: - End of track

    func handleEndOfTrack() async {
        guard !isRestoringSession else {
            Logger.player.warning("[END-OF-TRACK] suppressed — session restore in progress")
            return
        }
        guard !isHandlingEndOfTrack else {
            Logger.player.warning("[END-OF-TRACK] already handling — skipping duplicate")
            return
        }
        isHandlingEndOfTrack = true
        defer { isHandlingEndOfTrack = false }
        // A transcode is sent without a length, so a dropped connection can look like its end.
        let (position, duration) = await MainActor.run { (state.position, state.duration) }
        if duration - position > 10, await reconnectTranscodedStream(maxAttempts: 1) { return }
        let repeatMode = await MainActor.run { state.repeatMode }
        if repeatMode == .one {
            // Record this completed listen, then restart the same track.
            wasTrackCompletedNaturally = true
            await recordCurrentTrackPlayback(trigger: "repeat_one")
            wasTrackCompletedNaturally = false
            resetTrackAccumulator(isPlaying: true)
            if let source = currentSource {
                // Repeat-one may have been turned on after a crossfade was scheduled.
                endCrossfade()
                audioPlayer.volume = restoredVolume
                startEngine(source)
            }
        } else {
            // Signal natural completion — recordCurrentTrackPlayback() reads this in startPlayback().
            wasTrackCompletedNaturally = true
            do {
                try await skipToNext()
            } catch {
                Logger.player.error("[TRANSITION] handleEndOfTrack: skipToNext() failed: \(error, privacy: .public)")
            }
        }
    }

    /// The last track of the queue ended naturally with repeat off. Stop cleanly AT THE END — no wrap, and no
    /// muted "parking" play of track 1 (that muted play, plus its mute→pause race, was the phantom: a leaked
    /// audio fragment / RCC churn). The queue + current index/track are kept and the position is parked at the
    /// end; `stoppedAtEndOfQueue` makes `resume()` restart the queue from track 0 (option a).
    private func pauseAtEndOfQueue() async {
        // Record the last track's completion (it ended naturally), then reset the accumulators.
        await recordCurrentTrackPlayback(trigger: "end_of_queue")
        wasTrackCompletedNaturally = false
        accumulatedPlayedSeconds = 0
        currentPlaySegmentStart = nil
        trackPlayStartDate = nil

        endCrossfade()
        stopProgressTimer()
        stopPositionSaveTimer()
        // The engine is at EOF — stop it (NO parking play) and release the session.
        audioPlayer.stop()
        #if os(iOS)
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        pendingRestoreInfo = nil
        stoppedAtEndOfQueue = true

        Logger.player.info("[PLAYBACK] End of queue (repeat off) — stopped cleanly at end; resume restarts from track 0")

        let duration = await MainActor.run { state.duration }
        await MainActor.run {
            state.playbackState = .paused
            state.position = duration   // park at the very end of the still-selected last track
        }
        await pushPositionSnapshot(rate: 0)
        await saveSession()

        let endTrack = await MainActor.run { state.currentTrack }
        if let endTrack {
            enqueuePlaybackReport(.stopped, track: endTrack, position: duration)
        }
        if let ws = widgetSyncService {
            Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: false, currentSong: endTrack) }
        }
    }

    // MARK: - Engine access

    /// Starts `source`, a transcoded stream at `position`. Any other source starts at 0.
    private func startEngine(_ source: MediaSource, at position: Double = 0) {
        cancelStreamReconnect()
        pendingStreamPosition = nil
        guard case .transcodedStream(let url, let headers, let format) = source,
              // AudioStreaming's own output format. It converts rendered frames to seconds with it.
              let outputFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true
              ) else {
            streamStartOffset = 0
            audioPlayer.play(url: source.url, headers: source.customHeaders)
            return
        }
        // `timeOffset` takes whole seconds.
        let start = Int(max(0, position))
        streamStartOffset = Double(start)
        let stream = TranscodedStreamSource(
            url: TranscodedStreamSource.url(url, startingAt: start),
            headers: headers,
            format: format,
            queue: audioPlayer.sourceQueue
        )
        audioPlayer.play(source: stream, entryId: UUID().uuidString, format: outputFormat)
    }

    /// Position in the track, whatever the engine is playing it from.
    private var enginePosition: Double {
        pendingStreamPosition ?? streamStartOffset + audioPlayer.progress
    }

    private var isEngineSeekable: Bool {
        currentSource?.isTranscodedStream == true || audioPlayer.isSeekable
    }

    private func seekEngine(to position: Double) async {
        guard let source = currentSource, source.isTranscodedStream else {
            audioPlayer.seek(to: position)
            return
        }
        if await MainActor.run(body: { state.playbackState == .playing }) {
            startEngine(source, at: position)
        } else {
            pendingStreamPosition = position
        }
    }

    private func cancelStreamReconnect() {
        streamReconnectTask?.cancel()
        streamReconnectTask = nil
    }

    /// A transcoded stream that breaks off cannot be continued, only started again further in.
    /// Returns false when the failure should be reported: another source, or no progress after
    /// several attempts. The engine reports one failure twice, hence the running-task check.
    private func reconnectTranscodedStream(maxAttempts: Int = 5) async -> Bool {
        guard let source = currentSource, source.isTranscodedStream else { return false }
        guard streamReconnectTask == nil, pendingStreamPosition == nil else { return true }

        // Not the engine's own progress, which is already reset when the stream ended early.
        let position = await MainActor.run { state.position }
        guard streamReconnectTask == nil else { return true }
        if position > lastStreamReconnectPosition + 10 { streamReconnectAttempts = 0 }
        guard streamReconnectAttempts < maxAttempts else { return false }
        streamReconnectAttempts += 1
        lastStreamReconnectPosition = position
        let delay = Duration.seconds(1 << (streamReconnectAttempts - 1))
        Logger.player.warning("[PLAYER] Transcoded stream broke off at \(position, format: .fixed(precision: 1))s — attempt \(self.streamReconnectAttempts) in \(delay, privacy: .public)")
        streamReconnectTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            if await MainActor.run(body: { state.playbackState == .playing }) {
                guard !Task.isCancelled else { return }
                startEngine(source, at: position)
            } else {
                guard !Task.isCancelled else { return }
                streamReconnectTask = nil
                pendingStreamPosition = position
            }
        }
        return true
    }

    // MARK: - Delegate callbacks

    /// The player that is fading out reports too, and none of it concerns the current track.
    func engineDidFinishTrack(on playerId: ObjectIdentifier) async {
        if decks.isActive(playerId) {
            await handleEndOfTrack()
        } else if let overlap, overlap.ramp == nil, ObjectIdentifier(overlap.outgoing.player) == playerId {
            // Over before the current track was heard: nothing left to fade.
            endCrossfade()
        }
    }

    func engineStateChanged(_ newState: AudioPlayerState, on playerId: ObjectIdentifier) async {
        guard decks.isActive(playerId) else { return }
        await handleAudioStateChanged(newState)
    }

    func engineFailed(_ error: AudioPlayerError, on playerId: ObjectIdentifier) async {
        guard decks.isActive(playerId) else { return }
        await handleAudioError(error)
    }

    /// Called when the current track's AudioPlayer changes state.
    private func handleAudioStateChanged(_ newState: AudioPlayerState) async {
        switch newState {
        case .playing:
            startCrossfadeRamp()
            guard let info = pendingRestoreInfo else { break }
            pendingRestoreInfo = nil
            // Seek while engine is running — processSource() is a no-op when paused.
            // Skip if stream is not seekable (Ogg Vorbis, live radio) or position is at start.
            if isEngineSeekable && info.seekTime > 1 {
                await seekEngine(to: info.seekTime)
            }
            guard info.pause else {
                isRestoringSession = false
                break
            }
            // Give processSeekTime() 150 ms to clear the render buffer and reopen
            // the HTTP connection at the correct byte offset before pausing.
            // Stored so resume() can cancel the deferred pause via task.cancel().
            restorePauseTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self.restorePauseTask = nil
                self.audioPlayer.pause()
                self.audioPlayer.volume = self.restoredVolume
                self.isMutedForRestore = false
                await MainActor.run { self.state.playbackState = .paused }
                self.stopProgressTimer()
                self.isRestoringSession = false
                Logger.player.info("[RESTORE] seek landed — paused at \(self.audioPlayer.progress, format: .fixed(precision: 1))s")
            }
        case .error:
            if await reconnectTranscodedStream() { return }
            Logger.player.error("[PLAYER] AudioStreaming entered error state")
            let isLive = await MainActor.run { state.isLiveStream }
            if isLive {
                let name = await MainActor.run { state.currentRadio?.name ?? "" }
                await handleLiveStreamFailure(stationName: name, error: nil)
            } else {
                await MainActor.run { state.playbackState = .error(.timeout) }
            }
        default:
            break
        }
    }

    /// Called when the current track's AudioPlayer fails.
    private func handleAudioError(_ error: AudioPlayerError) async {
        if await reconnectTranscodedStream() { return }
        Logger.player.error("[PLAYER] AudioStreaming unexpected error: \(error.localizedDescription, privacy: .public)")
        let isLive = await MainActor.run { state.isLiveStream }
        if isLive {
            let name = await MainActor.run { state.currentRadio?.name ?? "" }
            await handleLiveStreamFailure(stationName: name, error: nil)
        } else if case .networkError = error, case .stream = currentSource {
            await handleStreamFailure(reason: "network error")
        } else {
            await MainActor.run { state.playbackState = .error(.timeout) }
        }
    }

    // MARK: - Next track artwork pre-load

    private func preloadNextTrackArtwork() {
        Task {
            let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
            let nextIndex = currentIndex + 1
            guard nextIndex < queue.count else { return }
            let nextTrack = queue[nextIndex]
            await artworkImageCache.load(coverArtId: nextTrack.coverArtId ?? nextTrack.id)
        }
    }

    // MARK: - Artwork / NowPlaying helpers

    private func resolveArtworkURL(for song: DisplayableSong) async -> URL? {
        guard let client = try? await serverService.makeSwiftSonicClient() else { return nil }
        let artId = song.coverArtId ?? song.id
        return client.coverArtURL(id: artId, size: 600)
    }

    // MARK: - Cache download helpers

    /// Downloads the track from its stream URL and stores it in AudioStreamCache.
    /// Uses URLSession.download for disk-streaming efficiency (temp file → read → store).
    private func downloadAndCache(
        songId: String,
        serverId: UUID,
        streamURL: URL,
        customHeaders: [String: String],
        using session: URLSession
    ) async throws {
        var request = URLRequest(url: streamURL)
        for (key, value) in customHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (tempURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            struct CacheDownloadError: Error, Sendable { let statusCode: Int }
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw CacheDownloadError(statusCode: code)
        }

        // Never commit a poisoned payload (Subsonic error-as-200 envelope, empty or
        // truncated body) — a broken cache file plays as silence through FileAudioSource.
        try AudioResponseValidator.validate(fileAt: tempURL, response: response, songId: songId, logger: Logger.cache)

        let data = try Data(contentsOf: tempURL)
        let ext = streamURL.pathExtension
        let mimeType = response.mimeType ?? (ext.isEmpty ? "audio/mpeg" : "audio/\(ext)")

        _ = try await audioStreamCache.store(
            data: data,
            forSongId: songId,
            serverId: serverId,
            mimeType: mimeType
        )

        Logger.player.info("Cached '\(songId, privacy: .public)' from stream (\(data.count) bytes, \(mimeType, privacy: .public))")
    }

    // MARK: - NowPlaying position push

    /// Enqueues a best-effort server report while preserving local playback responsiveness and event order.
    private func enqueuePlaybackReport(
        _ state: PlaybackReportState,
        track: DisplayableSong,
        position: TimeInterval
    ) {
        let previous = playbackReportTask
        let positionMs = Self.playbackReportPositionMilliseconds(position)
        playbackReportTask = Task { [libraryService] in
            _ = await previous?.result
            await libraryService.reportPlayback(songId: track.id, positionMs: positionMs, state: state)
        }
    }

    nonisolated static func playbackReportPositionMilliseconds(_ position: TimeInterval) -> Int {
        guard position.isFinite else { return 0 }
        let milliseconds = max(0, position * 1000)
        guard milliseconds < Double(Int.max) else { return Int.max }
        return Int(milliseconds.rounded())
    }

    /// Pushes a position-only snapshot when track metadata hasn't changed (pause/resume/seek).
    private func pushPositionSnapshot(rate: Float? = nil) async {
        let (track, isLiveStream, position, playbackState, duration) = await MainActor.run {
            (state.currentTrack, state.isLiveStream, state.position, state.playbackState, state.duration)
        }

        let resolvedRate: Float
        if let rate {
            resolvedRate = rate
        } else if case .playing = playbackState {
            resolvedRate = 1.0
        } else {
            resolvedRate = 0.0
        }

        guard let track else {
            // A radio has no track, position or duration, but its pause and resume must still reach
            // the lock screen: without the rate, a paused radio keeps showing as playing.
            if isLiveStream {
                await nowPlayingService?.pushPlaybackRate(resolvedRate)
            }
            return
        }

        let clampedPosition = duration > 0 ? min(position, duration) : position
        let snapshot = NowPlayingSnapshot(
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            duration: duration,
            position: clampedPosition,
            playbackRate: resolvedRate,
            artworkURL: nil,
            artworkHeaders: [:],
            coverArtId: nil,
            isLiveStream: false,
            radioStationName: nil,
            songId: track.id
        )
        await nowPlayingService?.update(with: snapshot)
    }

    /// Called from the progress timer to keep MPNowPlayingInfoCenter in sync.
    /// Guards ensure we only push during live playback — not during transitions, live streams,
    /// or when elapsed is out of range — so we never send a stale or impossible position.
    private func periodicNowPlayingPush(elapsed: TimeInterval) async {
        let (playbackState, duration, isLiveStream, hasTrack) = await MainActor.run {
            (state.playbackState, state.duration, state.isLiveStream, state.currentTrack != nil)
        }
        guard case .playing = playbackState, !isLiveStream, hasTrack else { return }
        guard elapsed >= 0, duration > 0, elapsed <= duration else { return }
        await nowPlayingService?.pushPosition(elapsed: elapsed, rate: 1.0, duration: duration)
    }

    // nonisolated: safe — only called during app termination
    nonisolated func stopAudioEngineSync() {
        for deck in decks.all { deck.player.stop() }
    }
}

// MARK: - iOS Audio Session

#if os(iOS)
extension PlayerService {
    /// Posts the `.playback` category on the shared session and reports whether it took.
    ///
    /// No options are passed, deliberately. `.playback` already routes to AirPlay and to
    /// Bluetooth A2DP implicitly, and `.allowBluetoothHFP` is only legal with `.playAndRecord`
    /// or `.record` — passing it with `.playback` makes the call fail with OSStatus -50 on every
    /// device, which left the session unconfigured and re-attempted on every track transition.
    ///
    /// Does NOT activate the session: activation with `.playback` interrupts any other app's
    /// audio, which must not happen merely because Cassette launched.
    nonisolated static func postPlaybackCategory() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback)
            AudioSessionLog.log("[SESSION] setCategory ok \(AudioSessionLog.sessionSummary(session))")
            return true
        } catch {
            AudioSessionLog.log("[SESSION] setCategory FAILED \(AudioSessionLog.describe(error: error)) \(AudioSessionLog.sessionSummary(session))")
            return false
        }
    }

    func configureAudioSessionIfNeeded() {
        do {
            let session = AVAudioSession.sharedInstance()
            // Normally a no-op: the category is posted once in `init` before the engine is built.
            // Kept as a retry path for the rare case where that early call failed.
            if !audioSessionConfigured {
                audioSessionConfigured = Self.postPlaybackCategory()
            }
            // Always call setActive(true) — iOS may have deactivated the session during a
            // background interruption (phone call, Siri, other audio app) even after a
            // successful initial setup. Without this, resume() silently fails on the lock screen.
            do {
                try session.setActive(true)
            } catch {
                AudioSessionLog.log("[SESSION] setActive(true) FAILED origin=\(PlaybackCommandOrigin.current.rawValue) interruptionOpen=\(diagnosticInterruptionOpen) \(AudioSessionLog.describe(error: error)) \(AudioSessionLog.activitySummary(session))")
                throw error
            }
            AudioSessionLog.log("[SESSION] setActive(true) ok origin=\(PlaybackCommandOrigin.current.rawValue) interruptionOpen=\(diagnosticInterruptionOpen) \(AudioSessionLog.activitySummary(session))")
        } catch let error as NSError {
            if error.code == -50 {
                // Code=-50 on setActive: the session is momentarily busy (a route change or
                // another app releasing it) — retry after a short delay.
                Logger.player.warning("AVAudioSession setActive Code=-50, retrying in 0.5s")
                sessionActivationRetryTask = Task {
                    try? await Task.sleep(for: .seconds(0.5))
                    guard !Task.isCancelled else { return }
                    do {
                        try AVAudioSession.sharedInstance().setActive(true)
                        AudioSessionLog.log("[SESSION] -50 retry setActive(true) ok — engine not restarted by the retry")
                    } catch {
                        AudioSessionLog.log("[SESSION] -50 retry setActive(true) FAILED \(AudioSessionLog.describe(error: error))")
                    }
                }
            } else {
                Logger.player.error("Failed to configure AVAudioSession: \(error, privacy: .public)")
            }
        }
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                let seq = AudioSessionLog.nextSequence()
                AudioSessionLog.log("[RECV #\(seq)] interruption \(AudioSessionLog.describeInterruption(notification.userInfo))")
                Task { await self.handleAudioSessionInterruption(notification, seq: seq) }
            }
        }
        if routeChangeObserver == nil {
            routeChangeObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                let seq = AudioSessionLog.nextSequence()
                // Logged before the guard so an unparseable reason is visible instead of silently dropped.
                AudioSessionLog.log("[RECV #\(seq)] route \(AudioSessionLog.describeRouteChange(notification.userInfo)) \(AudioSessionLog.activitySummary())")
                guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let changeReason = AVAudioSession.RouteChangeReason(rawValue: reason) else { return }
                // AVAudioSessionRouteDescription is not Sendable — extract the previous
                // route's port types here on the main queue before hopping to the actor.
                let previousOutputs = (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                    as? AVAudioSessionRouteDescription)?.outputs.map(\.portType) ?? []
                Task { await self.handleRouteChange(changeReason, previousOutputs: previousOutputs, seq: seq) }
            }
        }
        // Diagnostics only (AudioSessionLog): these log and never react. Media-services resets would explain a
        // player that stays dead; the iOS 27 notifications replace the interruption one we rely on.
        if diagnosticObservers.isEmpty {
            var names = AudioSessionLog.observedOnlyNotificationNames
            if #available(iOS 27.0, *) {
                names += AudioSessionLog.iOS27SessionNotificationNames
            }
            diagnosticObservers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                    AudioSessionLog.log("[OBSERVED #\(AudioSessionLog.nextSequence())] \(AudioSessionLog.describeObservedOnly(notification)) \(AudioSessionLog.activitySummary())")
                }
            }
        }
    }

    // internal: accessible from tests via @testable import
    func handleAudioSessionInterruption(_ notification: Notification, seq: Int = 0) async {
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            AudioSessionLog.log("[INTERRUPTION #\(seq)] unparseable type — ignored")
            return
        }

        switch type {
        case .began:
            // Record route-disconnect interruptions (AirPods in case) before any early
            // return — .ended must never auto-resume those onto the built-in speaker.
            interruptionWasRouteDisconnect = (notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionReason.init(rawValue:)) == .routeDisconnected
            diagnosticInterruptionOpen = true
            // Same single MainActor hop as before; the extra fields only feed the diagnostic line.
            let (playbackState, hasTrack, hasRadio) = await MainActor.run {
                (state.playbackState, state.currentTrack != nil, state.currentRadio != nil)
            }
            let isPlaying = playbackState == .playing
            AudioSessionLog.log("[INTERRUPTION #\(seq)] began reason=\(AudioSessionLog.describe(interruptionReason: notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt)) routeDisconnectFlag=\(interruptionWasRouteDisconnect) playbackState=\(playbackState) track=\(hasTrack) radio=\(hasRadio) engine=\(audioPlayer.state) engineRunning=\(audioPlayer.isEngineRunning) \(AudioSessionLog.activitySummary()) → \(isPlaying ? "pausing" : "early return: not playing, nothing paused")")
            guard isPlaying else { return }
            // Cancel any active crossfade before the OS steals audio focus.
            endCrossfade()
            audioPlayer.pause()
            await MainActor.run { state.playbackState = .paused }
            stopProgressTimer()
            // Same rate 0 as pause(): without it the lock screen, and a car's screen, keep showing
            // "playing", and the first press on play is spent sending a pause.
            await pushPositionSnapshot(rate: 0.0)
            await saveSession()
            let pauseTrack = await MainActor.run { state.currentTrack }
            if let ws = widgetSyncService {
                Task { [weak ws] in await ws?.onPlayStateChanged(isPlaying: false, currentSong: pauseTrack) }
            }
            Logger.player.info("[INTERRUPTION] began — paused playback")
            AudioSessionLog.log("[INTERRUPTION #\(seq)] began — paused engine=\(audioPlayer.state) engineRunning=\(audioPlayer.isEngineRunning) now-playing rate=0 pushed")

        case .ended:
            let shouldResume = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .flatMap { AVAudioSession.InterruptionOptions(rawValue: $0) }
                .map { $0.contains(.shouldResume) } ?? false
            let wasRouteDisconnect = interruptionWasRouteDisconnect
            interruptionWasRouteDisconnect = false
            let beganSeen = diagnosticInterruptionOpen
            diagnosticInterruptionOpen = false
            Logger.player.info("[INTERRUPTION] ended — shouldResume=\(shouldResume, privacy: .public) routeDisconnect=\(wasRouteDisconnect, privacy: .public)")
            AudioSessionLog.log("[INTERRUPTION #\(seq)] ended options=\(AudioSessionLog.describe(interruptionOptions: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)) shouldResume=\(shouldResume) routeDisconnectFlag=\(wasRouteDisconnect) beganSeen=\(beganSeen) engine=\(audioPlayer.state) engineRunning=\(audioPlayer.isEngineRunning) \(AudioSessionLog.activitySummary()) → \(shouldResume && !wasRouteDisconnect ? "resume()" : shouldResume ? "stay paused: route-disconnect flag" : "stay paused: no shouldResume")")
            if shouldResume && !wasRouteDisconnect {
                await PlaybackCommandOrigin.$current.withValue(.interruption) {
                    await resume()
                }
            } else {
                Logger.player.info("[INTERRUPTION] ended — staying paused")
            }

        @unknown default:
            AudioSessionLog.log("[INTERRUPTION #\(seq)] unknown type \(typeValue) — ignored")
        }
    }

    // internal: accessible from tests via @testable import
    func handleRouteChange(
        _ reason: AVAudioSession.RouteChangeReason,
        previousOutputs: [AVAudioSession.Port] = [],
        seq: Int = 0
    ) async {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            .map { $0.portType.rawValue }
            .joined(separator: ",")
        Logger.player.info("[ROUTE] routeChange reason=\(reason.logDescription, privacy: .public) outputs=[\(outputs, privacy: .public)]")
        AudioSessionLog.log("[ROUTE #\(seq)] reason=\(AudioSessionLog.describe(routeChangeReason: reason.rawValue)) previous=\(AudioSessionLog.describe(ports: previousOutputs.map(\.rawValue))) interruptionOpen=\(diagnosticInterruptionOpen) engine=\(audioPlayer.state) \(AudioSessionLog.activitySummary())")

        switch reason {
        case .oldDeviceUnavailable:
            // Personal listening device went away (AirPods in case, headphones unplugged).
            // Do NOT gate on .playing — the routeDisconnected interruption (iOS 17+) may
            // already have flipped playbackState to .paused while the engine and session
            // are still primed to resume on the speaker. pause() is idempotent and also
            // deactivates the session, which is what actually prevents speaker playback.
            guard previousOutputs.isEmpty
                || PlayerService.isPersonalAudioRoute(portTypes: previousOutputs) else {
                AudioSessionLog.log("[ROUTE #\(seq)] → no pause: previous route is not a personal device")
                break
            }
            // Same single MainActor hop as before; the extra fields only feed the diagnostic line.
            let (hasActiveTrack, hasTrack, hasRadio, playbackState) = await MainActor.run {
                (state.currentTrack != nil && state.playbackState != .idle,
                 state.currentTrack != nil, state.currentRadio != nil, state.playbackState)
            }
            AudioSessionLog.log("[ROUTE #\(seq)] → \(hasActiveTrack ? "pause()" : "no pause: no active track") track=\(hasTrack) radio=\(hasRadio) playbackState=\(playbackState)")
            if hasActiveTrack {
                await PlaybackCommandOrigin.$current.withValue(.route) {
                    await pause()
                }
            }

        case .newDeviceAvailable, .routeConfigurationChange:
            // do/catch instead of try? only to log the outcome; the error is still ignored.
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                AudioSessionLog.log("[ROUTE #\(seq)] → setActive(true) ok interruptionOpen=\(diagnosticInterruptionOpen)")
            } catch {
                AudioSessionLog.log("[ROUTE #\(seq)] → setActive(true) FAILED interruptionOpen=\(diagnosticInterruptionOpen) \(AudioSessionLog.describe(error: error))")
            }

        default:
            AudioSessionLog.log("[ROUTE #\(seq)] → ignored")
        }
    }
}
#endif

// MARK: - AudioStreamingDelegate

/// Bridges AudioPlayerDelegate callbacks (dispatched on main via asyncOnMain) to PlayerService (actor).
nonisolated final class AudioStreamingDelegate: AudioPlayerDelegate, @unchecked Sendable {
    weak var service: PlayerService?

    func audioPlayerDidStartPlaying(player: AudioPlayer, with entryId: AudioEntryId) {}

    func audioPlayerDidFinishBuffering(player: AudioPlayer, with entryId: AudioEntryId) {}

    func audioPlayerStateChanged(
        player: AudioPlayer,
        with newState: AudioPlayerState,
        previous: AudioPlayerState
    ) {
        AudioSessionLog.log("[ENGINE] \(previous) → \(newState) engineRunning=\(player.isEngineRunning)")
        // [DIAG] Correlate with [NET-COVER] logs: underrun while cover fetches are in flight
        // confirms bandwidth starvation; underrun with no concurrent covers points elsewhere.
        if newState == .bufferring && previous == .playing {
            Logger.player.warning("[NET-AUDIO] buffer underrun — state: playing → bufferring")
        }
        guard let service else { return }
        let playerId = ObjectIdentifier(player)
        Task { await service.engineStateChanged(newState, on: playerId) }
    }

    func audioPlayerDidFinishPlaying(
        player: AudioPlayer,
        entryId: AudioEntryId,
        stopReason: AudioPlayerStopReason,
        progress: Double,
        duration: Double
    ) {
        AudioSessionLog.log("[ENGINE] finished stopReason=\(stopReason) progress=\(progress)s duration=\(duration)s")
        // Only natural completions (eof) trigger end-of-track handling.
        // User-initiated play() or stop() arrive with .userAction / .none.
        guard let service, stopReason == .eof else { return }
        let playerId = ObjectIdentifier(player)
        Task { await service.engineDidFinishTrack(on: playerId) }
    }

    func audioPlayerUnexpectedError(player: AudioPlayer, error: AudioPlayerError) {
        AudioSessionLog.log("[ENGINE] unexpected error \(error) state=\(player.state) engineRunning=\(player.isEngineRunning)")
        guard let service else { return }
        let playerId = ObjectIdentifier(player)
        Task { await service.engineFailed(error, on: playerId) }
    }

    func audioPlayerDidCancel(player: AudioPlayer, queuedItems: [AudioEntryId]) {}

    func audioPlayerDidReadMetadata(player: AudioPlayer, metadata: [String: String]) {}
}

// MARK: - iOS logging helpers (file-private)

#if os(iOS)
private extension AVAudioSession.RouteChangeReason {
    nonisolated var logDescription: String {
        switch self {
        case .unknown: return "unknown"
        case .newDeviceAvailable: return "newDeviceAvailable"
        case .oldDeviceUnavailable: return "oldDeviceUnavailable"
        case .categoryChange: return "categoryChange"
        case .override: return "override"
        case .wakeFromSleep: return "wakeFromSleep"
        case .noSuitableRouteForCategory: return "noSuitableRouteForCategory"
        case .routeConfigurationChange: return "routeConfigurationChange"
        @unknown default: return "unknown(\(rawValue))"
        }
    }
}
#endif
