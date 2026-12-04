# QA playback logs

Device logs from QA builds, kept to compare playback paths under the same
conditions. They are sanitized before they are committed:

- An add-on id (`addon:<base64>`) carries the user's personal add-on
  manifest URL, which is a private key. Each one is replaced by
  `addon:redacted-<type>-<catalogue id>`, so the same track keeps the same
  name across the log.
- The app container path's device-specific UUID becomes `<app>`.

Nothing else is changed: timestamps, telemetry lines, titles and catalogue
ids are as recorded.

## build-1063-direct-https.log

- **Build:** 1063 (Release). ApoloEngine `6c7c0842a9a3376d7cd76c951b8e6da25b8ee797`,
  FFmpegBuild `c12701ebf9b51fab0940948dd630c22f041fcfe9` (see `APP_BUILD_PINS`).
- **Date:** 2026-12-03, 22:08–23:15 local time. iPhone speaker, Wi-Fi. A FaceTime
  call ran from 22:11:58 to 22:28:46.
- **Paths:**
  - External catalogue songs (add-on FLAC, JioSaavn) played straight from
    their remote HTTPS links.
  - YouTube-origin songs upgraded to add-on FLAC played through the loopback
    proxy.

This is the baseline for the next build, which routes external FLAC through
the proxy with lookahead and fresh links (`ProxyLookaheadPolicy`,
`SourceRefreshPolicy` in `Apollo/Audio/LocalAudioProxy.swift`).

### What to compare

| Time | Song (path) | What happened |
| --- | --- | --- |
| 22:51:37–22:57:32 | Busca Por Dentro (add-on FLAC via proxy) | 39 `http.range` reads of 3–10 ms, no `slowDecode`. |
| 22:57:32–23:01:37 | Las Tumbas (add-on FLAC via proxy) | 25 reads of 5–22 ms, no `slowDecode`. |
| 22:46:35 | Un verano en Nueva York (JioSaavn, direct HTTPS MP4) | `apoloLoadReturned` 6503 ms, `TRANSITION_GAP` 8661 ms. |
| 23:06:41 (epoch 11) | Talento De Televisión (add-on FLAC, direct HTTPS) | Reads of 1.2–1.35 s per MiB. HTTP 400 at 3 MiB → `decodeFailure` → mpv at 26 s, stuck. |
| 23:07:44 (epoch 15) | Same song | Probe reads near the end of the file: two answered 206, the third 400 → failed at 0 s → mpv from 0 played. |
| 23:08:29 (epoch 19) | Same song | HTTP 400 at 4 MiB → mpv at 33 s, stuck for 1 min 47 s until a skip. |
| 23:10:52 (epoch 21) | Que Locura Enamorarme De Ti (add-on FLAC, direct HTTPS) | Buffer empty three times: `aheadAfter=0.000` at 23:11:10, 23:12:39 and 23:12:55. HTTP 400 at 16 MiB (2:09.6) → mpv at 130 s. |

The thermal state was `fair` from the FaceTime call on, for the clean and the
failing songs alike.
