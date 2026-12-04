# LocalAudioProxy: unreachable loopback and useless fallbacks

Investigation branch `fix/local-audio-proxy-recovery`, based on Apollo #91
head `9a686ad38e2da518c80c548e3f473fbc2a1602a2` (build 1057). Line numbers
below refer to that commit. ApoloEngine and ApoloFFmpeg are not touched.

Status: **confirmed on device** (build 1058, section 4.1). Recovery
implemented (section 5.1).

## 1. Hypothesis

`LocalAudioProxy`'s `NWListener` stops accepting connections after iOS
suspends the app, while the actor keeps handing out its old
`http://127.0.0.1:<port>` URL. ApoloEngine and MPVKit both get that URL, and
every recovery step reuses it.

## 2. Evidence

### Build 1057 device log (session 13:31:08–13:47:36)

| | count |
|---|---|
| Apolo opens failed (`openFailed(code: -5)`) | 18 (16 `http/flac`, 2 `http/webm`) |
| `http.range ... networkError errorCode=-1004` | 54, all `start=0 bytes=0`, 0–20 ms each |
| MPVKit fallbacks | 18, every one `END_FILE reason=4 isError=true` 1–6 ms after `loadfile`, 0 `FILE_LOADED` |
| Proxied dispatches (`proxy=warm/cold`) | 18, every one `stepMs` 0–1 |

Up to 13:45:09 (the range in ApoloEngine #22) that is 16 fallbacks, 48
`-1004`, 14 FLAC + 2 WebM; the last two fallbacks (Aerials, 13:46:19–20)
come after.

Timeline: the proxy served 11 ranges with HTTP 206 until 13:32:04 (a
mid-track High→Lossless upgrade through `http/flac`). At 13:32:09 the route
changed (reason 2) and an audio interruption began; playback stayed paused
and the app was in the background until 13:35:40. From 13:39:58 every
proxied open failed. In the same minutes, routes that bypass the proxy
played: direct HTTPS FLAC (`Say Hello 2 Heaven`), HTTPS MP4 (JioSaavn) and
local M4A. The earlier log shows the same pattern after 4½ hours in the
background (08:44 → 13:19), with direct HTTPS FLAC (`Salgo Pa' la Calle`)
playing between the failures.

What this rules out:

- **The remote provider or its URL**: the proxy's prefix fetches
  (`PERF_PREFIX_READY client=addon`, through `URLSession`, not the listener)
  kept succeeding for the same tracks, and a dead upstream behind a live
  proxy is an HTTP 502, not a socket error (check 2 below).
- **The decoder**: no byte ever arrived (`bytes=0` on every attempt).
- **ApoloEngine's HTTP client**: the same client opened direct HTTPS FLAC
  at 13:44:16. MPVKit, a separate network stack, failed on the same URL in
  1–6 ms.
- **A listener in another state**: `dispatchToPlayerController stepMs` of
  0–1 on all 18 proxied dispatches means `ensurePort()` took its fast path
  (`listeningPort != nil && listener.state == .ready`, L363–364). A
  `.waiting`/`.setup` listener would have cost the 300 ms wait (L373); a
  `.failed`/`.cancelled` one would have been replaced by a new listener on
  a new, live port.

So the proxy believed its listener was ready, and nothing accepted
connections on that port.

### Controlled CI checks (`scripts/test-local-audio-proxy.sh`)

The real `LocalAudioProxy.swift`, compiled with Swift 6 strict concurrency
on the macOS 26 runner, against a loopback test upstream:

| case | result |
|---|---|
| live proxy, live upstream | HTTP 206, upstream's bytes |
| live proxy, dead upstream, uncached range | HTTP 502 |
| live proxy, dead upstream, cached chunk | HTTP 206 (cache still served) |
| live proxy, unknown stream token | HTTP 404 |
| loopback port with no listener, 3 attempts | `-1004`, 0 bytes, 0–2 ms each |
| loopback probe, live proxy / dead port | `ok` / `refused (ECONNREFUSED)` |

Only "nothing listening on the port" produces the device signature.
Remote availability (502), chunk-cache availability (206 while the remote
is down) and proxy availability (`-1004`) are distinguishable.

### Platform behaviour

Apple's Developer Technical Support guidance (TN2277 and DTS replies on the
developer forums): once an app is suspended, iOS may reclaim a listening
socket, after which the app is no longer listening even when it resumes;
iOS now does this as soon as the app is suspended; listeners should be
closed when the app becomes eligible for suspension and reopened afterwards.
Apollo does neither, and the actor has no foreground, background or
interruption hook.

