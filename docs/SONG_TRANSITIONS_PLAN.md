# Song transitions — audit and plan

Status: audit done; phases 0, 1 and 3 implemented (section 6). Branch
`perf/song-transitions` from `main` 8ffa525. Engine pin unchanged.

Goal: shrink the silence between an automatic song end and the next song's
first audio, without lowering quality, stability, memory or battery, and
without a mandatory crossfade standing in for gapless playback.

Constraints kept: Apollo only; no ApoloEngine/ApoloFFmpeg edits; no engine SHA
bump; MPVKit stays; `enqueueNext()` is not assumed to be gapless for every
format pair.

## 1. Evidence

Sources: the two build-1057 device logs (`log.previous.txt`, `log.txt`).
There were 5 automatic advances. 4 of them failed at load with the loopback
proxy `-1004` problem (tracked in `docs/LOCAL_AUDIO_PROXY_INVESTIGATION.md`),
so one clean auto-advance is fully timed. The other four still time the
end-detection and dispatch stages.

### 1.1 The clean auto-advance (gen 48, add-on FLAC after a YouTube-id track)

Times are relative to the real audio end. That end is libav `decoderEOF`
(08:42:20.061) plus its reported `remaining=0.850`.

| Stage | At | Cost | Owner |
|---|---|---|---|
| Engine `finishFired` | +376 ms | 376 ms | Engine: `asyncAfter(remaining + 0.3)` (LibavcodecAudioHost L455) |
| Apollo notices `.finished` → `PLAYBACK_END` | +581 ms | 205 ms | Apollo: 300 ms state poll (PlayerController L2832) |
| `PLAYBACK_END` → `playbackManagerEnter` | +618 ms | 37 ms | Apollo |
| Add-on `/stream` resolved **again** at play time | +2,067 ms | 1,449 ms | Apollo: preload result discarded |
| Engine stop + load | +2,072 ms | 5 ms | — |
| `probe.open` on a cold HTTPS FLAC URL | +3,227 ms | 1,155 ms | Apollo picked a cold direct URL |
| First PCM / `PERF_FIRST_AUDIO` | +3,265 ms | 38 ms | — |

**Total: about 3.3 s of silence. About 2.9 s of it is on Apollo's side.**

### 1.2 Other measurements

- **End detection.** `.finished` → `PLAYBACK_END` took 205, 276, 102, 17 and
  110 ms across the 5 auto-advances. That matches a 300 ms poll.
- **Prefetched upgrades.** A first `cachedUpgradeHit` dispatches 27–54 ms
  after `PERF_START` when the cache is under 90 s old. The 522–652 ms totals
  in the log are retries after the proxy `-1004` failure. When the cache is
  90 s or older, a Range re-verification adds 29–193 ms (9 samples).
- **Add-on ids are resolved at play time even on manual Next.** Gens 60, 68
  and 13 spent 528–697 ms in `playerControllerPlay` on that, though preload had
  already resolved them.
- **Load → first audio, by source:**

  | Source | Load → first audio |
  |---|---|
  | Local m4a (download or prebuffer), Apple route | 184–745 ms (Atmos prebuffered: 639 ms) |
  | JioSaavn HTTPS mp4, not prebuffered | 366–1,171 ms |
  | Add-on stream over direct HTTPS (gen 48: FLAC on libav) | 740–1,192 ms |
  | Warm loopback proxy open (CI) | about 7 ms |

- **Prebuffering.** `StreamPrebuffer` full downloads of 5–15 MB m4a took
  372–3,991 ms.
- **Route mix.** 7 of 18 consecutive engine loads switched route (Apple ↔
  libav). This count includes manual skips. Mixed routes are normal in a
  session: JioSaavn/Atmos m4a go Apple, FLAC/WebM go libav.

## 2. Audit findings (line numbers at 8ffa525)

**F1 — End detection is polled.**
- `PlayerController` monitor polls `backend.state` every 300 ms while playing
  (L2832). It then calls `NowPlaying.stopped(isEof:)` (L2889) →
  `playNext(automatic:)` (NowPlaying L950).
