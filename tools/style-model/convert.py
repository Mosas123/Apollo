"""Converts Essentia's Discogs-EffNet (ONNX, dynamic batch) to Core ML and
writes the release files Apollo downloads on demand.

    python convert.py --onnx discogs-effnet-bsdynamic-1.onnx \
        --metadata discogs-effnet-bs64-1.json --out build/style-model

The model is the MTG's (Universitat Pompeu Fabra), CC BY-NC-SA 4.0. Only its
format changes here; the converted files keep that licence, never go into
the app bundle or the repository, and are published as a separate release.

Checks before writing anything:
- Core ML and ONNX Runtime agree on real mel patches and on random ones,
  for batches of 1, 3 and 29 patches (a 30 s preview).
"""

import argparse
import hashlib
import json
import os
import shutil
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import frontend  # noqa: E402

PATCH_FRAMES = frontend.PATCH_FRAMES
BANDS = frontend.BANDS
STYLES = 400
TOLERANCE = 1e-3
MAX_BATCH = 64


def onnx_reference(path):
    import onnxruntime

    session = onnxruntime.InferenceSession(path, providers=["CPUExecutionProvider"])
    inputs = session.get_inputs()
    outputs = session.get_outputs()
    for item in inputs:
        print(f"ONNX input: {item.name} {item.shape} {item.type}")
    for item in outputs:
        print(f"ONNX output: {item.name} {item.shape} {item.type}")
    input_info = inputs[0]
    rank = len(input_info.shape)

    def run(batch):
        feed = batch if rank == 3 else batch[:, None, :, :]
        results = session.run(None, {input_info.name: feed.astype(np.float32)})
        for result in results:
            if result.shape[-1] == STYLES:
                return result.reshape(len(batch), STYLES)
        raise SystemExit("No ONNX output has 400 styles.")

    return run, rank


def to_torch(path, rank):
    import onnx
    import torch
    from onnx2torch import convert

    graph = convert(onnx.load(path))
    graph.eval()

    class Activations(torch.nn.Module):
        """Takes [batch, 128, 96] mel patches, returns [batch, 400] style
        activations (the network's other output, embeddings, is dropped)."""

        def __init__(self, inner):
            super().__init__()
            self.inner = inner

        def forward(self, melspectrogram):
            feed = melspectrogram if rank == 3 else melspectrogram.unsqueeze(1)
            result = self.inner(feed)
            if isinstance(result, (tuple, list)):
                for item in result:
                    if item.shape[-1] == STYLES:
                        return item
                raise RuntimeError("no output with 400 styles")
            return result

    return Activations(graph).eval()


