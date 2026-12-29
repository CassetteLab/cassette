// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI

@Observable
@MainActor
final class FullPlayerViewModel {
    var coverImage: PlatformImage? = nil
    var dominantColor: Color = .black
    var isLightBackground: Bool = false

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    var contentColor: Color { isLightBackground ? .black : .white }
    var secondaryContentColor: Color { isLightBackground ? Color.black.opacity(0.7) : Color.white.opacity(0.7) }
    var glassTint: Color { isLightBackground ? Color.black.opacity(0.1) : Color.white.opacity(0.15) }

    func updateColors(for coverArtId: String?, colorExtractor: DominantColorExtractor, container: AppContainer?) async {
        guard let coverArtId else {
            withAnimation(.easeInOut(duration: 0.4)) {
                coverImage = nil
                dominantColor = .black
                isLightBackground = false
            }
            return
        }
        // Theme the page INSTANTLY from the already-memoized dominant colour (it's cached app-wide by the cards /
        // mini player), so the background is coloured the moment the player opens — no black flash while the
        // cover downloads.
        let cachedColor = colorExtractor.cachedColor(for: coverArtId)
        if let cachedColor {
            withAnimation(.easeInOut(duration: 0.4)) {
                dominantColor = cachedColor
                isLightBackground = cachedColor.luminance > 0.6
            }
        }
        // Then load the cover image — needed to extract the colour when it isn't cached, and (macOS only) for the
        // blurred wash. The iOS melt reads CoverArtView(id:) from the shared cache, not this image.
        // The server request carries the custom headers a reverse proxy may require.
        let request: URLRequest?
        if let localURL = await container?.downloadService.localCoverArtURL(forId: coverArtId) {
            request = URLRequest(url: localURL)
        } else {
            request = await container?.libraryService.coverArtRequest(id: coverArtId, size: 300)
        }
        guard let request, let (data, _) = try? await session.data(for: request) else { return }
        // Decode (+ average if not cached) OFF the main actor so a track change does not hitch the UI.
        let processed: (image: PlatformImage, packed: Int?)? = await Task.detached(priority: .userInitiated) {
            guard let image = PlatformImage(data: data) else { return nil }
            let packed = cachedColor == nil ? DominantColorExtractor.packedAverageColor(from: image) : nil
            return (image, packed)
        }.value
        guard let processed else { return }
        let color = cachedColor ?? colorExtractor.storeColor(packed: processed.packed, for: coverArtId)
        withAnimation(.easeInOut(duration: 0.4)) {
            #if os(macOS)
            coverImage = processed.image
            #endif
            dominantColor = color
            isLightBackground = color.luminance > 0.6
        }
    }
}