- The engine is `@Observable`, and `ApoloAudioBackend.state` forwards it, so
  the state could be observed instead of polled.

**F2 — The engine pads its finish by 300 ms.**
- The libav finish fires at `remaining + 0.3 s`.
- This is engine-owned, so we report it and don't change it.

**F3 — External ids are resolved twice.**
- `NowPlaying.preloadNextTrack()` (L1515) resolves offsets 1–2 through
  `PlaybackManager.resolve(videoId:)` (L1558). For add-on/Qobuz/JioSaavn/
  Audius ids that resolution runs the real resolver (L2712), and the logs show
  `ADDON_STREAM` during preload.
- The result is never stored. `resolveAndPlay`'s external branch (L1746)
  resolves again at play time; this is the 1,449 ms above.

**F4 — The external branch skips every warm path.**
- It calls `PlayerController.play(url: result.streamUrl)` directly. It skips
  `playNetworkResult`, so it never uses `StreamPrebuffer` or `LocalAudioProxy`.
- The engine then opens a cold TLS connection and probes it (`probe.open`
  1,155 ms).

**F5 — Warming excludes the users who need it most.**
- `warmPrebufferIfPrimary` (L2562) returns early when an add-on preference or
  320-lossy is active.
- `prefetchUpcomingUpgrades` skips external ids (L1490).
- So add-on catalog tracks are never prebuffered or prefix-warmed.

**F6 — Upgrade cache freshness.**
- TTL is 240 s.
- Results 90 s or older are re-verified with a Range request (L1794).
- The T-90 s refresh (L1423) only runs for add-on or 320 users, and only up to
  2 songs ahead.

**F7 — Every song is a full engine reload.**
- `stop` → `load` → route decision → probe.
- Even local files spend 184–745 ms on the Apple route before first audio.

**F8 — `enqueueNext` is not ready to rely on.**
- `ApoloAudioBackend` exposes no `enqueueNext`, `clearQueue`, `currentTrack` or
  `nextTracks`.
- Engine `enqueueNext` (ApoloEngine L586) sends the track to the **current**
  route only (L615). It probes media info only for non-remote URLs (L592), so
  an `http://127.0.0.1` proxy URL counts as remote.
- On libav, the next source is opened synchronously at decoder EOF
  (LibavcodecAudioHost L424, `start(next:)` L521). The only budget is the
  audio still buffered (0.85 s in the log). If the open fails, the engine
  falls back to a normal finish.
- The AVPlayer host inserts any URL into the AVQueuePlayer, including formats
  only libav can play (AVPlayerHost L176).
- `ApoloTrack` has no start offset, so SponsorBlock intro skips and `startAt`
  cannot ride on `enqueueNext`.
- A gapless switch keeps `.playing`, so Apollo's monitor would never learn
  that the track changed. It would have to observe `currentTrack`.

**F9 — The gapless setting doesn't reach Apolo.** `SettingsStore.gaplessPlayback`
(default on) only sets mpv `gapless-audio` (PlayerController L923, L1009).

**F10 — Resource caps.**
- `StreamPrebuffer` keeps up to 8 full files on disk (`maxEntries = 8`; the
  header comment still says 3). Each file is ≤ 40 MB and ≤ 600 s. Downloads go
  through `URLSession.shared` with no cellular, Low Power or constrained-network
  check.
- The proxy holds up to 12 streams × 4 MiB in RAM (48 MiB worst case). Its
  prefix warm fetches 1 MiB.

**F11 — Cancellation.**
- `preloadTask` is fenced by `playbackGeneration`.
- Queue edits and shuffle post `apolloQueueChanged`; `handleQueueChanged` has a
  150 ms debounce.
- Toggling repeat posts nothing. `isRepeatOn` is a one-shot repeat-current
  (NowPlaying L945).
- `StreamPrebuffer.warm` only supersedes its single "current" download.
- Resolve results carry no generation, queue or quality identity.

## 3. Plan

Phases are ordered by gain per risk. Phases 0–3 need no engine change.
Phase 4 is designed now and implemented only after the engine work is
validated.

