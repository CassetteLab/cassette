// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

nonisolated enum MediaSource: Sendable {
    case downloaded(URL)
    case cached(URL)
    /// Remote stream of a finite-duration song. Custom headers must be injected
    /// into every request to reach Cloudflare-protected (or other reverse-proxy) hosts.
    case stream(URL, customHeaders: [String: String])
    /// Remote stream the server transcodes to a format the user chose. Not seekable by byte range:
    /// a seek starts a new stream at the target position. See `TranscodedStreamSource`.
    case transcodedStream(URL, customHeaders: [String: String], format: StreamFormat)
    /// Live audio stream (Internet Radio Station). Infinite-duration, not scrubbable,
    /// not cacheable. Custom headers may be required when the radio host is reached
    /// via the user's Navidrome reverse proxy.
    case liveStream(URL, customHeaders: [String: String], stationId: String)

    var url: URL {
        switch self {
        case .downloaded(let url), .cached(let url):
            return url
        case .stream(let url, _), .transcodedStream(let url, _, _), .liveStream(let url, _, _):
            return url
        }
    }

    var customHeaders: [String: String] {
        switch self {
        case .downloaded, .cached:
            return [:]
        case .stream(_, let headers), .transcodedStream(_, let headers, _), .liveStream(_, let headers, _):
            return headers
        }
    }

    var isTranscodedStream: Bool {
        if case .transcodedStream = self { return true }
        return false
    }

    /// Whether this source represents a live stream (radio) — non-scrubbable, infinite duration.
    var isLiveStream: Bool {
        if case .liveStream = self { return true }
        return false
    }
}
