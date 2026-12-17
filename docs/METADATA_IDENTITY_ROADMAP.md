# Apollo — Metadata Identity Roadmap (M0–M6)
Date: 2026-12-17. Baseline main 012d2d32876e06f5901b401a88fc23734f98b07a. Development branch: `metadata-identity`.

## Objective
Deezer provides the primary catalogue; MusicBrainz verifies identity; Apple/iTunes complements missing or conflicting releases. Keep the existing catalogue, UI, playback and engine architecture. No bespoke JACKBOYS workaround, new provider, server, user-facing feature, or parallel matching engine. Preserve Deezer IDs in library, navigation, queues and playback; cross-provider associations are additive and reversible. Existing audio eligibility and recovery remain unchanged until an explicitly scoped M5 integration is independently validated.

## Current progress
M0.1–M0.2: source inventory and fixture integrity complete; see [live checkpoint](METADATA_IDENTITY_CHECKPOINT.md). M1.1 real artist evidence confirmed; M1.2 policy and provider ID preservation green (20/20 Swift checks); M1.3b passes 39/39 Swift and 10/10 Python in #6; live MusicBrainz modern artist verified, old artist URL blocked by HTTP 503. No M1 closure or runtime adoption. M2 read-only evidence preparation: exact native UPCs and all four row inventories captured in #5, 17 shared descriptive signatures with distinct IDs and one added track. 10/10 fixture checks confirmed green in #6. No M1 closure; subsequent live calls explicitly marked to avoid repeated 503. One last explicitly approved live pacing experiment; if provider unavailability persists, defer live proof to device QA and proceed with isolated M2–M4, never promote unverified identity.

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