### Phase 0 — Measurement first (point 7)

Add a `TRANSITION_GAP` line for every advance, built only from events Apollo
already receives. `ApoloAudioBackend` already gets every `APOLO_DIAG` event
through its diagnostic handler, so this needs no engine change.

```
TRANSITION_GAP gen=48 cause=automatic totalMs=3265 engineEndMs=376 noticeMs=205
  resolveMs=1449 openMs=1155 startMs=38 routeFrom=ffmpeg routeTo=ffmpeg
  source=https prepared=none resolve=fresh estimate=false
```

- **audioEnd:** the libav `decoderEOF` time plus `remaining`. Where there is no
  `decoderEOF` (Apple route), use `state.finished` and set `estimate=true`.
- **firstAudio:** `renderer.firstPCM`, or the existing `PERF_FIRST_AUDIO`.
- **source:** `local | prebuffer | proxyWarm | proxyCold | https`.
- **prepared:** `none | resolved | warmed`.
- A pure `TransitionGapTracker` gets CI checks in the same style as
  `scripts/test-playback-events.sh`.
- The report becomes a p50/p95 per source × route pair.

### Phase 1 — Reuse the early resolution (point 1)

- Add a `PreparedNextSource` store: one entry per upcoming position, holding
  `(videoId, PlaybackResult, resolvedAt, policyKey)`.
  - `policyKey` = streaming mode + Hi-Res + Atmos + gapless setting, so a
    quality change invalidates it.
  - Preload writes it for external ids; today that result is thrown away.
- The external branch of `resolveAndPlay` consumes a fresh entry instead of
  calling the resolver.
  - Under 90 s old: use it directly.
  - 90 s or older: one Range verify (29–193 ms observed, versus 1,449 ms).
  - Verify fails: resolve as today.
- Add-on URLs report `expiresInSeconds: 0`, so their real lifetime is unknown.
  The near-end refresh (see Phase 2) re-resolves when the entry is older than
  the TTL.
- **Expected gain:** about −1.4 s on add-on/external advances.

### Phase 2 — Warm what will actually play, adaptively (points 2 and 3)

- **Route external results through the same warm path as `playNetworkResult`.**
  FLAC/WebM use the proxy; m4a/mp4 use the prebuffer. The YouTube-only logic
  (album version, soundtrack guard) doesn't apply to these sources.
- **Warm the next song (offset 1) for every user,** not only users without an
  add-on preference. A pure `PrepareNextPolicy` decides:

  | Next source | Wi-Fi | Cellular / Low Power | Constrained |
  |---|---|---|---|
  | AAC/ALAC m4a, Atmos m4a ≤ 40 MB, ≤ 600 s | full prebuffer | proxy prefix 1 MiB | none |
  | FLAC CD / Hi-Res (any size) | proxy prefix 1–2 MiB | proxy prefix 1 MiB | none |
  | WebM/Opus | proxy prefix 1 MiB | proxy prefix 1 MiB | none |
  | Local download | nothing to warm | — | — |

- **Hi-Res is never fully downloaded,** so no 100+ MB files. The extra memory is
  at most 1–2 MiB per prepared song, inside the proxy's existing cap.
- **Schedule:** resolve at track start (as today), then a near-end pass at
  T-45 s. That pass re-resolves stale entries and does the warm, so a skipped
  song never costs a download.
- **Connection reuse comes free on the proxy path.** The engine talks to
  127.0.0.1, and Apollo's `URLSession` keeps the HTTP/2 connection to the CDN
  that the prefix warm already opened. No new sessions or buffers.
- **Dependency:** this phase sends more audio through `LocalAudioProxy`. It
  must land after, or together with, the proxy recovery on
  `fix/local-audio-proxy-recovery`; otherwise the `-1004` failures grow.
  Until then, the prebuffer file path and direct HTTPS stay the fallback.
- **Expected gain:** cold open 1,155 ms → a warm proxy (about 7 ms to open)
  plus decoder start.

### Phase 3 — Notice the end sooner (point 7)

