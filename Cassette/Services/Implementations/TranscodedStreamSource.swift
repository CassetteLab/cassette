// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import AudioStreaming
import AudioToolbox
import Foundation

/// Feeds AudioStreaming with a stream the server transcodes on the fly.
///
/// Two things keep AudioStreaming's own remote source from doing this:
/// - Navidrome serves Opus as `audio/ogg`, which AudioStreaming always hands to its Vorbis-only
///   decoder. This source names no container, and Core Audio recognises Ogg Opus by itself.
/// - A transcode has no known length and no byte ranges, so it cannot be seeked by byte offset.
///   `length` stays 0, and `PlayerService` seeks by asking the server for a new stream instead.
///
/// Received data waits in memory until the player takes it. The connection is therefore usually
/// done long before the track is, and neither a pause nor a tunnel interrupts it.
nonisolated final class TranscodedStreamSource: NSObject, CoreAudioStreamSource, @unchecked Sendable {
    weak var delegate: AudioStreamSourceDelegate?
    let underlyingQueue: DispatchQueue
    let audioFileHint: AudioFileTypeID
    let length = 0
    private(set) var position = 0

    /// Received but undelivered bytes at which the download pauses, and resumes again.
    private static let highWaterMark = 32 * 1024 * 1024
    private static let lowWaterMark = 16 * 1024 * 1024

    private let request: URLRequest
    /// Hands data to the player on `underlyingQueue`. Suspending it is how the player holds data back.
    private let deliveryQueue = OperationQueue()
    private let lock = NSLock()
    private var session: URLSession?
    private var undeliveredBytes = 0
    private var isDownloadPaused = false

    /// - Parameter queue: The player's `sourceQueue`.
    init(url: URL, headers: [String: String], format: StreamFormat, queue: DispatchQueue) {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        self.request = request
        audioFileHint = format.subsonicFormat == "mp3" ? kAudioFileMP3Type : 0
        underlyingQueue = queue
        deliveryQueue.underlyingQueue = queue
        deliveryQueue.maxConcurrentOperationCount = 1
        super.init()
    }

    /// The stream URL starting at `position` seconds, using the Subsonic `timeOffset` parameter.
    static func url(_ url: URL, startingAt position: Int) -> URL {
        guard position > 0, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        // Appended in its encoded form: `queryItems` would decode and re-encode the auth parameters.
        let query = components.percentEncodedQuery.map { $0 + "&" } ?? ""
        components.percentEncodedQuery = query + "timeOffset=\(position)"
        return components.url ?? url
    }

    // MARK: - CoreAudioStreamSource

    /// Called with offset 0 to start. Other offsets do not occur, as the stream reports no length.
    func seek(at offset: Int) {
        close()
        position = 0
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        lock.withLock {
            self.session = session
            undeliveredBytes = 0
            isDownloadPaused = false
        }
        session.dataTask(with: request).resume()
    }

    func close() {
        let session = lock.withLock {
            defer { self.session = nil }
            return self.session
        }
        session?.invalidateAndCancel()
        deliveryQueue.cancelAllOperations()
        deliveryQueue.isSuspended = false
    }

    func suspend() {
        deliveryQueue.isSuspended = true
    }

    func resume() {
        deliveryQueue.isSuspended = false
    }

    // MARK: - Delivery

    private func isCurrent(_ session: URLSession) -> Bool {
        lock.withLock { session === self.session }
    }

    /// Queued behind all data received so far, so an error or the end never cuts off audio.
    private func deliver(from session: URLSession, _ action: @escaping (TranscodedStreamSource) -> Void) {
        deliveryQueue.addOperation { [weak self] in
            guard let self, self.isCurrent(session) else { return }
            action(self)
        }
    }

    private func fail(_ error: Error, in session: URLSession) {
        deliver(from: session) { source in
            source.delegate?.errorOccurred(source: source, error: error)
        }
    }
}

nonisolated extension TranscodedStreamSource: URLSessionDataDelegate {
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        // Subsonic reports errors as a JSON or XML body with status 200.
        let isAudio = response.mimeType.map { $0.hasPrefix("audio/") || $0 == "application/ogg" } ?? false
        let isOK = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        completionHandler(isOK && isAudio ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let shouldPause = lock.withLock {
            undeliveredBytes += data.count
            guard !isDownloadPaused, undeliveredBytes > Self.highWaterMark else { return false }
            isDownloadPaused = true
            return true
        }
        if shouldPause { dataTask.suspend() }

        deliver(from: session) { source in
            source.delegate?.dataAvailable(source: source, data: data)
            source.position += data.count
            let shouldResume = source.lock.withLock {
                source.undeliveredBytes -= data.count
                guard source.isDownloadPaused, source.undeliveredBytes < Self.lowWaterMark else { return false }
                source.isDownloadPaused = false
                return true
            }
            if shouldResume { dataTask.resume() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let error {
            fail(error, in: session)
        } else {
            deliver(from: session) { source in
                source.delegate?.endOfFileOccurred(source: source)
            }
        }
    }
}
