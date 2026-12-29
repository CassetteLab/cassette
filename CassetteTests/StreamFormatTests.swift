// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Testing
@testable import Cassette

@Suite("Streaming quality")
struct StreamFormatTests {
    @Test("Automatic leaves the request as it was before the setting existed")
    func automaticAddsNoParameters() {
        #expect(StreamFormat.automatic.subsonicFormat == nil)
        #expect(StreamFormat.automatic.subsonicMaxBitRate == nil)
        #expect(!StreamFormat.automatic.isTranscode)
    }

    @Test("Original asks for the raw file and stays seekable by byte range")
    func originalIsRaw() {
        #expect(StreamFormat.original.subsonicFormat == "raw")
        #expect(!StreamFormat.original.isTranscode)
    }

    @Test("Each transcode names its format and bitrate", arguments: [
        (StreamFormat.opus_256, "opus", 256), (.opus_192, "opus", 192), (.opus_128, "opus", 128),
        (.mp3_320, "mp3", 320), (.mp3_192, "mp3", 192)
    ])
    func transcodes(format: StreamFormat, name: String, bitRate: Int) {
        #expect(format.subsonicFormat == name)
        #expect(format.subsonicMaxBitRate == bitRate)
        #expect(format.isTranscode)
    }

    @Test("Wi-Fi and cellular are stored and picked separately")
    @MainActor
    func settingsPerNetwork() throws {
        let defaults = try #require(UserDefaults(suiteName: "cassette.tests.streaming.\(UUID().uuidString)"))
        let settings = StreamingSettings(defaults: defaults)
        #expect(settings.format(isExpensive: true) == .automatic)

        settings.wifiFormat = .original
        settings.cellularFormat = .opus_256

        let reloaded = StreamingSettings(defaults: defaults)
        #expect(reloaded.format(isExpensive: false) == .original)
        #expect(reloaded.format(isExpensive: true) == .opus_256)
    }

    @Test("A seek adds timeOffset and keeps the encoded auth parameters")
    func timeOffset() throws {
        let url = try #require(URL(string: "https://example.com/rest/stream?id=1&s=a%2Bb&format=opus"))
        #expect(TranscodedStreamSource.url(url, startingAt: 0) == url)
        #expect(
            TranscodedStreamSource.url(url, startingAt: 42).absoluteString
                == "https://example.com/rest/stream?id=1&s=a%2Bb&format=opus&timeOffset=42"
        )
    }
}