## 3. Audit findings

`Apollo/Audio/LocalAudioProxy.swift` (blob `957586dd`):

1. **Readiness is trusted, never verified** (L362–369). `.ready` plus a
   cached port is the whole check. No end-to-end probe, no expiry, no
   reaction to app lifecycle or audio interruptions.
2. **`warm` is not reachability** (L121). `warmedChunk0` means chunk 0 is
   cached or in flight upstream. Prefix fetches go through `URLSession`, so
   they succeed while the listener is dead.
3. **Callbacks carry no identity** (L399–409, L417–426). A late `.ready` or
   `.cancelled` from a replaced listener sets or clears the current
   listener's port and reference. A cleared reference leaves the replacement
   running but orphaned (its handler retains it), and the next call starts
   yet another listener.
4. **Replaced listeners are never cancelled** (L384–390). `.failed`/`.cancelled`
   listeners are dropped by reference only. Their handlers are not cleared.
5. **Stale port on timeout** (L370–376, L428–433). `flushWaiters(port: nil)`
   resumes waiters with `port ?? listeningPort`. A listener stuck in
   `.waiting` or `.setup` (L382 returns early for both) keeps its last port,
   so after 300 ms the caller still gets the old port.
6. **Every waiter's timer flushes every waiter** (L372–375). Harmless today
   (each continuation is resumed once) but a later caller can be released
   early by an earlier caller's timer.

`Apollo/Audio/PlaybackManager.swift` (blob `c42e4605`):

7. **"verified" means the remote URL** (L1128–1148, L1790–1815). A cached
   upgrade under 90 s is used without a check; an older one gets a remote
   Range request. Neither touches the loopback route that playback uses
   (L2369–2384, `?? audioResult.streamUrl` only when the proxy returns nil).
8. **Mid-track upgrades use a warm proxy URL unchecked** (L955–975). The
   earlier log shows one failing the same way (KETU TeCRÉ, 13:21:54) before
   a JioSaavn upgrade succeeded.

`Apollo/Audio/PlayerController/PlayerController.swift` (blob `e87ceff3`):

9. **Fallback replays the same URL** (L3022–3062). `fallbackFromApolo`
   hands MPVKit the exact loopback URL Apolo could not open. Transport
   failures and decoder failures take the same path.

`Apollo/Audio/NowPlaying.swift` (blob `a3ef7144`):

10. **Re-resolve picks the same route** (L1064–1100). Recovery clears
    `StreamCache` only. `resolveAndPlay` finds the same cached upgrade
    (`cachedUpgradeHit`), routes it through the same dead port and fails
    again. The 30 s cooldown then leaves playback stopped with
    `desired=true`; Play does nothing (`uiPlaying.notAudioConfirmed`) until
    the user skips.

Why "back to a song that already played" fails: the first play often used
JioSaavn or a local file; meanwhile the Lossless add-on result was cached.
On return, `cachedUpgradeHit` prefers it, and it goes through the proxy.
Interstate Love Song: HTTPS MP4 at 13:40:16 (played), add-on FLAC through
the proxy at 13:44:19, 13:45:02 and 13:45:05 (three failures).

## 4. Device test (diagnostic commit, observe only)

Commit `diag(proxy)` adds logging without changing behaviour:

