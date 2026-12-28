# Cassette

> A native iOS, iPadOS, and macOS client for Subsonic, OpenSubsonic, and Navidrome servers. Built for people who self-host their music.

[![License: MPL 2.0](https://img.shields.io/badge/license-MPL--2.0-brightgreen.svg)](LICENSE)
[![Release](https://github.com/CassetteLab/cassette/actions/workflows/release.yml/badge.svg)](https://github.com/CassetteLab/cassette/actions/workflows/release.yml)
[![Platform](https://img.shields.io/badge/platform-iOS%20%2F%20iPadOS%2018%2B%20%7C%20macOS%2015%2B-blue.svg)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6-orange.svg)](https://swift.org)


---

## Screenshots

| Home | Album | Player | Playlist | Artist |
|------|-------|--------|----------|--------|
| ![](docs/screenshots/home.jpeg) | ![](docs/screenshots/album.jpeg) | ![](docs/screenshots/player.jpeg) | ![](docs/screenshots/playlist.jpeg) | ![](docs/screenshots/artist.jpeg) |

---

## What is Cassette?

Cassette is a native Swift / SwiftUI music client for iOS, iPadOS, and macOS, built for people who run their own music server. It speaks the Subsonic and OpenSubsonic API, so it works with Navidrome and any other compliant server.

It's a pure streaming client for *your* library — no accounts, no subscriptions, no tracking. Your music stays between your device and your server. The iOS app is distributed via TestFlight; the macOS app ships as a notarized build through Homebrew.

Licensed under MPL-2.0.

---

## Features

**Listening**
- Native iOS 18+ / macOS 15 client, with a Liquid Glass design language on iOS 26 (graceful Material fallback on iOS 18)
- iPadOS 18+ support with an adaptable sidebar, library shortcuts, and layouts for portrait, landscape, and resizable windows
- Background playback with lock screen and Control Center controls, plus AirPlay
- True offline mode: download albums, playlists, or individual tracks
- Playback powered by the AudioStreaming engine — FLAC, MP3, AAC, WAV, and Ogg/Vorbis
- Persistent playback session — pick up where you left off after relaunching
- Lyrics support
- Shuffle, repeat, and full queue management

**Library**
- Browse by playlists, artists, albums, downloads, and favorites
- Pinned albums and playlists on the home screen
- Recently added (online) and recently downloaded (offline)
- Full-text search across your library
- Favorites synced with your server (star / unstar)
- **Cassette Wrapped** — a yearly recap of your listening

**Integrations & extras**
- **ListenBrainz** — scrobble your listens and surface recommendations (fresh releases, similar artists)
- **Home-screen widgets** (iOS)
- **Discord Rich Presence** — *experimental / pre-alpha*; shows your now-playing in Discord through the companion helper, [cassette-discord-rpc](https://github.com/CassetteLab/cassette-discord-rpc)

**Server & privacy**
- Subsonic and OpenSubsonic API, with OpenSubsonic extensions where available
- Custom HTTP headers for servers behind a reverse proxy (Cloudflare Access, Authelia, etc.)
- Credentials stored only in the iOS / macOS Keychain — zero tracking, zero analytics, all traffic direct to your server

---

## Installation

### macOS — Homebrew

```bash
brew trust CassetteLab/cassette
brew tap CassetteLab/cassette
brew install --cask cassette
```

This installs the notarized `Cassette.app`.

### iOS — TestFlight

Join the beta: <https://testflight.apple.com/join/pxCpfpxF>

### Build from source

1. **Requirements**
   - macOS 15 or later with Xcode 26 or later
   - A Subsonic / OpenSubsonic / Navidrome server to connect to
   - An Apple Developer account (the free tier works for personal device builds)

2. **Clone and open**
   ```bash
   git clone https://github.com/CassetteLab/cassette.git
   cd cassette
   open Cassette.xcodeproj
   ```
   Swift Package Manager resolves the dependencies (SwiftSonic and AudioStreaming) automatically — no extra setup.

3. **Sign and run**
   - Select your team in Signing & Capabilities
   - Choose an iOS 18+ device/simulator or **My Mac**
   - Build and run (⌘R)

4. **First launch**
   - Cassette prompts for your server URL, username, and password
   - If your server sits behind a reverse proxy that needs custom request headers, expand **Advanced** and add them
   - Tap **Connect** — Cassette verifies the connection and stores credentials in the Keychain

---

## Requirements

- iOS / iPadOS 18 or later, or macOS 15 (Sequoia) or later
- A running Subsonic, OpenSubsonic, or Navidrome server

---

## Server compatibility

Cassette works with any server that implements the Subsonic / OpenSubsonic API, and uses OpenSubsonic extensions where available. [Navidrome](https://www.navidrome.org) is the recommended and primary-tested server.

If your server implements the Subsonic API and something doesn't behave, [open an issue](https://github.com/CassetteLab/cassette/issues).

---

## Architecture

For developers curious about the internals:

- **UI** — SwiftUI views with `@Observable @MainActor` view models; no business logic in views.
- **Services** — Swift actors (`PlayerService`, `LibraryService`, `DownloadService`, `FavoritesService`, `NowPlayingService`, …) with no SwiftUI / UIKit imports.
- **Playback** — the [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) engine on iOS and an `AVPlayer`-backed one on macOS (the only player the system AirPlay picker can route there), wired to `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` for lock screen, Control Center, and AirPlay.
- **Subsonic API** — [SwiftSonic](https://github.com/CassetteLab/swiftsonic) (same author, separate repo, MIT) handles all Subsonic / OpenSubsonic communication.
- **Persistence** — SwiftData for app data (downloads, playlists, favorites cache); Keychain for credentials.
- **Concurrency** — Swift 6 strict concurrency, `Sendable` throughout, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.
- **Dependencies** — SwiftSonic and AudioStreaming (which brings Ogg/Vorbis binary frameworks for lossless decoding). That's the full list.

---

## Documentation

Architecture decisions, technical notes, audits, and release runbooks live in the
**[CassetteLab knowledge vault](https://github.com/CassetteLab/obsidian)** — an Obsidian
vault versioned with Git, shared across the whole ecosystem.

Anything that explains **why** a choice was made lives there rather than in this repo,
including the CarPlay readiness audit and the release process (previously `docs/`).
`README.md`, `CONTRIBUTING.md`, `SECURITY.md`, and `LICENSE` stay here.

> The vault is private to the organisation — open an issue if you need access.

---

## Roadmap

Cassette is built incrementally, one theme per release.

- **v1.8 — Widgets** ✅ shipped
- **v2.0 — CarPlay** (in progress)

For the full roadmap and discussion, see [GitHub Discussions](https://github.com/CassetteLab/cassette/discussions).

---

## Links & support

- Website — [getcassette.app](https://getcassette.app)
- Feedback / bug reports — [support@getcassette.app](mailto:support@getcassette.app) · [GitHub Issues](https://github.com/CassetteLab/cassette/issues)
- Ideas & discussion — [GitHub Discussions](https://github.com/CassetteLab/cassette/discussions)
- Support development — [Ko-fi](https://ko-fi.com/mathieudbrt) · [Supporters](SUPPORTERS.md)

---

## Contributors

Cassette is built in the open, and part of it was written by people who simply
opened a pull request. Thank you:

**[Francesco Saverio Cannizzaro](https://github.com/fcannizzaro)**

- [#53](https://github.com/CassetteLab/cassette/pull/53) — **Continue playback across devices.** Cassette picks the queue, track and position back up from your server, so a session you started on another client carries over to this one.
- [#55](https://github.com/CassetteLab/cassette/pull/55) — **Song sharing.** Share a track from the player, the queue, a song row or a context menu, on both iOS and macOS.
- [#56](https://github.com/CassetteLab/cassette/pull/56) — **Swipe to change track, and scrolling titles.** A horizontal swipe on the full player moves through the queue, and titles too long to fit now scroll instead of being cut off.
- [#125](https://github.com/CassetteLab/cassette/pull/125) — **iPad support.** A sidebar with direct entries for playlists, albums, artists, songs, favourites and downloads; detail screens that set the cover beside its metadata once there is room; and a two-column player. Every layout follows the window's width rather than the device, so Split View and Slide Over behave like a phone.

**[mikemikimike](https://github.com/mikemikimike)**

- [#60](https://github.com/CassetteLab/cassette/pull/60) — **Playback state reported to the server.** Pausing or stopping a track now tells the server so, instead of leaving it convinced the track is still playing — so other clients, and anything reading your server's now-playing, stay in sync. Brought OpenSubsonic `reportPlayback` support with it.

**[Isaac Ault](https://github.com/isaacault)**

- [#107](https://github.com/CassetteLab/cassette/pull/107) — **More ways to sort albums.** Albums can now be ordered by artist — grouped by artist, oldest release first, so a discography reads chronologically — and by most played, recently played, genre, starred or rating; artists gained starred and rating too. The A–Z jump bar follows along when you sort by artist.

---

## Contributing

Contributions are welcome. A few things before you start:

- **Discuss before coding** — open an issue or discussion before working on a feature, especially architectural changes. A PR that contradicts a design decision may be closed.
- **Match the existing style** — Swift 6 strict concurrency, no Foundation / UIKit leakage outside the service layer, dependencies kept minimal (SwiftSonic + AudioStreaming).
- **Test on real devices** — audio playback and Liquid Glass effects behave differently in the Simulator.
- **Conventional commits** — `feat`, `fix`, `refactor`, `docs`, `chore`, etc.

---

## License

Cassette is licensed under [MPL-2.0](LICENSE).

- You can use, study, modify, and redistribute the source.
- Modified files stay under MPL-2.0; you may combine them with proprietary code in a Larger Work.
- The distributed builds (Homebrew, TestFlight) are the same source, signed for convenience.

Dependencies: [SwiftSonic](https://github.com/CassetteLab/swiftsonic) (MIT) and [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) by Dimitris C. (MIT) — both compatible with MPL-2.0.

> Code prior to commit 21f9227 was licensed under GPL-3.0-or-later.

---

## Acknowledgments

- The [Navidrome](https://www.navidrome.org) team for an excellent self-hosted music server
- The [OpenSubsonic](https://opensubsonic.netlify.app) community for modernizing the Subsonic API
- Substreamer, Ultrasonic, and Symfonium for raising the bar on what a self-hosted music client should feel like

---

Built by [Mathieu Dubart](https://github.com/MathieuDubart).

## Star History

<a href="https://www.star-history.com/?repos=Mathieudubart%2FCassette&type=timeline&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&legend=top-left" />
 </picture>
</a>