- **Short term:** poll faster only near the end. Use 60 ms when
  `duration − currentTime < 2 s`, and 300 ms otherwise.
- **Better:** a `withObservationTracking` loop on `backend.state` (Apollo-side,
  public API).
- **Expected gain:** about −150 ms on average. The engine's 300 ms padding
  remains (F2).

**Target after Phases 1–3 (warm sources):** auto-advance p50 ≤ 600 ms and
p95 ≤ 1.2 s, down from about 3.3 s. This is still a reload, not gapless.

### Phase 4 — `enqueueNext` behind a flag (points 4 and 5)

Designed now; built after the engine team validates the pairs below. Apollo
side only:

- **Wrappers** in `ApoloAudioBackend`: `enqueueNext`, `clearQueue`,
  `currentTrack`.
- **Monitor:** watch `currentTrack` changes and call a new
  `NowPlaying.advanceAfterGaplessTransition`. It bumps the generation, updates
  metadata, records the completion and does no reload.
- **Enqueue** only when all of these hold:
  - `gaplessPlayback` is on;
  - the remaining time is under about 20 s;
  - the next source is local or a warm proxy URL;
  - no SponsorBlock offset and no `startAt`;
  - not live and not radio station audio;
  - the predicted route is the same as the current one.

| From → To | Route | Phase 4 eligibility |
|---|---|---|
| AAC m4a → AAC m4a | Apple → Apple | Candidate (AVQueuePlayer) |
| FLAC CD → FLAC CD (same rate) | libav → libav | Candidate; open must beat the buffered tail |
| FLAC 44.1 → FLAC 96/24 | libav → libav | Engine validation needed (rate change mid-renderer) |
| Atmos ↔ stereo | Apple ↔ Apple | Reload (spatial setup differs) |
| AAC ↔ FLAC, FLAC → Atmos, WebM ↔ m4a | cross-route | Always reload (Phases 1–3) |

If the engine's EOF open fails, it already falls back to a normal finish, and
Apollo reloads as today. No crossfade is added at any point.

### Safe cancellation (point 6)

A prepared next source is valid only for one transition token:
`(playbackGeneration, the next song's id, repeat state, shuffle state, policyKey)`.
Any change clears the engine queue (Phase 4) and drops the prepared source.
Warm caches stay, because they're keyed by song id and reusable.

| Event | Action |
|---|---|
| Next (manual) | Clear the engine queue; use the prepared source if it is the target. |
| Previous | Clear; prepared entries for later songs stay valid. |
| Shuffle on/off, move, insert, remove | Recompute the next song; if it changed, clear and re-prepare (debounced). |
| Repeat on | Clear, so EOF goes through `repeatCurrent`. Needs a new `queueDidChange` post. |
| Seek far from the end | Clear a pending Phase 4 enqueue; re-arm at T-20 s. |
| Pause near the end | Keep it prepared; EOF stays held by `canAdvanceQueueAutomatically`. |
| Quality/Atmos/Hi-Res setting change | `policyKey` changes; drop and re-resolve. |
| Background / proxy rebind | Drop proxy-based preparations (ties into the proxy recovery generation). |

Late completions are fenced by the token, the same way `preloadTask` is fenced
by generation today.

## 4. Order, checks and acceptance

1. **Phase 0** first, so every later change is measured on the device. Ship it
   with the next QA IPA.
2. **Phase 1** (resolve reuse) and **Phase 3** (end detection), which are
   independent and low risk.
3. **Phase 2,** after the proxy recovery fix.
4. **Phase 4,** behind a flag, after the engine validation, with the
   eligibility table above as the test matrix.

**CI.** Each phase adds pure checks to the scratch flow:
`PrepareNextPolicy`, `TransitionToken` invalidation and the
`TransitionGapTracker` parser.

**Acceptance:**
- `TRANSITION_GAP` p50/p95 improves on device for each source × route.
- No new RAM cache beyond the proxy's existing cap.
- No full downloads on cellular, Low Power or constrained networks.
- No more than one song ahead is warmed.

## 5. Engine notes to report (not changed here)

