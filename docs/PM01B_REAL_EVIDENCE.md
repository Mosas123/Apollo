# PM-01B — Real-world evidence intake (2026-12-15)

Status: **intake established; not a completed validation**. Frozen reference: #148 `623bbe0ce4a733926cf10ccc0bd16922cbe9867b`; synthetic lab #149. No matcher tuning, production changes, new network calls from Apollo, playback or IPA. Public discovery pages are independent evidence of releases, not captured in-app provider result rows or availability.

## 1. Frozen incident cohort

IDs are public Deezer catalogue identifiers. Only aggregate evidence from the private QA export is stored here; no raw log/session timestamps/account/installation data.

| Deezer track ID | Cohort | Observed in QA |
|---|---|---|
| 3818963601 | 1144 incident | Dracula (with JENNIE), two failures |
| 3949592941 | 1144 incident | unavailable |
| 4173612782 | 1144 incident | unavailable |
| 4173612762 | 1144 incident | unavailable |
| 4285683222 | 1144 incident | unavailable |
| 99664958 | 1144 incident | unavailable |
| 3603704 | 1144 incident | unavailable |
| 16244795 | 1144 incident | Sanctum of the Stars (Original Mix), Global Influence |
| 562910722 | 1144 incident | unavailable |
| 42192641 | 1143 QA-007 | El Rey De La Puntualidad, terminal resolution failures |
| 4762499 | 1143 QA-007 | La Negra Tiene Tumbao, cancellation/incomplete attempt, not a confirmed terminal resolution failure |

Positive playback controls from the ten PERF_FIRST_AUDIO events of #1144:
`4235647142,4050901431,4126793791,4356709082,4293649942,4058034531,4385829311,62380987,4960835,4443525121`.
These are controls of observed playback, not independently identity-labeled positives.

#1144: 51 youtubeSearch events, 518 total returned rows (not deduplicated), zero verified; 32 noVerifiedSource, attempted=0; 15 terminal queue recovery events across nine IDs. Counts include warming/preload; 32 != 32 failed user plays. The two #1143 exports reviewed overlap; do not pool counts. Both builds precede #148; #1144 also precedes QA-007. None can validate the new matcher. Current #148 adds rejection summaries, not full candidate provenance.

## 2. Independent public evidence seeds

Each reference is observed from public material, not a replay of the actual Apollo session. Record linkage to the incident is explicitly distinct from label of a reference pair. The latter must be reviewed before inclusion in scored data. Do not invent durations/ISRCs or treat missing data as agreement.

