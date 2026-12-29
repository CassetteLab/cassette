// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Testing
@testable import Cassette

@Suite("Voice text")
struct VoiceTextTests {
    @Test("The same name, said and written differently", arguments: [
        ("beyonce", "Beyoncé"),
        ("the beatles", "Beatles"),
        ("simon and garfunkel", "Simon & Garfunkel"),
        ("bohemian rhapsody", "Bohemian Rhapsody (Remastered 2011)"),
        ("heroes", "“Heroes” - 2017 Remaster"),
        ("angele", "Angèle"),
        ("ac dc", "AC/DC"),
    ])
    func sameName(spoken: String, written: String) {
        #expect(VoiceText.similarity(spoken, written) >= 0.95)
    }

    @Test("One misheard letter still finds the name")
    func misheard() {
        #expect(VoiceText.similarity("daft pank", "Daft Punk") >= VoiceText.threshold)
        #expect(VoiceText.similarity("stromaé", "Stromae") == 1)
    }

    @Test("Another name is another name", arguments: [
        ("queen", "Muse"), ("hello", "Yellow Submarine"), ("air", "Blur"), ("love", "Live"),
    ])
    func differentName(spoken: String, written: String) {
        #expect(VoiceText.similarity(spoken, written) < 0.95)
    }

    @Test("Nothing said matches nothing")
    func empty() {
        #expect(VoiceText.similarity("", "Queen") == 0)
        #expect(VoiceText.similarity("...", "Queen") == 0)
    }

    @Test("A name made of an article or a joining word is kept")
    func onlyArticle() {
        #expect(VoiceText.similarity("The The", "The The") == 1)
        #expect(!VoiceText.key("Les").isEmpty)
        #expect(!VoiceText.key("Y").isEmpty)
    }
}

@Suite("Voice request readings")
struct VoiceMediaRequestTests {
    @Test("The whole sentence is tried first")
    func wholeFirst() {
        #expect(VoiceMediaRequest.readings(of: "Stand by Me").first == VoiceMediaRequest(name: "Stand by Me"))
    }

    @Test("Title and artist, in several languages", arguments: [
        ("Hunky Dory by David Bowie", "Hunky Dory", "David Bowie"),
        ("Alors on danse de Stromae", "Alors on danse", "Stromae"),
        ("Alors on danse par Stromae", "Alors on danse", "Stromae"),
        ("99 Luftballons von Nena", "99 Luftballons", "Nena"),
        ("Stand by Me by Ben E. King", "Stand by Me", "Ben E. King"),
    ])
    func titleAndArtist(query: String, title: String, artist: String) {
        let readings = VoiceMediaRequest.readings(of: query)
        #expect(readings.contains { $0.name == title && $0.artist == artist })
    }

    @Test("What it is gets taken off its name", arguments: [
        ("the album Hunky Dory", VoiceMediaRequest.Kind.album, "Hunky Dory"),
        ("l'album Racine carrée", .album, "Racine carrée"),
        ("ma playlist Soirée", .playlist, "Soirée"),
        ("my running playlist", .playlist, "running"),
    ])
    func kind(query: String, kind: VoiceMediaRequest.Kind, name: String) {
        let readings = VoiceMediaRequest.readings(of: query)
        #expect(readings.contains { $0.kind == kind && $0.name == name })
    }

    @Test("Nothing in particular")
    func openEnded() {
        #expect(VoiceMediaRequest().isOpenEnded)
        #expect(VoiceMediaRequest(name: "").isOpenEnded)
        #expect(VoiceMediaRequest.readings(of: "  ") == [VoiceMediaRequest()])
        #expect(!VoiceMediaRequest(genres: ["Jazz"]).isOpenEnded)
        #expect(!VoiceMediaRequest(refersToCurrent: true).isOpenEnded)
    }

    @Test("The favorites, whatever they are called", arguments: [
        "my favourites", "Liked Songs", "mes favoris", "Mes titres likés".replacingOccurrences(of: "Mes ", with: ""),
        "meine Lieblingslieder", "お気に入り", "我的收藏",
    ])
    func favorites(name: String) {
        #expect(VoiceMediaRequest.namesFavorites(name))
        #expect(!VoiceMediaRequest.namesFavorites("Favorite Worst Nightmare"))
    }
}

@Suite("Voice item identifiers")
struct VoiceMediaItemTests {
    @Test("An identifier leads back to its item", arguments: [
        VoiceMediaItem.album(VoiceMediaReference(id: "a|1", title: "T")),
        .artist(VoiceMediaReference(id: "2", title: "T")),
        .playlist(VoiceMediaReference(id: "3", title: "T")),
        .station(VoiceMediaReference(id: "4", title: "T")),
        .genre("Hip-Hop"), .favorites, .shuffledLibrary, .resume, .similarToCurrent,
    ])
    func roundTrip(item: VoiceMediaItem) {
        #expect(VoiceMediaItem.pointer(from: item.identifier, title: "T") == .item(item))
    }

    @Test("A song comes back as its id, and nonsense as nothing")
    func songAndNonsense() {
        #expect(VoiceMediaItem.pointer(from: VoiceMediaItem.songIdentifier("42")) == .song(id: "42"))
        #expect(VoiceMediaItem.pointer(from: "") == nil)
        #expect(VoiceMediaItem.pointer(from: "film|1") == nil)
        #expect(VoiceMediaItem.pointer(from: "unknown") == nil)
    }
}
