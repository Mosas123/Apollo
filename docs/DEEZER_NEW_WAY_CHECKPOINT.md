# Deezer New Way — checkpoint vivo
Base: e86ea446f801f5a1e7ab4af5fabf1676a127fd81 (fix/apollo-playback-stability-20261212)
Branch: deezer-new-way. Scope: Apollo iOS only.
Goal: remove Spotify as a runtime music catalogue dependency, not merely hide it behind another forced session. Keep legacy Spotify identifiers/imports readable during migration; no Spotify network fallback in the final music path.

## D0 — inventory and evidence (started)
- [x] Isolate from S5 fixes; no changes to main, ApoloEngine, ApoloFF or gapless.
- [x] Inspect CatalogModels, SpotifyCatalogProvider, SpotifyAnonymousSession/TOTP/Pathfinder search references, Home/Explore, identity and radio dependencies.
- [x] Existing DeezerRadioClient already uses public artist search, related, radio, ISRC track lookup and album genres; MetadataResolver and AlbumCoverStore already use Deezer. Reuse proven matching and cache patterns, not the current silent-error behavior or first-result artist fallback.
- [ ] Run opt-in public endpoint probe (scripts/deezer_catalog_probe.py) and record availability, latency, response shape and API errors. No claim of live success yet.
- [ ] Review current Deezer developer terms and permission for distribution; public accessibility is not a license. New application registration remains closed as of late November 2026. No private APIs, credentials, impersonation or attempts to bypass access limits.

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