### Dracula — seed D1 (incident-linked; development group, not held-out)
- [Deezer incident ID](https://www.deezer.com/us/track/3818963601): title Dracula (with JENNIE), Tame Impala and JENNIE, 209 s, single and expanded instrumental release.
- [MusicBrainz release group](https://musicbrainz.org/release-group/86b6aeeb-f305-45f6-a9c0-76bd6235227e): release group of the remix, distinguishes the original.
- [Label supplied collaboration](https://www.youtube.com/watch?v=DXO288FnB-A): title Dracula, both performers, expanded release, Columbia copyright 2026. Candidate reference likely same recording; ISRC/duration absent from observed page; confirm exact identity independently.
- [Label supplied solo](https://www.youtube.com/watch?v=ccdpZl47hwc): title Dracula, Tame Impala alone, same expanded release, copyright 2025. Different version from the collaboration. Same title and album are not sufficient.
- [Apple credits](https://music.apple.com/us/song/1874125269): JENNIE appears as remixer in credits. Credit role and surface title differ across catalogues. This is not evidence of a missing guest in the source recording.

### Celia Cruz — seed C1 (QA-007 target identity from log)
- [Sony Music Latin original](https://www.youtube.com/watch?v=eFtqISCLU0k): La Negra Tiene Tumbao, Celia Cruz, release 2001.
- [Sony Special Products remix](https://www.youtube.com/watch?v=l_QjiOA2QKU): same title base and artist, marked DJ Fluid Remix, release 2002; distinct versions relative to each other. Deezer incident page was not accessible during research; exact original incident linkage remains unverified independently.
- [AllMusic variations](https://www.allmusic.com/song/la-negra-tiene-tumbao-mt0002076029): edit/live variants listed; use as discovery, not precise crosswalk.

### Fania All Stars — seed F1 (QA-007)
- [UCLA Frontera archive](https://frontera.library.ucla.edu/recordings/el-rey-de-la-puntualidad): studio recording on Lo Que Pide La Gente, Fania Records catalogue 629.
- [Craft Recordings/Bandcamp release](https://faniaallstars.bandcamp.com/track/el-rey-de-la-puntualidad): track under compilation A Band And Their Music: Campeones, 2008. Possible same recording/reissue; not proven by title/artist. Do not label positive or negative without corroboration.

### Global Influence — seed S1 (1144 incident)
- [Apple Music release](https://music.apple.com/us/album/sanctum-of-the-stars/449012264): 2011, four-track release, LiftedSounds Records. The incident specifically requests Original Mix. Need track-level evidence for mixes, remixes, edit lengths and exact release linkage before labeling. No matched provider row captured.

### Three Drives — seed G1 (observed title in #1144, not linked to a terminal incident ID)
- [Armada official mixed release on Bandcamp](https://arminvanbuuren.bandcamp.com/track/greece-2000-mixed-max-styler-rework-1) and [label-supplied YouTube item](https://www.youtube.com/watch?v=Q6KlgqUthA8): same release title, Year Mix 2026 and date; likely same release recording, pending corroboration.
- [Apple Music ASOT 1259](https://music.apple.com/us/song/1867304453), [Experts Only Radio 048](https://music.apple.com/us/song/1874718305), and [Beatport mixed track](https://www.beatport.com/track/t/28835823?currency=GBP) differ in DJ mix release/context; cannot collapse all Mixed qualifiers. [Beatport artist discography](https://www.beatport.com/artist/max-styler/402072/tracks) also lists Extended Rework (5:27), versus the listed mixed track (2:45). Treat distinct editions as separate until identity is proven.

Direct public Deezer page retrieval succeeded for D1 only; the ten other requests were inaccessible through the research interface. This does not indicate Deezer API failure, catalogue absence or service region. No Jio/addon search data gathered in this round.

## 3. Minimum real capture protocol (not implemented here)

Read-only collection from the same provider response already received in a diagnostic run, with explicit authorization for any IPA. Capture only the 21 fixed IDs and explicitly opted-in controls. No duplicate searches for instrumentation, sustained logging, extra retries, scraping audio, change to provider order, quality or playback. If diagnostics require changes, use a gated test-only branch/build; no production merge. Retain no tokens, cookies, authorization headers, complete raw responses, URLs (including playback/artwork URLs), user IDs, playlists, IP, device identifiers or personal queries. Export only sanitized allowed fields; bounded events and candidate counts, record truncation; no network upload from Apollo.

Hook map on #148/current source:
- Apollo/Audio/PlaybackManager.swift resolveCatalogueSong: capture selected song and query index, then metadata fields of each SearchParser result before DeezerCarrierHandoff.candidates; record reason, stage timings and selection. At parser boundary add a sanitized view of credits/type/duration before reduction to distinguish parsing loss from mismatch; no raw payload logs.
- PlaybackManager.resolveJioSaavnFallback and JioSaavnClient.search: same for Jio results, preserve raw structured credit roles (do not confuse flattened string with full credit set); note missing album/ISRC fields rather than infer.
- AddonSourceResolver.candidates, albumCandidates and corroboratedLookupCandidate: capture before filters for text, album-track and ISRC lookup paths without exposing endpoint URLs, addon secrets or installation identities. Distinguish quality veto from identity veto, request error and empty response.
- Carrier attempt: report enum only for unavailable/timeout/cancelled/quality failure/verified audio; do not collect audio or media URLs.

Per capture: schema version, code SHA/build, ephemeral request/group ID, canonical Deezer ID, provider family and retrieval stage, query ordinal, original result ordinal, source/candidate public catalogue IDs where known (nonpublic addon IDs replaced by local ephemeral IDs), title, structured artists and roles, album, duration seconds or null, ISRC or null, version tags, explicit/media type or null with provenance, old matcher reason/accept, selected flag, transport status, elapsed ms, truncation flag. Record raw and parsed metadata as separate field sets; null means absent, not false. No whole responses. Candidate labels live in a separate reviewed annotation file, not supplied by the model. Group overlapping captures by recording/artists; no incident group is holdout because it informed M2. Sample independent non-incident groups for calibration/holdout before metrics. Keep pair precision, selection precision, retrieval recall, availability and abstention as distinct measurements.

## 4. Gate

Only after rows are captured and independently labeled can PM-01B compare B0/M1/M2 on real provider rows. Do not use the public discovery subset as a benchmark or claim accuracy. For M2 production adoption, require separate untouched holdout, regression coverage and physical testing. A diagnostic IPA is not generated or authorized by this document.
