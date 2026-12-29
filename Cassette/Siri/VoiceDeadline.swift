// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// Siri gives up on an app that takes too long, and says so out loud. A late answer is worth less than
/// an early honest one.
nonisolated enum VoiceDeadline {
    /// Runs `operation`, or throws `CassetteError.timeout` once `limit` has passed.
    ///
    /// Returns on time even when `operation` ignores cancellation. With `finishesLate`, the work goes on
    /// after the deadline: music that starts a second after Siri's answer is still what was asked for.
    /// `sleep` is a parameter so that tests decide when time runs out.
    static func run<T: Sendable>(
        _ limit: Duration,
        finishesLate: Bool = false,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let (results, continuation) = AsyncThrowingStream<T, any Error>.makeStream()
        let work = Task {
            do {
                continuation.yield(try await operation())
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            do { try await sleep(limit) } catch { return }
            continuation.finish(throwing: CassetteError.timeout)
        }
        defer {
            timer.cancel()
            if !finishesLate { work.cancel() }
        }
        for try await result in results { return result }
        throw CancellationError()
    }
}
