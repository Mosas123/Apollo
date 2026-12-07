# S5.3c — Source-level consolidation inventory

Canonical checkpoint rev979. No new causal experiment, runtime change, engine adoption, pin change or activation.

## Verified source provenance

The five source blobs below are identical across the current Apollo engine pin ce6d6c32a87435a9e0cfdf3ddddc84257685d86a, historical #215 head 073b4ca70bbeaebacea25acc6cb0e3f00232d2bd and #244 head 0b49ac1027d194a608de25dd0a9939fc74d93f03. GitHub file reads confirmed all 15 references. This is a shared source baseline, not evidence that diagnostic patches are installed.

| File under Sources/ApoloEngine | Blob |
|---|---|
| ApoloEngine.swift | 29e6011212135050b53f3914a31ba0554be9d315 |
| LibavcodecAudioHost.swift | a0431e145549f2a5b50caf1fcfbc4e48eb5a4995 |
| AudioDecoder.swift | c7bfd8fdf01c2e6c4ee6deea3babb46774340a96 |
| Models.swift | 7b5dd94b2720235ecdd463ee1cf1278bf92e2f37 |
| PlayQueue.swift | 3034025e36f3b7209266e69b649f8f99d5a52447 |

## Recovered generators (immutable references)

Engine #210 head 2336d058f3b7db1b0239dc2075bceda418bd0787: .github/workflows/g0-b10-atomic-delivery.yml blob c2d0cdfd195679f014e727202704cafcc11302b0.
#212 head 8dc3305a0e4df14346294e5a20842f1362b2a48b: .github/workflows/g0-b10-coordinated-acceptance.yml blob 6cd6e39ca572a243e22a88ff3daf9690c26e5631.
#215 head 073b4ca70bbeaebacea25acc6cb0e3f00232d2bd: .github/workflows/g0-b10-rational-boundary.yml blob 11a92f704554b10cfbddcfb7e947cb2b7506c7a1. These workflows contain cumulative Python substitutions across the five files; #215 already includes previous reservation/acceptance work. Do not apply #210 and #212 and #215 consecutively as separate patches.

#244 head 0b49ac1027d194a608de25dd0a9939fc74d93f03, workflow .github/workflows/g0-b105-enqueue-clock-order.yml blob 624f1bf541125135bbd105ae4d190e9379752e65. Its separate overlay chain in execution order:

| Script under scripts/ | Blob |
|---|---|
| g0_b105_intent_trace.py | 1cc8e40b4848d899961158cd066593e6b3785e31 |
| g0_b105_intent_factorial.py | ec37b5e657eb7a0637bb0978ee12bb4e4add4170 |
| g0_b105_event_bounded.py | ac50bd4aa463fa16541f09243525033a3ec97211 |
| g0_b105_clock_finish.py | f9d6b2be2b27694a8297f8713088ed8021245df6 |
| g0_b105_drain_interactions.py | 0e271c6ba849cdbcf0696e2c6023f216e7243be2 |
| g0_b105_seek_bridge.py | 3d75bd4ad080fd2e921145684109c55e5ff4e475 |
| g0_b105_successor_boundary.py | 895880a7d05b71e4b6a622e002c5b270ae18368d |
| g0_b105_enqueue_clock_order.py | 406dacae4638ab2404221d3fcc0d7afb0c7e62d3 |

## Conflict and extraction map

| Seam | Existing #215 family | Existing #244 family | Integration decision |
|---|---|---|---|
| Engine queue / Models / PlayQueue | Unique reservation, bounded ordered staging, epoch rebuild and identity consumption | Different ownership/state overlay chain | Keep one reservation owner; validate callback and public queue transition once. |
| Host nextTrack / start(next:) / clearNext / reset | FIFO, held head, generation lock, pending decoder and coordinated acceptance | NoJump rearm and deferred clock boundary; assumes optional nextTrack in exact selector | Must adapt to unified queue, not paste selector; acceptance for decoding is not audible/public boundary. |
| Host enqueueDecoded | Atomic session check around renderer.enqueue | Finite clock starts after enqueue; live order unchanged | Compose rate publication with successful current-session admission; avoid locks around waits, no rate advance for rejected buffer. |
| Host finish / clock | Rational boundary and previous decoder handling | Clock finish, intent and drain changes | Preserve exact rational frontier separately from observed clock; no retiming to conceal underrun. |
| AudioDecoder seek / buffer timestamps | Exact rational offset, gain/lifecycle changes | No-extra-flush test bridge | Apply noFlush only to accepted profiles per G3 evidence; no global seek policy inferred from WAV. |

Remove file-based gates, synthetic sleeps, injected callbacks, audit IDs/trace-only observers, compile-time factorial switches and test-only retries before production-style implementation. The #243 polling boundary (20ms recursion) is diagnostic only; do not ship unbounded polling. #244 relies on b105 trace selectors absent in frozen source; extract semantics, not literal script replay over #215. Its synthetic delay is not an internal renderer stall fix. Keep separate route/Atmos and live policies.

## Next actionable implementation boundary

Select the approved G2/G3 foundation and stage independently reversible changes. First implement/test reservation identity and pre-host invalidation against the selected base; then coordinated admission; then exact timeline and clock order; then app event contract. Require integrated positive and negative cases rather than duplicate historical factorials. The five shared blobs do not establish whole-repo equivalence, dependency/package parity, G2/G3 acceptance, or merge safety. No code extracted into runtime yet; this inventory documents the actual generator sources and overlaps.
