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
