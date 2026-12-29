// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// Compares what Siri heard with what is written in the library.
///
/// Speech and tags rarely agree letter for letter: accents, "&", a leading "The", "(Remastered 2011)"
/// or one misheard letter must not stand between a listener and their record.
nonisolated enum VoiceText {
    /// Below this, two names are not the same thing said differently.
    static let threshold = 0.6

    private static let joiners: Set<String> = ["and", "et", "und", "y", "e"]
    private static let articles: Set<String> = [
        "the", "le", "la", "les", "l", "el", "los", "las", "il", "lo", "gli", "i", "der", "die", "das",
    ]

    /// Folds a name down to its letters and digits, without accents, joining words or leading article.
    static func key(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words = folded
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        if words.count > 1, let first = words.first, articles.contains(first) { words.removeFirst() }
        let kept = words.filter { !joiners.contains($0) }
        return (kept.isEmpty ? words : kept).joined()
    }

    /// How sure we are that `spoken` names `written`: 1 for the same name, 0 for another one.
    static func similarity(_ spoken: String, _ written: String) -> Double {
        let wanted = key(spoken)
        let candidate = key(written)
        guard !wanted.isEmpty, !candidate.isEmpty else { return 0 }
        if wanted == candidate { return 1 }

        let bare = key(withoutSuffix(written))
        if !bare.isEmpty, bare == wanted { return 0.97 }

        let (short, long) = wanted.count < candidate.count ? (wanted, candidate) : (candidate, wanted)
        let coverage = Double(short.count) / Double(long.count)
        var best = 0.0
        if short.count >= 3 {
            if long.hasPrefix(short) {
                best = 0.65 + 0.25 * coverage
            } else if long.contains(short) {
                best = 0.55 + 0.25 * coverage
            }
        }
        for other in [candidate, bare] where !other.isEmpty {
            let close = closeness(wanted, other)
            // One wrong letter in four is a mishearing; more is another word.
            if close >= 0.75 { best = max(best, close * 0.95) }
        }
        return best
    }

    /// Drops what taggers add after a title: "(Remastered 2011)", "[Live]", " - Radio Edit".
    private static func withoutSuffix(_ title: String) -> String {
        var result = title
        if let bracket = result.firstIndex(where: { $0 == "(" || $0 == "[" }), bracket != result.startIndex {
            result = String(result[..<bracket])
        }
        if let dash = result.range(of: " - ") { result = String(result[..<dash.lowerBound]) }
        return result
    }

    /// 1 minus the share of letters to change to turn one string into the other.
    private static func closeness(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs), b = Array(rhs)
        let longest = max(a.count, b.count)
        // Lengths alone can rule a pair out, and a whole artist list goes through here.
        guard longest > 0, Double(abs(a.count - b.count)) / Double(longest) <= 0.25 else { return 0 }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                )
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(longest)
    }
}