- `PROXY_LISTENER gen=N state=... port=P current=true|false` for every
  listener state change (with a generation number);
- `PROXY_URL gen=N state=... port=P readyAgeSec=S warm=...` for every
  proxied playback URL;
- `PROXY_PROBE reason=... gen=N state=... port=P result=ok|refused|failed|timeout ms=...`,
  one loopback request to the handed-out port, on background, foreground,
  interruption end and every Apolo fallback from a loopback URL.

Scenario:

1. Fresh launch. Play a track that uses the proxy (add-on Lossless FLAC or
   YouTube WebM; the log shows `proxy=warm` or `proxy=cold`).
2. Pause, lock the phone, wait at least 5 minutes.
3. Unlock, open Apollo, play the next track, then go back to the previous.
4. Control: repeat 1–3 without locking or leaving Apollo.
5. Send the log.

| `PROXY_PROBE` after resume | `PROXY_URL` | conclusion |
|---|---|---|
| `refused`, `state=ready`, same `gen` and port as before | same gen/port | **confirmed**: stale readiness after reclaim |
| `ok` | — | **refuted** for the listener; look at the client side |
| new `gen`, new port, but failures | old port | URL reuse, not the listener |
| `state=waiting` or `failed` | — | lifecycle handling (findings 3–5), not reclaim |

### 4.1 Result, build 1058 (Dec 3)

The first row of the table above:

- 14:30:38: the listener started (gen 1, port 54371). Every probe answered
  `ok` while audio played, including in the background.
- 14:40:54: paused, then locked for about 8 minutes.
- 14:49:11: on foreground, `PROXY_PROBE result=refused` on the same
  generation and port, still `state=ready`. The listener reported no state
  change at any point.
- Every later proxied open failed the same way: 3 × -1004, then mpv failed
  too with the same loopback URL, and the re-resolve handed out the same port
  again. This covered 5 songs over 14 minutes, with no recovery. JioSaavn
  and prebuffered m4a songs, which do not use the proxy, played normally.

## 5. Recovery design

Goals: keep ApoloEngine as the preferred engine when the failure is
transport, recover in a bounded way, never hand MPVKit a URL already known
to be dead, and keep generations, user intent, loopback security, headers,
the chunk cache, `Range` handling and preloading as they are.

**Listener (LocalAudioProxy)**

1. Generation-fenced listener: every listener gets a generation; state
   callbacks for an old generation are ignored; replacing a listener cancels
   it and clears its handlers.
2. Health check instead of trust: `ensurePort()` probes the port (one
   loopback request, about 1–2 ms when healthy, 150 ms cap) when the proxy
   is *suspect*: after `didEnterBackground`, an audio interruption, a
   reported transport failure, or a long idle. Proactive check on
   `willEnterForeground` so the first play after resume does not pay.
3. Bounded rebind: on a failed probe, cancel and recreate the listener,
   wait for `.ready` (500 ms cap), probe once more. One rebind per call, at
   most 3 per 60 s. Past that, `playbackURL` returns nil for 60 s and
   callers use the remote URL (already the existing `??` path); the proxy
   is bypassed for that window, never disabled for good.
4. No stale ports: the timeout path returns nil unless the current listener
   is `.ready`; `.waiting` past the cap counts as failed.
5. What stays: stream tokens and chunk caches are keyed by token, not port,
   so a rebind changes only the port. `Range` parsing, response headers,
   lookahead and `warmPrefix` are untouched. The listener stays bound to
   127.0.0.1 only; the probe hits a non-`/stream` path and gets a 400 with
   no data.

**Transport vs decoder (PlayerController, PlaybackManager, NowPlaying)**

6. Classify on the Apollo side, no engine change: `ApoloAudioBackend`'s
   diagnostic handler already sees `http.range`; record per epoch whether
   the open ended with `networkError` and zero bytes. Loopback URL + open
   failure before first PCM + zero bytes = transport. Anything with bytes
   received or a decode error keeps today's path.
