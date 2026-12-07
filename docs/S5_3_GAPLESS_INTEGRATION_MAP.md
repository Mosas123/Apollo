# S5.3b — Gapless integration map (experimental, no activation)

Canonical checkpoint revision 978; approved G0–G6 plan takes precedence. This is an integration design, not a new causal investigation or release authorization.

## Frozen inputs

- Apollo experimental base: 62ca205a4399672f33161ba16e1178bb3c587f9e.
- Engine pin: ce6d6c32a87435a9e0cfdf3ddddc84257685d86a; ApoloEngine.swift blob 29e6011212135050b53f3914a31ba0554be9d315.
- Preserve existing A2 pin, HLS timed metadata OFF, production refs and rollback.

## Candidate dependency order

| Lot | Existing evidence | Required composition gate |
|---|---|---|
| 0. Foundations | G2 ownership/state/cancellation; G3 decoder lifecycle, format-specific seek and trim | Select accepted base; no blind overlay stacking. |
| 1. Reservation lifecycle | Engine #204–208: FIFO identity, ordered bounded staging, epoch reconstruction, held head, bounded retries | Invalidate on clear/stop/load/route change; no orphan reservations or automatic retry loop. |
| 2. Host admission | #209–212: precommit invalidation, atomic PCM admission, coordinated acceptance | No stale commit/PCM; do not clear accepted current track on clearUpcoming; reject duplicate completion. |
| 3. Timeline and startup | #215 rational sample boundary; #243 NoJump + Clock; #244 rate-after-enqueue | Exact eligible boundaries, no invented timestamp continuity when late; preserve explicit pause, local playing state and terminal drain. |
| 4. Apollo adapter | S5.3a candidate reservation contract, S5.1–5.5 existing protections | One authoritative queue transition; validated host event with reservation ID and generation, no second stop/load. |
| 5. Physical and format QA | G3/G6, existing Dolby/JOC gates | Local/remote and mixed-route cases, interruption/seek/repeat/shuffle, authorized spatial fixtures, acoustic continuity, latency/RSS and rollback. |

Historical experiments are runner overlays, not shipping commits. Retrieve their source patches and check compatibility against the chosen base before implementation. #211 exposed rejected successor PCM after commit; #212 coordinated acceptance addresses that experimental window. #215 fallback and liveness anomalies, #243 2.348s outlier and #244 missing local playing state remain explicit. Do not rerun established factorials merely to increase counts.

## Actual app seams (read at frozen Apollo base)

- `Apollo/Audio/Apolo/ApoloAudioBackend.swift` blob a56493a23352d1a5f33d75f4cdf5c9549ffe024e: load/play/pause/seek/stop, no public successor adapter. Engine enqueueNext currently reserves before async probe and dispatches without post-await epoch/membership fence. Do not connect that API unchanged.
- `Apollo/Audio/PlaybackManager.swift` blob a15dfb9f122f36b93f0c3b193df79659e91b7c93: prefetchUpcomingUpgrades resolves/warm caches, uses firstIndex by videoId, not a stable queue occurrence. Reuse existing prebuffer; do not duplicate network work. Repeat/duplicate IDs and Spotify catalog/source identity need separate occurrence ownership.
- `Apollo/Audio/NowPlaying.swift` blob a76ff0f3581d66cf628f454f483355d469ac73dc: stopped handles completion/tracking and selects repeat/next/radio fallback. Current auto-advance must remain default. Future accepted boundary should perform completion and selection exactly once without triggering ordinary load; preserve pause, radio and podcast handling.
- `Apollo/Audio/PlayerController/PlayerController.swift` blob 975aa1977bd917fc14cdb3bab133b8dba6c233a8: playWithApolo deactivates renderer before load; not suitable as gapless transition handler. Preserve selection/renderer/command generations, seek worker and interruption guards; never publish a successor before authoritative boundary.

## Proposed initial eligibility and fallback (not enabled)

One finite local compatible PCM successor, stable queue occurrence and current selection; no radio, cross-route, Atmos/JOC, quality handoff, unresolved format, expired source or unknown identity. Explicitly fall back to existing normal advance when reservation cannot be admitted. This narrow initial gate is not a claim of universal gapless. A host reservation must be revocable before acceptance; after acceptance preserve the new current item unless an explicit stop/replace changes session. Define the linearization point and event ordering before API design. Never infer audible continuity from a callback or PTS alone.

## Next deliverable

Retrieve the actual overlay implementations and accepted G2/G3 base; produce a file-level conflict/dependency inventory and select small reversible changes on an isolated Engine integration branch only under the approved sequencing. No pin update or activation without independent integrated gates and owner approval. No new historical factorial, merge, IPA, HLS or production changes.
