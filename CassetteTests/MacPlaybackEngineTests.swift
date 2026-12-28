// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

#if os(macOS)
import AudioStreaming
import Foundation
import Testing
@testable import Cassette

@Suite("MacPlaybackEngine")
struct MacPlaybackEngineTests {
    @Test("No ReplayGain leaves the volume untouched")
    func neutralGain() {
        #expect(MacPlaybackEngine.effectiveVolume(0.4, replayGain: 0) == 0.4)
    }

    @Test("Negative ReplayGain lowers the volume")
    func negativeGain() {
        #expect(abs(MacPlaybackEngine.effectiveVolume(1, replayGain: -6) - 0.501) < 0.001)
    }

    @Test("Positive ReplayGain uses the headroom, then stops at full volume")
    func positiveGain() {
        #expect(abs(MacPlaybackEngine.effectiveVolume(0.25, replayGain: 6) - 0.499) < 0.001)
        #expect(MacPlaybackEngine.effectiveVolume(0.8, replayGain: 6) == 1)
    }

    @Test("Pause, resume and seek are no-ops before anything has played")
    func idleTransport() {
        let engine = MacPlaybackEngine(configuration: .default)
        engine.resume()
        engine.pause()
        engine.seek(to: 30)
        #expect(engine.state == .ready)
        #expect(engine.progress == 0)
        #expect(engine.duration == 0)
    }

    @Test("Pausing while the track is still loading sticks, and stop ends it")
    func pauseWhileLoading() {
        let engine = MacPlaybackEngine(configuration: .default)
        engine.play(url: URL(fileURLWithPath: "/dev/null"), headers: [:])
        engine.seek(to: 12)
        #expect(engine.progress == 12)
        engine.pause()
        #expect(engine.state == .paused)
        engine.stop()
        #expect(engine.state == .stopped)
        #expect(engine.progress == 0)
    }
}
#endif