7. Transport recovery: one retry per selection generation, still on Apolo.
   Recover the proxy (probe/rebind); if healthy, a fresh loopback URL,
   otherwise the direct remote URL for the same token. Same `startAt`, same
   `playRequestSerial` and selection-generation guards, same desired/paused
   state as the current fallback.
8. MPVKit only after that retry fails, and with the direct remote URL,
   never the loopback URL.
9. Cache: a transport failure does not invalidate `upgradeResultCache` (the
   remote is fine). A remote rejection (502 from the proxy, upstream 4xx,
   failed remote verification) does, in `NowPlaying` recovery too, so the
   re-resolve stops choosing the same rejected upgrade.
10. Telemetry: keep the `PROXY_*` lines; record the recovery outcome
    (`rebound`, `bypass`, `mpv`) per generation.

**Tests for the fix**

- CI: a listener seam (a small protocol over `NWListener`) so a fake can
  report `.ready` with no socket behind it. Check that the health probe
  catches it and rebinds once; stale-generation callbacks are ignored;
  `.waiting` never yields an old port; the rebind circuit holds at 3 per
  60 s; the transport/decoder table; the fallback never passes a loopback
  URL to MPVKit; the cached upgrade survives a transport failure and not a
  remote rejection.
- Device: the scenario in section 4 again, plus an interruption (unplug
  headphones mid-song), expecting `PROXY_PROBE ... refused` →
  `rebound` → first PCM on Apolo, and no MPVKit fallback.

### 5.1 Implemented

- `ProxyHealthPolicy` (pure, CI-tested) decides when the port must be proven
  and how often the listener may be replaced. A port is proven when it is
  suspect (after a lifecycle change or a transport failure) or when nothing
  has used it for 10 s. Rebinds are limited to 3 per 60 s; past that,
  callers get the direct URL for 60 s.
- `playbackURL` checks health first and returns nil (direct URL, still
  ApoloEngine) while bypassing. Served requests count as proof.
- The listener is replaced with a new generation and port. Tokens and cached
  chunks are kept. State callbacks carry their generation; waiters never get
  a port of a listener that is not ready.
- Foreground and interruption-end check (and replace) the listener before
  the next song needs it. Background marks it suspect.
- PlayerController: a failed open of a loopback URL gets one ApoloEngine
  retry at the same position. The retry uses a fresh loopback URL, or the
  source itself when the port was fine. mpv runs only after that, and with
  the source, never a loopback URL.
- New log lines: `PROXY_HEALTH`, `PROXY_REBIND`, `PROXY_BYPASS`,
  `PROXY_RECOVERY`, `APOLO_TRANSPORT_RETRY`.
- CI (`scripts/test-local-audio-proxy.sh`) reproduces the device state:
  ready, trusted and refusing. It checks the foreground recovery, the
  failed-open retry, the direct retry, the budget and the bypass.

Not covered yet: resuming from the lock screen without the app coming to
the foreground, while the current song streams through the proxy. That
song's next chunk read fails, and the failed-open path retries it at its
position. Expect a short glitch rather than silence.

## 5.2 Build 1062 follow-ups (Dec 3)

Build 1062 (engine 6c7c084): no stale-port failure in 57 minutes, but
three proxy findings.

- **Source refusal.** YouTube answered 403 after the first MiB. The proxy
  turned it into a 502, the engine retried three times, then Apollo retried
  the same URL directly and on mpv before re-resolving: about 0.5 s lost on
  dead URLs. Now an upstream 401/403/404/410 is remembered per stream for
  60 s and passed on with its own status; `recoverPlaybackURL` reports it
  (`ProxyRecovery.sourceRefusal`, `PROXY_RECOVERY via=none sourceRefused=`)
  and the player goes straight to the mid-play re-resolve at the same
  position (`APOLO_SOURCE_REFUSED`).
