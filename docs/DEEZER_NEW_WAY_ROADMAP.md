# Apollo — authoritative roadmap (Deezer New Way)
Updated 2026-12-15 | Branch: deezer-new-way | Apollo iOS only

This is the sole current execution order. Historical checkpoint entries are retained as evidence, not a backlog. Do not restart a completed stage or invent new phases to duplicate existing capabilities. Before every change, inspect this roadmap, branch HEAD, relevant implementation and latest CI result; change only a demonstrated missing behavior. Group compatible changes before a full compile, keep the checkpoint current.

## Closed implementation / controlled validation — DO NOT REPEAT
- D1 typed public metadata client, route contracts, caching, paging and DTOs.
- D2 catalogue UI, discovery, navigation, Home/Search/Explore, related content.
- D3 recording identity, strict matching, source selection and typed ApolloTube/JioSaavn/addon composition. B0/A1/A2 experiments closed; A2 not promoted.
- D4 library models, GRDB transactions, import/export and canonical references; D5.1–D5.3 screen/queue integration and synthetic runtime playback evidence. These are not proof of live provider activation.
- Existing ApoloEngine/ApoloFF, gapless, Atmos (user-confirmed), seek, HTTP Range, FLAC, WebM/Ogg and quality handling: preserve; no new engine labs. #99 and #100 SUCCESS; 506 isolated regression groups, actual synthetic queue and local Opus smoke. #101 SUCCESS first D5.4 Home isolation. #102 SUCCESS ordinary transport CI, not native live or shipping approval.
- Existing CatalogEnricher, MusicBrainz, Apple/iTunes, ListenBrainz, LRCLIB and other lyrics providers: reuse. No replacement UnifiedTrack, enrichment coordinator, backend or duplicate JSON store.

## 1. Finish D5.4 clean cutover — CURRENT
- [x] #103 and #104 SUCCESS: selected-track enrichment and exact Deezer-key GRDB persistence implemented; ordinary CI green. Full target compile still pending; do not repeat.
- [ ] Complete only missing production wiring: permitted public Deezer read-only metadata (27 candidate routes already prepared for explicit private development), existing root catalogue and normal canonical playback dispatch using existing ApolloTube/JioSaavn/addon adapters. Actual live access and independent source scope still unverified; stop on denial, no bypass or previews. No OAuth or Deezer subscription prerequisite for permitted public metadata. Official app registration later if available. Do not create another API/matching/engine laboratory.
- [ ] Finish existing enrichment integration: exact Deezer-key GRDB cache read/write for selected track now implemented (#104 ordinary CI SUCCESS, full compile pending); remaining concrete entry points and clean cutover only. Retain MusicBrainz/Apple, ListenBrainz discovery and lyrics. No duplicate worker or metadata model.
- [ ] Remove remaining Spotify runtime catalogue, resolver, radio, enrichment, cache and obsolete identity paths; RadioPoolBuilder direct Spotify calls replaced with shared typed Deezer catalogue (#106 SUCCESS; #105 stale audit anchor resolved); SurpriseMe/ForYou/Apple chart catalogue callers migrated (#107 SUCCESS); Home/Explore/Search Spotify remote branches removed and root fail-closed (CI pending); remove MPVKit/Libmpv dependencies and proven dead code after replacing required functionality. Preserve separate supported video/nonmusic behavior or explicitly resolve any feature removal. Verify no Spotify fallback/network dependency or MPV runtime/link dependency in clean beta. ApoloEngine sole music renderer.
- [ ] CLEAN LIBRARY DECISION: user confirms no public users yet and elects a fresh music library for the first new beta. This supersedes prior no-reset / mandatory Spotify migration rules. No legacy Spotify-to-Deezer music ID migration or compatibility shim needed. Design a one-time versioned reset of old test songs, likes/favorites, music playlists, listening history, old downloaded music and obsolete catalogue/carrier caches/identity associations; maintain referential integrity and avoid stale cache restore. Before destructive operation make a recoverable export/backup of existing test data where practical; do not delete user-owned files outside the app, settings, addon configuration, credentials, nonmusic data or export/import capabilities. Preserve fresh library functionality and schema. Reset only on cutover, never on every launch/update. This is a roadmap decision; no data deleted by this documentation change.
- [ ] Consolidated integration build/regression: verify permitted metadata access and actual canonical source wiring, clean database startup, supported library operations/import-export, quality CD/HiFi independently of Hi-Res, existing gapless/Atmos behavior, no hidden legacy runtime fallback. If external access blocked, explicitly report; do not call fixtures live or release a broken/mixed beta.

## 2. One clean physical beta
Only after D5.4 cutover and build verification. Generate one IPA for the user's iPhone, not a Spotify/Deezer hybrid; validate real browsing, enrichment, playback/quality, local downloads, gapless/Atmos, fresh library and overnight resource use. Fix concrete observed issues, consolidate subsequent builds. No public distribution without applicable permission.

## 3. Stabilize and prepare main
Close observed regressions, reconcile checkpoint, obtain user approval before merge. No automatic main merge. No ApoloEngine, ApoloFF or separate gapless engineering changes.

## Next exact action
Check main-screen cutover CI; continue remaining actual Spotify dependencies, scoped clean library and activation. If red, fix the demonstrated defect only. No IPA at this point.
