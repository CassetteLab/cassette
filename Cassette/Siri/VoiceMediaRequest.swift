// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// What a listener asked for, in Cassette's own words: SiriKit and the iOS 27 audio schemas both end up here.
nonisolated struct VoiceMediaRequest: Sendable, Equatable {
    enum Kind: Sendable {
        case any, song, album, artist, playlist, station
    }

    enum Order: Sendable {
        case newest, any
    }

    var kind: Kind = .any
    var name: String?
    var artist: String?
    var album: String?
    var genres: [String] = []
    var moods: [String] = []
    var order: Order = .any
    /// "This song", "this album": what is playing now.
    var refersToCurrent = false

    /// Nothing in particular: "play Cassette", "play some music". Apple counts more than half of all
    /// requests here.
    var isOpenEnded: Bool {
        !refersToCurrent && order == .any && genres.isEmpty && moods.isEmpty
            && [name, artist, album].allSatisfy { $0?.isEmpty ?? true }
    }
}

// MARK: - Free text

nonisolated extension VoiceMediaRequest {
    /// The words that separate a title from its artist, in the app's languages that put one between them.
    private static let bylines = [" by ", " de ", " du ", " des ", " par ", " von ", " di ", " dei ", " των ", " του ", " από "]

    private static let kindWords: [(kind: Kind, words: Set<String>)] = [
        (.album, ["album", "albums", "disque", "álbum", "disco", "άλμπουμ"]),
        (.playlist, ["playlist", "playlists", "lista", "λίστα"]),
        (.artist, ["artist", "band", "artiste", "groupe", "künstler", "artista", "καλλιτέχνη"]),
        (.song, ["song", "track", "chanson", "morceau", "titre", "titel", "lied", "canción", "canzone", "brano", "τραγούδι"]),
    ]
    private static let fillers: Set<String> = [
        "the", "my", "a", "le", "la", "les", "l'", "ma", "mon", "mes", "das", "die", "der", "den", "meine", "mein",
        "el", "los", "las", "mi", "mis", "il", "lo", "mia", "mio", "το", "τη", "την", "μου",
    ]

    /// The ways to read a request that arrives as one sentence, such as "Hunky Dory by David Bowie".
    ///
    /// The whole text always comes first: "Stand by Me" and "Fleur de Lys" are titles.
    static func readings(of query: String) -> [VoiceMediaRequest] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [VoiceMediaRequest()] }

        var readings = [VoiceMediaRequest(name: text)]
        let titled = kindAndName(in: text)
        if titled.kind != .any { readings.append(titled) }

        for byline in bylines {
            // The last one: an artist rarely holds a "by", a title may.
            guard let range = text.range(of: byline, options: [.caseInsensitive, .backwards]) else { continue }
            var reading = kindAndName(in: String(text[..<range.lowerBound]))
            reading.artist = String(text[range.upperBound...])
            readings.append(reading)
        }
        return readings
    }

    /// Takes "the album", "ma playlist" or "… playlist" off a name.
    private static func kindAndName(in text: String) -> VoiceMediaRequest {
        var words = text.split(separator: " ").map(String.init)
        func kind(of word: String) -> Kind? {
            let bare = word.lowercased().replacingOccurrences(of: "l'", with: "").replacingOccurrences(of: "l’", with: "")
            return kindWords.first { $0.words.contains(bare) }?.kind
        }
        // Only at either end, and only with something left to look for.
        let lead = words.prefix(while: { fillers.contains($0.lowercased()) }).count
        if words.count > lead + 1, let kind = kind(of: words[lead]) {
            words.removeFirst(lead + 1)
            return VoiceMediaRequest(kind: kind, name: words.joined(separator: " "))
        }
        if words.count > lead + 1, let last = words.last, let kind = kind(of: last) {
            words.removeLast()
            words.removeFirst(lead)
            return VoiceMediaRequest(kind: kind, name: words.joined(separator: " "))
        }
        return VoiceMediaRequest(name: text)
    }

    // MARK: - Favorites

    /// How each of the app's languages asks for the favorites, already folded by `VoiceText.key`.
    private static let favoritesNames: Set<String> = Set([
        "favorites", "favourites", "my favorites", "my favourites", "favorite songs", "favourite songs",
        "my favorite songs", "liked songs", "my liked songs", "loved songs", "songs I like",
        "favoris", "mes favoris", "coups de cœur", "mes coups de cœur", "titres favoris", "mes titres favoris",
        "chansons favorites", "chansons préférées", "mes chansons préférées", "morceaux préférés", "titres likés",
        "Favoriten", "meine Favoriten", "Lieblingssongs", "meine Lieblingssongs", "Lieblingslieder", "meine Lieblingslieder",
        "favoritos", "mis favoritos", "canciones favoritas", "mis canciones favoritas",
        "preferiti", "i miei preferiti", "canzoni preferite", "brani preferiti",
        "αγαπημένα", "τα αγαπημένα μου", "αγαπημένα τραγούδια",
        "お気に入り", "お気に入りの曲", "好きな曲",
        "收藏", "我的收藏", "喜欢的歌", "我喜欢的歌", "喜歡的歌", "我喜歡的歌", "最愛", "我的最愛",
    ].map(VoiceText.key))

    static func namesFavorites(_ name: String) -> Bool {
        favoritesNames.contains(VoiceText.key(name))
    }
}