- **Seek reads.** A seek read 1 MiB from an unaligned offset, which was
  forwarded upstream uncached; the bisection's next read, 19 KB earlier,
  paid another 259 ms. Every read is now served from the aligned chunk
  holding its start, up to that chunk's end (as the cached path always
  did). The player continues from the boundary, realigned with the cache.
- **Paused song after a rebind.** `noteLifecycle` returns the replaced and
  new ports. The player notes them; Play on a song still loaded from a
  replaced port reloads it at the same position through the new port
  (`PROXY_REPOINT`) instead of reading a dead socket (1061: a 0.6 s cut).

## 5.3 Build 1063: external sources through the proxy (Dec 4)

Build 1063 (engine 6c7c084, log in `docs/qa-logs/`) played external
catalogue songs (add-on FLAC, JioSaavn) straight from their remote links.
The proxy only served YouTube-origin songs upgraded to add-on FLAC, and
those played cleanly (39 reads of 3–10 ms in one song).

- **Underruns.** ApoloEngine fetches one 1 MiB chunk at a time, about a
  second before it needs it. The add-on server took 0.5–1.35 s per MiB, so
  the buffer ran dry three times in one song (`slowDecode aheadAfter=0.000`).
- **HTTP 400 mid-song.** The add-on server answered 400 (a 2250-byte body)
  at 3, 4 and 16 MiB into three plays. It also answered 400 to a probe read
  near the end of a file, right after two good reads there. The engine
  failed with -5. The app then loaded mpv on the same link at the same
  second, and mpv stayed silent until the user skipped or paused (33 s,
  1 min 47 s and about 1 min 51 s).
- **Slow JioSaavn start.** A JioSaavn catalogue song took 8.7 s to start:
  6.5 s of it was the engine opening the remote MP4.

Changes (engine untouched, mpv stays the fallback):

- **External sources use the proxy.**
  - External FLAC/Opus/WebM now start through the proxy
    (`externalStartURL`, `PERF_STEP externalStart route=`).
  - A JioSaavn song starts from its file when the download is done, or
    lands within 0.9 s.
  - The next external song is warmed the same way during the current one.
  - AAC/Atmos MP4, HLS and podcasts still play from their own links.
- **Bounded lookahead** (`ProxyLookaheadPolicy`):
  - One chunk ahead for a fast source; two for a slow one (≥ 400 ms per MiB)
    and for every external stream. Never more.
  - The cache holds 4 chunks per stream: the one being played, 2 ahead and
    1 behind.
- **Fresh links** (`SourceRefreshPolicy`):
  - Streams started from the external path carry a refresher that resolves
    the song again.
  - On a 400 or a refusal, the proxy asks for a fresh link once (concurrent
    reads wait for that one answer). It uses the link only if it reports
    the same total size, so the player keeps reading the same file.
  - At most 3 refreshes per stream per 2 minutes.
  - Log: `PROXY_SOURCE_REFRESH result=ok|sizeMismatch|retryFailed|unavailable|budget`
    and `PERF_REFRESH_EXTERNAL`.
  - If no good link comes back, the player gets the 400. Recovery reports it
    as a refusal (`APOLO_SOURCE_REFUSED`), and the app re-resolves the song
    at the same position instead of trying mpv on the rejected link.
  - A 400 on a stream without a refresher is a failed fetch (502), as before.
- **mpv watchdog** (`FallbackProgressPolicy`):
  - An mpv fallback still on its first second 8 s after loading is stalled
    (`MPV_FALLBACK_STALLED`).
  - The song is re-resolved at that position. If that was already tried in
    the last 30 s, the next song plays instead.

## 6. Related, separate

- Radio: a skip of a track that never produced audio (load failure, 0 s)
  is counted as listener feedback today and can re-centre the station.
  Tracked in the Radio v2 work, not here.
- Ozuna / "Ni Contigo, Ni Sin Ti": HTTP 400 mid-stream on a direct add-on
  URL (link expiry), a different incident.