- The libav finish fires 300 ms after the buffered audio ends (L455).
- `enqueueNext` goes to the current route only, and remote URLs aren't probed.
- The next libav source is opened synchronously at decoder EOF. A cold remote
  open (about 1.1 s) cannot fit a 0.85 s tail.
- There is no track-change callback for the app; `currentTrack` must be
  observed.
- `ApoloTrack` has no start offset.

## 6. Build 1058 evidence and what is implemented

Build 1058 (QA PR #92) adds two clean advances through a **warm** proxy:

- FLAC → FLAC: 0.70 s from the real end to first PCM. 0.41 s of it is the
  engine's finish padding, 0.17 s the 300 ms poll, 0.12 s the load.
- m4a → FLAC and m4a → m4a (Apple route): about 0.6–0.9 s.

So with a prepared source the gap is already under 1 s. What is left is the
engine padding and the poll; the 3.3 s case is the add-on catalog path (F3,
F4).

Two more findings:

- **The near-end refresh warmed the wrong source.** It warmed a YouTube
  fallback (`PERF_PREFIX_READY client=VISIONOS`). The add-on lossless lookup
  then finished, replaced the cache, and the song started from that FLAC,
  cold (`proxy=cold`).
- **Previous loses FLAC after 240 s.** Going back to a song after the
  upgrade cache expired started it from JioSaavn 320 instead of FLAC. Noted,
  not changed.

Implemented:

- **Phase 0:** `TRANSITION_GAP` per automatic advance (`TransitionGap.swift`),
  fed by engine diagnostics, the advance, the dispatch and `PERF_FIRST_AUDIO`.
- **Phase 1:** the preload's external results are kept with their quality
  settings and reused by the play path (`PERF_STEP preparedExternalHit`).
  They are trusted under 90 s and verified with one Range request until
  240 s. At T-90 s the next external song is re-resolved if its entry is
  older than 30 s (`PERF_PREPARE_EXTERNAL`).
- **Phase 3:** the monitor polls every 50 ms in a song's last 2.5 s
  (`PlaybackEndPollPolicy`), and every 300 ms otherwise.
- **Warm fix:** the first upcoming song is warmed with what the play path
  will pick (`cachedUpgrade`). A lossless result that lands later is warmed
  too while it is still the next song (`PERF_PREBUFFER_RETARGET`).
- **CI:** `scripts/test-transition-gap.sh` replays the 1057 and 1058
  timelines.

Phase 2 (routing external sources through the proxy/prebuffer, adaptive
warming) waits for the proxy recovery to be proven on device. Phase 4
(`enqueueNext`) waits for the engine.

## 7. Build 1062 evidence and what is implemented

Build 1062 (engine 6c7c084, FFmpegBuild c12701e), 57 minutes:

- FLAC → FLAC through the warm proxy: 431–531 ms (median about 485 ms).
  `engineEndMs` 310–351 ms is the engine's finish padding, about 70 % of
  the gap; reported to the engine team.
- FLAC → local m4a: 562 ms.
- One outlier, **4.1 s** ("Enamoraito"): its JioSaavn file (10.7 MB) had
  been downloaded, but the 240 s link cache aged out during a 4:15 song.
  The re-resolved link did not match the download and played remotely
  (2.8 s to open).
- Skips into JioSaavn songs that were not ready: 1.3–2.7 s to first audio
  (remote AVPlayer), while whole-file downloads took 0.4–0.6 s.

Implemented:

- **Finished downloads never expire.** `StreamPrebuffer` keeps the source
  of each finished download, and the play path starts from it
  (`PERF_STEP prebufferedHit`) whenever it is still an acceptable source,
  however old its link.
- **Whole-file wait.** A JioSaavn start joins or starts the download and
  waits up to 0.9 s for it (`PERF_STEP localFileWait`) before streaming.
- **Lossless recall.** A song played from a lossless source in the last
  30 minutes waits up to 1.5 s (not 0.42 s) for the lossless lookup on a
  fresh start, so Previous after the cache expired keeps the FLAC.

