# Deezer New Way — checkpoint vivo
Base: e86ea446f801f5a1e7ab4af5fabf1676a127fd81 (fix/apollo-playback-stability-20261212)
Branch: deezer-new-way. Scope: Apollo iOS only.
Goal: remove Spotify as a runtime music catalogue dependency, not merely hide it behind another forced session. Keep legacy Spotify identifiers/imports readable during migration; no Spotify network fallback in the final music path.

## D0 — inventory and evidence (offline PASS; live access BLOCKED)
- [x] Isolate from S5 fixes; no changes to main, ApoloEngine, ApoloFF or gapless.
- [x] Inspect CatalogModels, SpotifyCatalogProvider, SpotifyAnonymousSession/TOTP/Pathfinder search references, Home/Explore, identity and radio dependencies.
- [x] Existing DeezerRadioClient already uses public artist search, related, radio, ISRC track lookup and album genres; MetadataResolver and AlbumCoverStore already use Deezer. Reuse proven matching and cache patterns, not the current silent-error behavior or first-result artist fallback.
- [x] Run initial public endpoint probe (scripts/deezer_catalog_probe.py). 2026-12-14: [run 49239835352](https://github.com/Mosas123/Apollo/actions/runs/49239835352), job 151483417772, commit 1598b7b05e9daf227b54b79c12f67b0416897e50. Checkout PASS; offline fixtures 7/7 PASS; first live request `/search/track` HTTP 403 Forbidden in 81 ms. Probe stopped as designed; remaining five endpoints NOT TESTED. No successful live access established.
- [ ] Determine documented access requirements with Deezer; validate normal authorized iOS access without bypassing any restriction. Do not retry denied access, alter identity, use proxy or private API to evade it. Existing in-app Deezer use is code evidence only, not proof of current availability.
- [ ] Keep provider-independent architecture as the next safe work item; do not enable Deezer as primary or remove Spotify from production until authorized live access and migration gates pass. Evaluate MusicBrainz, Apple/iTunes and ListenBrainz as documented alternatives if access is unavailable.
- [ ] Review current Deezer developer terms and permission for distribution; public accessibility is not a license. New application registration remains closed as of late November 2026. No private APIs, credentials, impersonation or attempts to bypass access limits.

- [x] User-reported iPhone browser smoke test (2026-12-14): `https://api.deezer.com/search?q=travis%20scott` returned JSON containing songs. This differs from the CI `/search/track` request. No raw payload, headers, authentication state or native URLSession trace inspected. This establishes reported browser availability only, not native app permission or a general CI/IP restriction.
- [ ] Compare the exact public `/search/track?q=Travis%20Scott%20JACKBOYS&limit=5` request in the ordinary iPhone browser; stop if denied. Keep D0 partially blocked pending native client validation and terms review; use offline fixtures for CI, not workarounds to the 403.

## D1 — provider contract
Add typed Deezer catalogue adapter behind a development-only selection, stable provider-qualified IDs (deezer:track/album/artist/playlist or equivalent after auditing existing conventions), bounded URLSession transport, cancellation, cache/TTL, distinguish empty results from errors, explicit filtering, region availability, track detail ISRC/contributors when available. No Spotify fallback in Deezer mode. Test fixtures and exhaustive CatalogSource switches before enabling.
## D2 — UI catalogue
Search, track, album, artist, playlist, pagination; then Home/Explore charts, genres and editorial where actually supported. Apple/iTunes and MusicBrainz optional enrichment with provenance. Preserve current UI and local library.
## D3 — matching and playback
Decouple Spotify-specific ID handling from audio resolution, preserve S5 rejection/quality rules; prefer verified ISRC, otherwise title/version + credited artists + duration + album evidence; no first result by default. Addons resolve authorised audio, not Deezer previews. Test JACKBOYS, Gang Gang, Say It Ain't So, collaborations, live/remaster/clean versions; Lossless CD/HiFi independent of Hi-Res. No engine changes.
## D4 — library and non-music
Preserve downloads, history, favourites, follows, local playlist order and legacy IDs; additive alias mapping only, reversible migration, no destructive DB reset. Spotify CSV imports remain offline-compatible. Investigate podcast RSS/iTunes/PodcastIndex and audiobook coverage separately; do not remove working features before replacement.
## D5 — release gate
Fixture/regression tests, real endpoint and permission validation, on-device QA, failure/no-network behavior; verify zero Spotify runtime requests in music mode. Remove legacy network code only once all gates pass. Consolidate into one IPA when ready; no automatic merge or release.