def to_coreml(module, labels_count, max_batch):
    """`max_batch` > 1: a flexible batch (1...max_batch patches per call);
    1: one patch per call (the fallback when a flexible batch won't trace)."""
    import coremltools as ct
    import torch

    example = torch.rand(2 if max_batch > 1 else 1, PATCH_FRAMES, BANDS) * 4.0
    with torch.no_grad():
        traced = torch.jit.trace(module, example)
    batch = ct.RangeDim(lower_bound=1, upper_bound=max_batch, default=1) if max_batch > 1 else 1
    model = ct.convert(
        traced,
        inputs=[ct.TensorType(
            name="melspectrogram",
            shape=(batch, PATCH_FRAMES, BANDS),
            dtype=np.float32,
        )],
        outputs=[ct.TensorType(name="activations", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.iOS17,
    )
    model.author = "Pablo Alonso-Jiménez, Xavier Serra, Dmitry Bogdanov (MTG, Universitat Pompeu Fabra)"
    model.license = "CC BY-NC-SA 4.0 (https://creativecommons.org/licenses/by-nc-sa/4.0/). Non-commercial use only."
    model.short_description = (
        f"Discogs-EffNet: {labels_count} Discogs music styles from 128x96 mel patches. "
        "Converted to Core ML by the Apollo project (format change only)."
    )
    return model


def test_batches():
    real = frontend.patches(frontend.mel_frames(frontend.synthetic_signal(seconds=30)))
    rng = np.random.default_rng(3)
    noise = rng.uniform(0.0, 5.0, size=(3, PATCH_FRAMES, BANDS))
    return [
        ("1 real patch", real[:1]),
        ("3 random patches", noise),
        (f"{len(real)} real patches", real),
    ]


def predict(model, batch, max_batch):
    rows = []
    for start in range(0, len(batch), max_batch):
        chunk = batch[start:start + max_batch].astype(np.float32)
        output = model.predict({"melspectrogram": chunk})["activations"]
        rows.append(np.asarray(output).reshape(len(chunk), STYLES))
    return np.concatenate(rows)


def verify(model, reference, max_batch):
    """Raises ValueError when Core ML and ONNX disagree."""
    worst = 0.0
    for name, batch in test_batches():
        expected = reference(batch.astype(np.float32))
        predicted = predict(model, batch, max_batch)
        diff = float(np.abs(predicted - expected).max())
        worst = max(worst, diff)
        top = np.argsort(-expected.mean(axis=0))[:3]
        print(f"{name}: max |Core ML - ONNX| = {diff:.2e}; top styles {top.tolist()}")
    if worst > TOLERANCE:
        raise ValueError(f"Core ML differs from ONNX by {worst:.2e} (tolerance {TOLERANCE:.0e}).")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def write_release(model, labels, out, sources, max_batch):
    package = os.path.join(out, "package", "DiscogsEffnet.mlpackage")
    if os.path.exists(out):
        shutil.rmtree(out)
    os.makedirs(os.path.dirname(package))
    model.save(package)

    assets = os.path.join(out, "assets")
    os.makedirs(assets)
    files = []
    for folder, _, names in os.walk(package):
        for name in sorted(names):
            full = os.path.join(folder, name)
            relative = os.path.relpath(full, package).replace(os.sep, "/")
            asset = "effnet-" + relative.replace("/", "__")
            shutil.copyfile(full, os.path.join(assets, asset))
            files.append({"asset": asset, "path": relative, "sha256": sha256(full), "bytes": os.path.getsize(full)})

    manifest = {
        "version": 1,
        "name": "discogs-effnet-bsdynamic-1",
        "package": "DiscogsEffnet.mlpackage",
        "input": "melspectrogram",
        "output": "activations",
        "maxBatch": max_batch,
        "patchFrames": PATCH_FRAMES,
        "bands": BANDS,
        "sampleRate": frontend.SAMPLE_RATE,
        "labels": labels,
        "files": files,
        "license": "CC BY-NC-SA 4.0",
        "licenseURL": "https://creativecommons.org/licenses/by-nc-sa/4.0/",
        "attribution": (
            "Discogs-EffNet by Pablo Alonso-Jiménez, Xavier Serra and Dmitry Bogdanov, "
            "Music Technology Group, Universitat Pompeu Fabra (essentia.upf.edu). "
            "Converted to Core ML by the Apollo project; non-commercial use only."
        ),
        "sources": sources,
    }
    with open(os.path.join(assets, "manifest.json"), "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, ensure_ascii=False, indent=1)
    total = sum(item["bytes"] for item in files)
    print(f"Wrote {len(files)} model files ({total / 1e6:.1f} MB) and manifest.json to {assets}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--onnx", required=True)
    parser.add_argument("--metadata", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--onnx-url", default="")
    parser.add_argument("--metadata-url", default="")
    args = parser.parse_args()

    with open(args.metadata, encoding="utf-8") as handle:
        metadata = json.load(handle)
    labels = metadata.get("classes") or metadata.get("labels") or []
    if len(labels) != STYLES:
        raise SystemExit(f"Expected {STYLES} labels, found {len(labels)}.")

    reference, rank = onnx_reference(args.onnx)
    module = to_torch(args.onnx, rank)
    model = None
    for max_batch in (MAX_BATCH, 1):
        try:
            candidate = to_coreml(module, len(labels), max_batch)
            verify(candidate, reference, max_batch)
        except Exception as error:  # noqa: BLE001 - report and try the fallback
            print(f"Batch up to {max_batch}: failed ({error})")
            continue
        model = candidate
        print(f"Converted with batches of up to {max_batch} patches.")
        break
    if model is None:
        raise SystemExit("Conversion failed.")
    write_release(model, labels, args.out, [args.onnx_url, args.metadata_url], max_batch)


if __name__ == "__main__":
    main()
