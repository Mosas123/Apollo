<div align="center">
  <img src=".github/assets/logo.png" alt="Apollo" width="360" />

  <h1>Apollo for iOS</h1>

  <p>
    A free and open source music and podcast player for iOS.<br />
    SwiftUI iOS player - Spotify-powered catalogue - ApoloEngine / MPVKit playback
  </p>

  <p>
    <a href="https://github.com/Mosas123/Apollo/releases/latest">
      <img src="https://img.shields.io/github/v/release/Mosas123/Apollo?style=for-the-badge&logo=apple&logoColor=white&label=Download%20.ipa&color=0A84FF" alt="Download .ipa" />
    </a>
  </p>

  <p>
    <a href="https://github.com/Mosas123/Apollo/graphs/contributors">
      <img src="https://img.shields.io/github/contributors/Mosas123/Apollo?style=for-the-badge&color=4c1" alt="Contributors" />
    </a>
    <a href="https://github.com/Mosas123/Apollo/network/members">
      <img src="https://img.shields.io/github/forks/Mosas123/Apollo?style=for-the-badge&color=0A84FF" alt="Forks" />
    </a>
    <a href="https://github.com/Mosas123/Apollo/stargazers">
      <img src="https://img.shields.io/github/stars/Mosas123/Apollo?style=for-the-badge&color=0A84FF" alt="Stars" />
    </a>
    <a href="https://github.com/Mosas123/Apollo/issues">
      <img src="https://img.shields.io/github/issues/Mosas123/Apollo?style=for-the-badge&color=dfb317" alt="Issues" />
    </a>
    <a href="https://github.com/Mosas123/Apollo/releases">
      <img src="https://img.shields.io/github/downloads/Mosas123/Apollo/total?style=for-the-badge&color=fe7d37&label=Total%20Downloads" alt="Total Downloads" />
    </a>
  </p>
</div>

Download the latest iOS `.ipa` from [Releases](https://github.com/Mosas123/Apollo/releases), then sideload it with Feather, AltStore, SideStore, or your preferred tool. Requires iOS 26.2 or later; no account required. See the release notes for known issues.

> **AltStore / SideStore / Feather Source:** Add `https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json` · [Add to AltStore](altstore://source?url=https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json) · [Add to SideStore](sidestore://source?url=https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json)
>
> *Note: AltStore PAL is not supported.*

> New release alerts: [Manage notifications](https://github.com/Mosas123/Apollo/subscription) → choose **Custom** → **Releases**.

---

## Features

- **Spotify-powered catalogue** for Home, Search, Explore, songs, albums, artists, playlists, likes, saves and follows; no account required.
- **Podcasts** with publisher RSS audio, YouTube fallback race, resumable progress, downloads and official show artwork.
- **Song radio** that stays in the vibe of the song you start it from: a pool in three rings (same artist, similar artists, discoveries) from Spotify, Deezer and ListenBrainz, one artist-variety rule and an endless queue.
- **Artwork & metadata pipeline** resolving Apple/Deezer 1000–1200 px covers, MusicBrainz genres, album artist inheritance and Unicode-safe matching, keeping rows, queue and player in sync.
- **Import playlists** from Exportify/Soundiiz CSV into an editable local playlist.
- **Hide explicit content** across Home, search, albums, playlists, artists and the local library.
- **SponsorBlock** for YouTube music and YouTube-backed podcasts, with source-scoped skips.
- **Local library**, downloads, playlists, listening history and queue management.
- **Lyrics** from Musixmatch, Netease, Kugou, LRCLIB and Genius.
- **Audio & playback controls** including equalizer, normalization, background playback and lock-screen controls.
- **Music add-ons** (Stremio/Eclipse-style) with quality limits, retry, encrypted-stream refusal and an opt-in local-network permission per addon.
- **Security**: API secrets in Keychain, signed stream URLs redacted from logs and private/LAN addon hosts blocked by default.
- **Live radio** *(opt-in beta)*: native HLS/HTTP and ICY, reconnect handling and broadcaster metadata.
- **Apolo audio engine** *(opt-in beta)*: native/FFmpeg routes, EQ, limiter, ReplayGain and Spatial Audio (with MPVKit fallback).

## Installation

Requires **iOS 26.2 or later**. No account is required for the catalogue.

### Feather / AltStore / SideStore

Add the Apollo source URL, then install the latest stable release (unsigned — your client re-signs it with your Apple ID):

```text
https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json
```

> **Note:** AltStore PAL is not supported.

### Direct `.ipa` & Nightly Builds

- **Stable releases:** Download from the [Releases](https://github.com/Mosas123/Apollo/releases) page.
- **Nightly builds:** Download from the [Actions](https://github.com/Mosas123/Apollo/actions) tab.

### Build from Source

To build an unsigned IPA locally, run:

```bash
./build_ipa.sh
```

The output is written to `build/Apollo.ipa`.

## Import Playlists

Go to **Settings → Integrations → Import playlist** to import CSV files from [Exportify](https://exportify.app) (Spotify), Soundiiz, or any export with song title and artist columns. Apollo creates an editable local playlist, resolves Spotify Track URIs directly and matches the rest against its catalogue; nothing is uploaded.

For Apple Music or YouTube Music, move the playlist to Spotify with a free transfer service first, then export it with Exportify. Exportify's "Export all" ZIP must be unzipped first — select one CSV per playlist.

## Release 0.15.1 Highlights

See the full [0.15.1 release notes](docs/RELEASE_NOTES_0.15.1.md) for details.

- **CSV playlist import:** Added playlist import and fixed the file picker for generic text/data UTIs.
- **Podcasts:** Catalogue-ID progress/played state, RSS downloads, official show artwork, stale-artwork clearing and a true cancellable RSS/YouTube race.
- **Radio:** Randomized intent mix, bounded JioSaavn wait with YouTube fast path, start-radio generation guard and shuffle restore by catalogue identity.
- **Artwork:** Shared resolver for rows/player, album/artist/podcast coverage and 2–4 cover playlist mosaics.
- **Library:** Explicit flag persisted in SQLite (migration v12) and filtered everywhere.
- **SponsorBlock:** YouTube-backed podcasts skip sponsor/self-promo segments; RSS podcasts are never seeked.
- **Add-ons:** Local-network opt-in, private IP blocking, download quality ceiling, retry and 8 MB response cap.
- **Security & reliability:** Keychain secrets, redacted playback URLs, secure download filenames, non-blocking lossy-provider timeout and expanded CI checks.

## Known Limits

- Spotify playlist covers max out at 640 px; Apollo uses a mosaic when at least two song covers are available.
- SponsorBlock podcast skipping only applies when the audio carrier is YouTube; RSS ads use a different timeline.
- Live radio artwork depends on the broadcaster's ICY/API metadata.

## Notable Mentions

- [InnerTubeX](https://github.com/MetrolistGroup/innertubex) — eXtended InnerTube API library for Kotlin
- [zemer-cipher](https://github.com/ZemerTeam/zemer-cipher) — YouTube cipher deobfuscation and PoToken generation
- [Metrolist](https://github.com/MetrolistGroup/Metrolist) — YouTube Music client for Android

## Contributing

Contributions and translations are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for localization instructions and code guidelines.

## License & Trademarks

The code is licensed under [GPL-3.0](LICENSE.txt). Third-party components and their licenses are listed in [NOTICE](NOTICE).

The Apollo name, icon and cl0udly branding are separate from the code license and are not granted by it. Forks must rebrand before distributing; see [TRADEMARK.md](TRADEMARK.md). Official builds are published only from this repository.

Apollo is not affiliated with, endorsed, or sponsored by Google or YouTube.
