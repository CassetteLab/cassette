// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI
import SwiftSonic

@Observable
@MainActor
final class LyricsViewModel {
    private let lyricsService: LyricsService
    private let playerService: any PlayerServiceProtocol
    private let playerState: PlayerState
    /// Readable so the view can tell one song's view model from the next: a new instance arrives
    /// without the view appearing again, and that difference is what has to be noticed.
    let songId: String
    private let serverId: UUID

    private(set) var state: State = .loading
    private(set) var currentLineIndex: Int?
    private(set) var availableLanguages: [String] = []
    var selectedLanguage: String?
    var autoScrollEnabled: Bool = true
    private(set) var isUserScrolling: Bool = false

    private var lyricsList: LyricsList?
    private var trackingTimer: Timer?
    /// The pending auto-scroll resume. Exposed so a caller can await the reset rather than
    /// wait out `resumeDelay` and hope the continuation has been scheduled.
    private(set) var resumeTask: Task<Void, Never>?

    /// How long after the user stops scrolling before auto-scroll resumes. Injected so tests
    /// exercise the behaviour without spending the real delay.
    private let resumeDelay: Duration
    private var isShown = false

    nonisolated enum State: Equatable {
        case loading
        case loaded(StructuredLyrics)
        case empty
        case unsupported
        case error(String)
    }

    init(
        songId: String,
        serverId: UUID,
        lyricsService: LyricsService,
        playerService: any PlayerServiceProtocol,
        playerState: PlayerState,
        resumeDelay: Duration = .seconds(3)
    ) {
        self.songId = songId
        self.serverId = serverId
        self.lyricsService = lyricsService
        self.playerService = playerService
        self.playerState = playerState
        self.resumeDelay = resumeDelay
    }

    // MARK: - Load

    func load() async {
        state = .loading
        do {
            let list = try await lyricsService.fetchLyrics(forSongId: songId, serverId: serverId)
            lyricsList = list
            applyCurrentLanguage()
        } catch LyricsError.notSupportedByServer {
            state = .unsupported
        } catch LyricsError.notFound {
            state = .empty
        } catch let error as LyricsError {
            state = .error(networkErrorMessage(from: error))
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    // MARK: - Line tracking

    func update(elapsedMs: Int) {
        guard case .loaded(let structured) = state, structured.synced else {
            currentLineIndex = nil
            return
        }
        let adjustedMs = elapsedMs - structured.offset
        var newIndex: Int? = nil
        for (index, line) in structured.line.enumerated() {
            guard let start = line.start else { continue }
            if start <= adjustedMs {
                newIndex = index
            } else {
                break
            }
        }
        if newIndex != currentLineIndex {
            currentLineIndex = newIndex
        }
    }

    // MARK: - Seek

    func userTapped(lineIndex: Int) {
        guard case .loaded(let structured) = state, structured.synced else { return }
        guard lineIndex < structured.line.count else { return }
        guard let startMs = structured.line[lineIndex].start else { return }
        let targetSeconds = TimeInterval(startMs + structured.offset) / 1000.0
        Task { [weak self] in
            await self?.playerService.seek(to: targetSeconds)
        }
    }

    // MARK: - Auto-scroll

    func userStartedScrolling() {
        isUserScrolling = true
        resumeTask?.cancel()
        resumeTask = Task { [weak self, resumeDelay] in
            try? await Task.sleep(for: resumeDelay)
            guard !Task.isCancelled else { return }
            self?.isUserScrolling = false
        }
    }

    func userStoppedScrolling() {
        userStartedScrolling()
    }

    // MARK: - Language selection

    func selectLanguage(_ lang: String) {
        guard selectedLanguage != lang else { return }
        selectedLanguage = lang
        currentLineIndex = nil
        applyCurrentLanguage()
    }

    // MARK: - Timer lifecycle

    /// True while playback is playing. Exposed so the lyrics view can reconcile tracking on play/pause.
    var isPlaying: Bool { playerState.playbackState == .playing }

    private var hasSyncedLyrics: Bool {
        if case .loaded(let structured) = state { return structured.synced }
        return false
    }

    /// Called when the lyrics view appears/disappears. The auto-scroll resume task is torn down on hide.
    func setVisible(_ visible: Bool) {
        isShown = visible
        if !visible {
            resumeTask?.cancel()
            resumeTask = nil
        }
        reconcileTracking()
    }

    /// Single source of truth for the 10 Hz line-tracking timer: it runs ONLY while the lyrics are
    /// visible AND playback is playing AND the current lyrics are time-synced. The timer is never started
    /// at init; it is torn down the instant any condition goes false (hide, pause, unsynced) so a paused or
    /// hidden player does no per-tick work. Idempotent — safe to call on any condition change.
    func reconcileTracking() {
        if isShown && isPlaying && hasSyncedLyrics {
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        guard trackingTimer == nil else { return }
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.update(elapsedMs: Int(self.playerState.position * 1000))
            }
        }
    }

    private func stopTimer() {
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    // MARK: - Translations

    /// Lines that share a timestamp are one line and its translation: they become a single one, the
    /// translation under the original. Left apart, only the last of them was ever highlighted.
    nonisolated static func mergingTranslations(in lyrics: StructuredLyrics) -> StructuredLyrics {
        guard lyrics.synced else { return lyrics }
        var lines: [Line] = []
        for line in lyrics.line {
            if let start = line.start, let last = lines.last, last.start == start {
                let texts = [last.value, line.value].filter { !$0.isEmpty }
                lines[lines.count - 1] = Line(value: texts.joined(separator: "\n"), start: start)
            } else {
                lines.append(line)
            }
        }
        guard lines.count != lyrics.line.count else { return lyrics }
        return StructuredLyrics(
            lang: lyrics.lang, synced: true, line: lines,
            displayArtist: lyrics.displayArtist, displayTitle: lyrics.displayTitle, offset: lyrics.offset
        )
    }

    // MARK: - Private helpers

    private func applyCurrentLanguage() {
        guard let list = lyricsList else { return }
        var seen = Set<String>()
        availableLanguages = list.structuredLyrics
            .compactMap { $0.lang }
            .filter { seen.insert($0).inserted }
        let best = lyricsService.selectBestLanguage(from: list, preferred: selectedLanguage)
        currentLineIndex = nil
        state = best.map { .loaded(Self.mergingTranslations(in: $0)) } ?? .empty
        // Lyrics (and their synced-ness) just changed — start the timer if it should now run.
        reconcileTracking()
    }

    private func networkErrorMessage(from error: LyricsError) -> String {
        if case .networkError(let msg) = error { return msg }
        return error.localizedDescription
    }
}
