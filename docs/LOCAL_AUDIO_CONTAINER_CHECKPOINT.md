# Local audio container integrity — 2026-12-17

Independent fix, based on metadata-identity c606a6063fe5880c4b2fc0f2aeacef6d5f22777b.
M5.2 CI #21 (50210612857) succeeded: artist-evidence and verified-identity-storage jobs passed; the live/one-off evidence jobs were skipped by design. Metadata work is not modified by this fix.

## Evidence
Beta #1153: deezer:track:841897052 staged 1,885,168 bytes, OggS magic
4f676753, misleading .m4a and audio/mp4 route hint; AVFoundation -11829.
The prebuffer used MIME/URL-derived extension before downloading and
passed provider MIME to the engine. The same risk applies to any carrier.

## Fix
- Complete-file staging: verify HTTP success, size, and bounded header evidence;
  publish only a recognized local container under its actual extension.
  Validate the cached entry again before reuse. Keep original exact source
  provenance and cancellation token behavior.
- Backend finite load and enqueue (including upgrades): validate local
  extension and override the provided MIME with detected container MIME.
  Remote sources, chunk proxy and live streams retain their existing paths.
- Offline downloads/import: validate transferred/generated files, choose
  filename after detection, repair mislabeled legacy downloads only within
  the owned directory and never overwrite a collision.
- Header evidence identifies containers, not full decodability, codec profile,
  Atmos, quality or track identity. Unknown local payloads fail closed; engine
  still decides decoder support. Existing FFmpeg transfer muxer remains
  hint-selected and may fail before producing a file.

## Validation
Isolated local-audio-container workflow: signature fixtures, Ogg/MP4
mislabel regression, malformed/non-audio rejection, remote invariance,
optional real generated audio, existing local-file and R8 regression,
production path parsing/wiring. CI result and physical iPhone playback
pending. No IPA, main merge, or engine change in this step.

## Regression and device packaging
- [Local audio #1](https://github.com/Mosas123/Apollo/actions/runs/50212063962) SUCCESS, job 154858764560: LOCAL_AUDIO_CONTAINER_PASS headers=17 invalid=11 mislabeledOgg=true remoteUnchanged=true; existing local file checks; R8_CANONICAL_STAGING_PASS; LOCAL_AUDIO_WIRING_PASS. Real encoding checks were skipped (FFmpeg CLI unavailable on macOS runner), not a tested result. No app compilation in #1.
- Mosa authorized one diagnostic IPA on 2026-12-17. Preserve exact tested app tree 9cf2c4d86a7280c41c396ab3ce162e9cc4268ee6, existing engine pin, branch isolation, first-attempt guard, and PM01 capture. Build number 1154 chosen as successor to reported beta 1153. Packaging pending; no changes to app source or main. Physical playback remains to be verified.

- [Local audio #2 — beta 1154](https://github.com/Mosas123/Apollo/actions/runs/50212550593) SUCCESS, job 154860360993; exact app tree gate, full iOS compile, PM01 capture link and IPA ZIP validation all PASS. App source commit a30fa8e3b80d73f6f03132c3cd98b7027bac354f. IPA 21,873,690 bytes; SHA256 7ca968afe8ed0f57a43111838f7da1ebe2006d1b17f499101218ff29b7d929b6. [Artifact](https://github.com/Mosas123/Apollo/actions/runs/50212550593/artifacts/17189834890). Mosa confirms installed; physical playback QA pending. No further IPA or main merge requested.

## First physical validation — JACKBOYS, beta 1154 (2026-12-17 EST)
Mosa's device log `log(20261218-030420).txt` and screenshot confirm playback (no source URLs retained here). APP_LOG_SESSION_START build=1154, v15 migration completed. Native album deezer:album:124362732, QUEUE_START context=Playing from album JACKBOYS, seven items, first track 841897042. HIGHEST IN THE ROOM remix starts from JioSaavn High at 1572 ms total. For deezer:track:841897052, JioSaavn 0 verified and YouTube 0 verified; addon won (declared quality addon-aac-320, reported bitrate 256000; neither is codec evidence). ECLIPSE_RESOLVE success appears in concurrent resolution, but exact winning addon name is not conclusively logged. 22:01:30.011 PERF_PREBUFFER_READY container=ogg kb=1840 ms=215; exact carrier-key staging, GAPLESS_PREPARE prepared=1 attempt=1. Prior beta 1153 failure was a similarly sized Ogg payload labeled .m4a/audio/mp4, AVFoundation -11829. This run used detected Ogg, no reported -11829. 22:02:55.247 GAPLESS_ADVANCE to JACKBOYS gen=3; firstPlaying 60 ms, mediaDuration=47.120. Native clock periodic 10/20/30/40 s, final EOF 22:03:42.520 position=46.891 duration=47.120; sampledWall=47.239 sampledMedia=46.891, rate=1.000, jumps=0, gaps=0, nonUnitRateSamples=0. Next track 841897062 advanced automatically and firstPlaying in 61 ms. This is direct physical evidence of the original album-queue incident corrected in this run, including completion and native successor transition. No general guarantee of every provider/format, playlist/artist/radio context, or stream path yet. HIGHEST exhibited one +157.572 s clock jump before its EOF (possibly manual seek, not confirmed); JACKBOYS had none. Separate artwork 404s and Jio warm deferrals are unrelated to this particular successful audio path. No code/main/IPA change; further physical tests remain welcome.

## Main integration — user authorized 2026-12-17 EST
Transplant only the exact validated audio-container commit 9cf2c4d86a7280c41c396ab3ce162e9cc4268ee6 onto main 39177d869e3eb058471c627a73ccb1ae1f14442c. Confirmed all six pre-change existing file blobs are byte-identical; reuse the six exact fixed blobs and the container regression test blob. Include this checkpoint and regression-only workflow, scoped to relevant main changes. Exclude the experimental metadata branch, database migration, diagnostic packaging authorization and build script changes. Main's existing ApoloEngine pin e48e9a8243292e7a1e1a6b370a7417da4cd7be08 is preserved; the physical beta used 6b6a77a79dac85a7d70b2078b8c4bd801192c913. Engine compare shows added diagnostics and AVPlayer loadTracks error handling, no route selection or adapter API changes. Main CI and physical validation with that newer pin are still pending. Ordinary main CI may run automatically; no separate IPA dispatch or actual engine changes requested. Matching branch remains independent.
