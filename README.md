# Apollo

A free and open source music and podcast player for iOS.

## Import playlists

Settings → Integrations → **Import playlist** accepts CSV files from [Exportify](https://exportify.app) (Spotify) or any export with song title and artist columns. Apollo creates a local playlist and matches each row against its catalogue; nothing is uploaded.

For Apple Music or YouTube Music, move the playlist to Spotify with a free transfer service first, then export it with Exportify.

## Features

- **Spotify-powered catalogue** for songs, albums, artists and playlists; no account required.
- **Podcasts** with publisher RSS audio, YouTube fallback, resumable progress, downloads and official show artwork.
- **Radio** with intent-mixed queues (familiar, popular, discover, deep cuts, romance, party and genre continuity), local affinity and bandit learning.
- **Artwork pipeline** that resolves Apple/Deezer 1000–1200 px covers and keeps rows, queue and player in sync.
- **Import playlists** from Exportify/Soundiiz CSV into an editable local playlist.
- **Hide explicit content** across Home, search, albums, playlists, artists and the local library.
- **SponsorBlock** for YouTube music and YouTube-backed podcasts, with source-scoped skips.
- **Local library**, downloads, playlists, listening history and queue management.
- **Lyrics** from Musixmatch, Netease, Kugou, LRCLIB and Genius.
- **Equalizer**, normalization, background playback and lock-screen controls.
- **Music add-ons** (Stremio/Eclipse-style) with quality limits, retry, encrypted-stream refusal and an opt-in local-network permission per addon.
- **Security**: API secrets in Keychain, signed stream URLs redacted from logs, private/LAN addon hosts blocked by default.
- **Live radio** (opt-in beta): native HLS/HTTP and ICY, reconnect handling and broadcaster metadata.
- **Apolo audio engine** (opt-in beta): native/FFmpeg routes, EQ, limiter, ReplayGain and Spatial Audio.

## Import playlists

Settings → Integrations → **Import playlist** accepts CSV files from [Exportify](https://exportify.app) (Spotify) or any export with song title and artist columns. Apollo creates a local playlist, resolves Spotify Track URIs directly and matches the rest against its catalogue; nothing is uploaded.

For Apple Music or YouTube Music, move the playlist to Spotify with a free transfer service first, then export it with Exportify. Exportify's “Export all” ZIP must be unzipped; select one CSV per playlist.

## Release 0.15.1 highlights

- New CSV playlist import and fixed file picker for generic text/data UTIs.
- Podcast fixes: catalogue-id progress/played state, RSS downloads, official show artwork, stale-artwork clearing and true RSS/YouTube race.
- Radio: randomized intent mix, bounded JioSaavn wait with YouTube fast path, start-radio generation guard and shuffle restore by catalogue identity.
- Artwork: shared resolver for rows/player, album/artist/podcast coverage and 2–4 cover playlist mosaics.
- Library: explicit flag persisted in SQLite (migration v12) and filtered everywhere.
- SponsorBlock: YouTube-backed podcasts skip sponsor/self-promo segments; RSS podcasts are never seeked.
- Add-ons: local-network opt-in, private IP blocking, download quality ceiling, retry and 8 MB response cap.
- Security/reliability: Keychain secrets, redacted playback URLs, secure download filenames and non-blocking lossy-provider timeout.

## Known limits

- Spotify playlist covers max out at 640 px; Apollo uses a mosaic when at least two song covers are available.
- SponsorBlock podcast skipping only applies when the audio carrier is YouTube; RSS ads use a different timeline.
- Live radio artwork depends on the broadcaster's ICY/API metadata.

## Recent improvements

- **Catalog**: Spotify-backed Home, Search, Explore, details, library, likes, saves, follows and playlists.
- **Podcasts**: RSS resolver + YouTube carrier race, official show art, resume/downloads and SponsorBlock for YouTube carriers.
- **Radio**: intent-aware random queue, artist/album diversity, local affinity from the playback event store and bandit rewards.
- **Artwork/metadata**: Apple/Deezer 1200, MusicBrainz genres, album artist inheritance and Unicode-safe matching.
- **Stability/security**: playback event store, migration v12, Keychain secrets, addon hardening, log redaction and expanded CI checks.

## Installation

Requires iOS 26.2 or later. No account is required for the catalogue.

### Feather / AltStore / SideStore

Add the Apollo source, then install the latest stable release (unsigned - your client re-signs it with your Apple ID):

```
https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json
```


> **Note:** AltStore PAL is not supported.

Stable releases are available from the [releases page](../../releases). Nightly builds are available in the[Actions](../../actions) tab.

### Manual Installation

 To build an unsigned IPA locally, run `./build_ipa.sh`; the output is `build/Apollo.ipa`.

## Notable mentions

- [InnerTubeX](https://github.com/MetrolistGroup/innertubex) - eXtended InnerTube API library for Kotlin
- [zemer-cipher](https://github.com/ZemerTeam/zemer-cipher) - YouTube cipher deobfuscation and PoToken generation
- [Metrolist](https://github.com/MetrolistGroup/Metrolist) - YouTube Music client for Android

## Community



## License

The code is licensed under [GPL-3.0](LICENSE.txt). Third-party components and their licenses are listed in [NOTICE](NOTICE).

The Apollo name, icon and cl0udly branding are separate from the code license and are not granted by it. Forks must rebrand before distributing; see [TRADEMARK.md](TRADEMARK.md). Official builds are published only from this repository.

Apollo is not affiliated with, endorsed, or sponsored by Google or YouTube.
