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
