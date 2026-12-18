<div align="center">
  <img src=".github/assets/logo.png" alt="Apollo" width="360" />

  <h1>Apollo for iOS</h1>

  <p>
    A free and open source music and podcast player for iOS.<br />
    SwiftUI · Deezer music catalogue · ApoloEngine playback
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

- **Music discovery:** Home, Explore, global Search, artist profiles, albums and playlists powered by the Deezer catalogue.
- **Metadata matching:** Deezer is the primary catalogue; MusicBrainz and Apple's iTunes catalogue provide independent identity evidence and metadata enrichment.
- **Song radio:** Start a radio from a song and discover music from the seed artist, related artists and wider recommendations, with discovery and artist-variety controls in the queue.
- **Independent audio sources:** ApolloTube (YouTube audio only), JioSaavn and compatible configured music add-ons resolve playable audio separately from the music catalogue.
- **[ApoloEngine](https://github.com/Mosas123/ApoloEngine):** Apollo's audio engine, with native and FFmpeg playback routes, gapless transitions where supported, equalizer, limiter, ReplayGain, background playback and lock-screen controls.
- **Audio quality & reliability:** Quality preferences, source fallback, scoped recovery of failed streams and validation of local audio containers before playback.
- **Artwork & metadata:** Shared artwork resolution, album and artist information, and playlist cover mosaics.
- **Podcasts:** Publisher RSS audio, YouTube fallback, resumable progress, downloads and official show artwork.
- **Local library:** Saved music, followed artists, downloads, playlists, listening history and queue management.
- **Playlist import:** Import Exportify/Soundiiz CSV files into editable local playlists.
- **Hide explicit content** across Home, Search, albums, playlists, artists and the local library.
- **Lyrics** from Musixmatch, Netease, Kugou, LRCLIB and Genius.
- **SponsorBlock** for YouTube music and YouTube-backed podcasts, with source-scoped skips.
- **Music add-ons** (Stremio/Eclipse-style) with quality limits, retry, encrypted-stream refusal and opt-in local-network permission per add-on.
- **Security:** API secrets in Keychain, signed stream URLs redacted from logs and private/LAN add-on hosts blocked by default.
- **Live radio** *(opt-in beta)*: native HLS/HTTP and ICY, reconnect handling and broadcaster metadata.

## How Apollo works

| Layer | Responsibility |
| --- | --- |
| Music catalogue | Deezer provides songs, albums, artists, playlists and discovery metadata; it is not an audio source. |
| Metadata identity | MusicBrainz and iTunes provide evidence to verify artist, release and recording associations. |
| Audio resolution | Independent audio providers and configured add-ons resolve the selected recording according to quality preferences, available sources and recording-match checks. |
| Playback | ApoloEngine handles audio playback, buffering, supported formats and audio processing. |

### Metadata identity

Apollo preserves native catalogue IDs and uses typed provider identities, artist credits, release relationships and ISRCs where available. Shared names or titles alone do not establish that two artists, albums or recordings are identical.

The app presents native catalogue data first and enriches eligible details on demand. Verified identities can be reused through scoped caches, and provider requests are bounded. Where evidence supports a release association, related editions can be grouped without removing access to individual editions. Ambiguous or unavailable evidence does not force a match.

For implementation details, see the [metadata identity roadmap](docs/METADATA_IDENTITY_ROADMAP.md).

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

Go to **Settings → Integrations → Import playlist** to import a CSV with song title and artist columns. Album, duration and ISRC help identify recordings in Deezer; the file is read locally and metadata is queried against the catalogue.

Export one CSV per playlist from your source service, unzipping any archive first. External audio URLs and identifiers are not trusted as playable tracks.

## Development & releases

The current `main` branch includes the Deezer catalogue integration, ApoloEngine playback, safer recording and release matching, and local audio container validation. These changes have passed offline integration regressions and an unsigned iOS beta build. Live catalogue results and playback behavior still depend on provider availability and device testing.

See [Releases](https://github.com/Mosas123/Apollo/releases) for published builds and their release notes, including the [0.15.1 release notes](docs/RELEASE_NOTES_0.15.1.md). Development builds may contain changes not yet present in a published release.

## Known limits

- Availability, metadata completeness, matching evidence and audio quality vary by provider and region.
- Cross-provider artist and release associations are intentionally conservative; incomplete or conflicting evidence may leave profiles or editions separate.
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

Apollo is not affiliated with, endorsed, or sponsored by Deezer, Apple, Google, YouTube or other third-party services.
