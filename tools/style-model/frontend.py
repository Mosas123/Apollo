"""Reference front end of Essentia's Discogs-EffNet models, in NumPy.

A line-by-line port of what `TensorflowPredictEffnetDiscogs` computes before
the network (Essentia 2.1, `src/algorithms/machinelearning/
tensorflowpredicteffnetdiscogs.cpp` and `src/algorithms/spectral/
tensorflowinputmusicnn.cpp`):

- 16 kHz mono signal;
- `FrameCutter(frameSize=512, hopSize=256, startFromZero=False)`: the first
  frame is centred on sample 0 (starts at -256, zero-padded), and the last
  frame is the first whose centre reaches the end of the signal;
- `Windowing(type="hann", normalized=False)`, symmetric
  (0.5 - 0.5 cos(2 pi i / (N - 1))); zero-phase rotation doesn't change the
  magnitude spectrum, so it is skipped;
- `Spectrum`: FFT magnitude, 257 bins, no scaling;
- `MelBands(numberBands=96, sampleRate=16000, highFrequencyBound=8000,
  warpingFormula="slaneyMel", weighting="linear", normalize="unit_tri",
  type="power")`: triangles over squared magnitudes, each divided by its
  half width in Hz;
- `log10(1 + 10000 x)`;
- patches of 128 frames every 62 frames; an incomplete last patch is dropped.

Apollo's Swift front end (`RadioStyleFrontEnd`) must match this; its test
fixture is generated from this file, and CI checks this file against
Essentia itself (`check_frontend.py`).
"""

import math

import numpy as np

SAMPLE_RATE = 16000
FRAME_SIZE = 512
HOP_SIZE = 256
BANDS = 96
PATCH_FRAMES = 128
PATCH_HOP = 62


def hz_to_mel_slaney(hz):
    min_log_hz = 1000.0
    lin_slope = 3 / 200.0
    if hz < min_log_hz:
        return hz * lin_slope
    min_log_mel = min_log_hz * lin_slope
    log_step = math.log(6.4) / 27.0
    return min_log_mel + math.log(hz / min_log_hz) / log_step


def mel_to_hz_slaney(mel):
    min_log_hz = 1000.0
    lin_slope = 3 / 200.0
    min_log_mel = min_log_hz * lin_slope
    if mel < min_log_mel:
        return mel / lin_slope
    log_step = math.log(6.4) / 27.0
    return min_log_hz * math.exp((mel - min_log_mel) * log_step)


def band_edges():
    low = hz_to_mel_slaney(0.0)
    high = hz_to_mel_slaney(SAMPLE_RATE / 2)
    step = (high - low) / (BANDS + 1)
    edges = []
    mel = low
    for _ in range(BANDS + 2):
        edges.append(mel_to_hz_slaney(mel))
        mel += step
    return edges


def filter_bank():
    """[BANDS, 257] weights, as Essentia's TriangularBands builds them."""
    bins = FRAME_SIZE // 2 + 1
    scale = (SAMPLE_RATE / 2.0) / (bins - 1)
    edges = band_edges()
    bank = np.zeros((BANDS, bins))
    for band in range(BANDS):
        lower, centre, upper = edges[band], edges[band + 1], edges[band + 2]
        step_up = centre - lower
        step_down = upper - centre
        first = math.ceil(lower / scale)
        last = math.floor(upper / scale)
        for j in range(first, last + 1):
            frequency = j * scale
            if frequency < centre:
                bank[band, j] = (frequency - lower) / step_up
            else:
                bank[band, j] = (upper - frequency) / step_down
        bank[band] /= (step_up + step_down) / 2.0
    return bank


def window():
    i = np.arange(FRAME_SIZE)
    return 0.5 - 0.5 * np.cos(2.0 * np.pi * i / (FRAME_SIZE - 1.0))


def frames(signal):
    """Frames centred on 0, HOP_SIZE, 2*HOP_SIZE...; zero-padded at the edges."""
    count = len(signal)
    result = []
    start = -((FRAME_SIZE + 1) // 2)
    while True:
        frame = np.zeros(FRAME_SIZE)
        for i in range(FRAME_SIZE):
            index = start + i
            if 0 <= index < count:
                frame[i] = signal[index]
        result.append(frame)
        if start + FRAME_SIZE // 2 >= count:
            break
        start += HOP_SIZE
    return np.array(result)


def mel_frames(signal):
    """[frames, BANDS] log-compressed mel bands."""
    windowed = frames(np.asarray(signal, dtype=np.float64)) * window()
    magnitude = np.abs(np.fft.rfft(windowed, axis=1))
    power = magnitude ** 2
    bands = power @ filter_bank().T
    return np.log10(1.0 + 10000.0 * bands)


def patches(mel):
    """[patches, PATCH_FRAMES, BANDS]."""
    result = []
    start = 0
    while start + PATCH_FRAMES <= len(mel):
        result.append(mel[start:start + PATCH_FRAMES])
        start += PATCH_HOP
    return np.array(result).reshape(-1, PATCH_FRAMES, BANDS)


def synthetic_signal(seconds=3):
    """A deterministic test signal that Swift can rebuild exactly: three
    tones (one gated) and a little integer-LCG noise, rounded to float32."""
    count = SAMPLE_RATE * seconds
    values = np.zeros(count, dtype=np.float32)
    seed = 12345
    for n in range(count):
        seed = (seed * 1103515245 + 12345) % 2147483648
        noise = seed / 2147483648.0 * 2.0 - 1.0
        gate = 1.0 if n % 4000 < 2000 else 0.2
        value = (
            0.4 * math.sin(2.0 * math.pi * 220.0 * n / SAMPLE_RATE)
            + 0.25 * math.sin(2.0 * math.pi * 1250.0 * n / SAMPLE_RATE + 0.3)
            + 0.1 * gate * math.sin(2.0 * math.pi * 3700.0 * n / SAMPLE_RATE)
            + 0.05 * noise
        )
        values[n] = value
    return values
