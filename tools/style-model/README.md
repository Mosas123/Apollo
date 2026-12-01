# Style model (audio genre for song radios)

Song radios can listen to a 30-second preview of the seed with an on-device
model, to tell its style when its artist usually plays something else (a salsa
song by a reggaeton artist). Opt-in: Settings → Player → Radio → Song style
from audio.

## The model and its licence

- **Discogs-EffNet** (`discogs-effnet-bsdynamic-1.onnx`, 400 Discogs styles) and,
  since v2, its classification heads `danceability`, `mood_aggressive`,
  `mood_happy`, `mood_party`, `mood_relaxed` and `mood_sad`
  (`*-discogs-effnet-1.pb`), by Pablo Alonso-Jiménez, Xavier Serra, Dmitry
  Bogdanov and the Music Technology Group, Universitat Pompeu Fabra:
  https://essentia.upf.edu/models.html
- Licence: **CC BY-NC-SA 4.0**, non-commercial. Apollo is GPL-3.0 and free, and
  anyone may fork it and sell it, so the model is kept apart: it is **never in
  this repository or in the IPA**. The `Style Model` workflow converts it to
  Core ML and publishes it as the `style-model-v2` prerelease with its licence
  notes; the app downloads it only when the user turns the feature on, and
  shows the attribution there.

## Files

| File | What it does |
|---|---|
| `frontend.py` | NumPy port of Essentia's EffNet front end (mel patches). The reference. |
| `check_frontend.py` | CI: `frontend.py` must match Essentia itself (`pip install essentia`). |
| `make_fixture.py` | Writes `tests/Radio/RadioStyleFixture.swift`, which the Swift front end is tested against. |
| `convert.py` | ONNX → PyTorch (onnx2torch); each head's TensorFlow graph rebuilt in PyTorch and checked against TensorFlow; both fused into one Core ML model (mlprogram, float32) with two outputs, `activations` (400 styles) and `moods` (positive-class probability per head); checked against ONNX Runtime and TensorFlow; writes the release files and `manifest.json` (labels, mood names, SHA-256 of every file). |

Chain of trust: Essentia ≈ `frontend.py` (CI, `check_frontend.py`) ≈
`RadioStyleFrontEnd.swift` (CI, `scripts/test-radio-style.sh`), and Core ML ≈
ONNX (CI, `convert.py`).

## Front end (must match training)

16 kHz mono (linear resampling, like `MonoLoader(resampleQuality=4)`); frames
of 512 every 256 centred from sample 0; symmetric Hann; FFT power; 96 Slaney
mel bands from 0 to 8 kHz, each divided by its half width; `log10(1 + 10000 x)`;
patches of 128 frames every 62. The model gets `[patches, 128, 96]` and returns
400 sigmoid activations per patch, averaged over the preview.

## Changing the model

Bump the release tag (`style-model-v3`…) in the workflow and in
`RadioStyleModel.releaseURL`, and `VERSION` in `convert.py` with
`RadioStyleModel.requiredVersion`: an older install is replaced on the next
download. A release that exists is only replaced when the workflow is started
by hand with "replace".
