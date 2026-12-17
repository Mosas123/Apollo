# Apollo — Metadata Identity Roadmap (M0–M6)
Date: 2026-12-17. Baseline main 012d2d32876e06f5901b401a88fc23734f98b07a. Development branch: `metadata-identity`.

## Objective
Deezer provides the primary catalogue; MusicBrainz verifies identity; Apple/iTunes complements missing or conflicting releases. Keep the existing catalogue, UI, playback and engine architecture. No bespoke JACKBOYS workaround, new provider, server, user-facing feature, or parallel matching engine. Preserve Deezer IDs in library, navigation, queues and playback; cross-provider associations are additive and reversible. Existing audio eligibility and recovery remain unchanged until an explicitly scoped M5 integration is independently validated.

## Current progress
M0.1–M0.2 complete. M1.1–M1.3 offline green (39/39 Swift + 10/10 Python in #7 attempt 2); paced live test verified modern artist and two old-album relations but exact ISRC still returned 503. Old artist live proof deferred to M6 device QA per user; M1 live gate remains open. M2 exact four native inventories captured; group-only policy 16/16 checks green in #8 (55 Swift + 10 Python total). Scoped native/MB release evidence assembly 12/12 passed in #9 (67 Swift + 10 Python total); exact iTunes UPC corroboration 17/17 passed in #10 (84 Swift + 10 Python total); capture confirms descriptive 2019 and unrelated single, 2025 unknown; strict live aliases remain unverified. M3 isolated native recording identity policy and 23 new checks prepared, CI pending. Apple evidence is not alias promotion. M2 live proof still outstanding. No runtime promotion. Proceed with isolated M2–M4 conservatively; unverified identities remain separate.

## Ordered plan
| Phase | Scope | Exit gate |
|---|---|---|
| M0 | Audit existing metadata clients, callers, models, caches, identity policies and request budgets; establish reproducible evidence and regression baseline. | Inventory source/ownership, identify duplication, prove incident and negative controls; no production changes. |
| M1 | Artist identities: preserve typed provider IDs, use MusicBrainz artist ID, URL relationships and verified release/recording credits; use iTunes artist/collection links only as corroboration. | Same artist across distinct IDs accepted with independent evidence; homonyms, ambiguous results and outage abstain. No name-only merge. |
| M2 | Release identities: MusicBrainz release group to cluster editions; iTunes ID/UPC and exact Deezer releases corroborate; use actual track lists and release credits, not title alone. | JACKBOYS 2019 recovered when verified; 2025 editions grouped without deleting tracks or hiding explicit/clean/deluxe variants. No fabricated playable release. |
| M3 | Recording identity: reuse DeezerRecordingEvidence, MusicBrainz exact ISRC lookup, existing TextMatch and current recording policy. Preserve performer IDs, release and version, duration, explicitness; carry evidence across screens. | Same recording across editions accepted with evidence; incompatible versions, homonyms, conflicting ISRC, missing collaborators rejected/unknown; existing fixtures remain green. |
| M4 | Consolidate ownership and caches (reuse CatalogIdentityStore, provider caches, shared gate and existing coalescing primitives). Positive verified aliases persist; negatives short-lived only when response is conclusive; network failure not a negative. | Zero duplicate in-flight requests for equivalent keys; bounded counts, TTL and cancellation tests, no network on complete records. All MusicBrainz requests respect existing shared 1.1s gate. |
| M5 | Adopt verified identity in existing Home, Search, Library, album/artist profile, playlist, Queue and radio paths progressively; canonical display and playback selection stay separate. | All affected routes use same verified identity; no changes to engine, player recovery or quality policy; measure no regression in latency. No autoplay of unverified candidates. |
| M6 | Consolidated offline regressions, full compile and physical QA, then one IPA only when expressly requested; main integration only after user approval. | Incident/negative suites, baseline comparison and device evidence; update checkpoint before any handoff. |

## Request discipline
- Native Deezer record is immediate; enrich lazily on missing/conflicting evidence or explicit artist/album detail, not on every row or play.
- Prefer exact IDs, ISRC, URL relation and UPC; use a conservative candidate search as discovery only, never first result as proof. No changing the current title/credit/version gates arbitrarily.
- One shared request owner per provider, bounded queues, no concurrent flood, cache by typed IDs including storefront and provenance. Reuse existing facilities before introducing storage. Do not use Apple promotional art outside applicable terms; public iTunes Search/Lookup only, no Apple Music token or paid API. MusicBrainz public API noncommercial terms and rate policy apply.
- No modifications to main, ApoloEngine, ApoloFF, UI redesign, podcasts, audio quality, stream URLs or retry limits in M0–M4. Keep diagnostic incident details separate from audio/decoder bugs.
- No broad automatic catalogue refresh or full-discography downloads. Batch/pace only as supported. Uncertain identity remains separate and the native Deezer path continues.

## Evidence and metrics
Measure verified artist links, false merges, release groups/editions, false grouping, exact recording eligibility, duplicate requests, provider calls per screen, cache hits, cold/warm latency. Use fixed fixtures and captured real metadata; compare to current baseline without claiming universal accuracy. Record independent provider evidence and explicit negative controls. JACKBOYS is a regression example, not hardcoded production logic.

References: [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API), [rate limits](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting), [iTunes Lookup](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/LookupExamples.html), [Monochrome mobile](https://github.com/monochrome-music/mobile), [R8 checkpoint](DEEZER_NEW_WAY_CHECKPOINT.md).
