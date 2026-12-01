"""CI check: the NumPy front end (frontend.py) matches Essentia itself.

Runs Essentia's own FrameCutter + TensorflowInputMusiCNN (what
TensorflowPredictEffnetDiscogs uses internally) on the synthetic test
signal and on noise, and compares every mel frame. Needs `pip install
essentia numpy`.
"""

import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import frontend  # noqa: E402

TOLERANCE = 2e-3  # log10 units; Essentia computes in float32


def essentia_frames(signal):
    import essentia.standard as es

    bands = es.TensorflowInputMusiCNN()
    signal = np.asarray(signal, dtype=np.float32)
    result = []
    for frame in es.FrameGenerator(signal, frameSize=512, hopSize=256, startFromZero=False):
        result.append(np.array(bands(frame)))
    return np.array(result)


def compare(name, signal):
    ours = frontend.mel_frames(signal)
    theirs = essentia_frames(signal)
    if ours.shape != theirs.shape:
        print(f"{name}: shape differs: ours {ours.shape}, Essentia {theirs.shape}")
        return False
    diff = np.abs(ours - theirs)
    worst = np.unravel_index(np.argmax(diff), diff.shape)
    print(f"{name}: {ours.shape[0]} frames, max |diff| {diff.max():.6f} at frame {worst[0]} band {worst[1]}")
    return diff.max() <= TOLERANCE


def main():
    rng = np.random.default_rng(7)
    checks = [
        ("synthetic", frontend.synthetic_signal()),
        ("noise", (rng.standard_normal(16000 * 5) * 0.1).astype(np.float32)),
        ("short", frontend.synthetic_signal()[:1000]),
    ]
    results = [compare(name, signal) for name, signal in checks]
    if not all(results):
        sys.exit("The NumPy front end doesn't match Essentia.")
    print("Front end matches Essentia.")


if __name__ == "__main__":
    main()
