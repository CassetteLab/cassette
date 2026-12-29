// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// User-configurable format for streamed tracks, chosen separately for Wi-Fi and cellular.
///
/// Independent of `CacheFormat` and `DownloadFormat`, which only apply to files stored on the device.
nonisolated enum StreamFormat: String, CaseIterable, Identifiable, Sendable {
    /// No format in the request: the server's own settings for this client decide.
    case automatic
    case original
    case opus_256
    case opus_192
    case opus_128
    case mp3_320
    case mp3_192

    var id: String { rawValue }

    /// Display label for the Settings pickers.
    var displayName: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .original:  return "Original"
        case .opus_256:  return "Opus 256 kbps"
        case .opus_192:  return "Opus 192 kbps"
        case .opus_128:  return "Opus 128 kbps"
        case .mp3_320:   return "MP3 320 kbps"
        case .mp3_192:   return "MP3 192 kbps"
        }
    }

    /// Subsonic `format` query param. `nil` = no format override, `"raw"` = serve the original file.
    var subsonicFormat: String? {
        switch self {
        case .automatic:                      return nil
        case .original:                       return "raw"
        case .opus_256, .opus_192, .opus_128: return "opus"
        case .mp3_320, .mp3_192:              return "mp3"
        }
    }

    /// Subsonic `maxBitRate` query param (kbps). `nil` = no bitrate constraint.
    var subsonicMaxBitRate: Int? {
        switch self {
        case .automatic, .original: return nil
        case .mp3_320:              return 320
        case .opus_256:             return 256
        case .opus_192, .mp3_192:   return 192
        case .opus_128:             return 128
        }
    }

    /// Whether the app asks for a transcode. Such a stream has no length and no byte ranges.
    var isTranscode: Bool { subsonicMaxBitRate != nil }
}
