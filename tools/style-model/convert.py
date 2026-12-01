"""Converts Essentia's Discogs-EffNet (ONNX, dynamic batch) and its mood
heads to one Core ML model, and writes the release files Apollo downloads on
demand.

    python convert.py --onnx discogs-effnet-bsdynamic-1.onnx \
        --metadata discogs-effnet-bs64-1.json \
        --heads build/download/heads --out build/style-model

The model gets [patches, 128, 96] mel patches and returns, per patch:
- `activations`: the 400 Discogs styles (sigmoid);
- `moods`: the positive-class probability of each head in `HEADS`
  (danceable, aggressive, happy, party, relaxed, sad), computed from the
  network's 1280-d embeddings, as Essentia's TensorflowPredict2D does.

The models are the MTG's (Universitat Pompeu Fabra), CC BY-NC-SA 4.0. Only
their format changes here; the converted files keep that licence, never go
into the app bundle or the repository, and are published as a separate
release.

Checks before writing anything:
- every head rebuilt in PyTorch matches TensorFlow on real embeddings;
- Core ML matches ONNX Runtime (styles) and TensorFlow (moods) on real mel
  patches and on random ones, for batches of 1, 3 and 29 patches.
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
EMBEDDING = 1280
TOLERANCE = 1e-3
MAX_BATCH = 64
VERSION = 2

# (file stem, name in the app, positive class)
HEADS = [
    ("danceability", "danceability", "danceable"),
    ("mood_aggressive", "aggressive", "aggressive"),
    ("mood_happy", "happy", "happy"),
    ("mood_party", "party", "party"),
    ("mood_relaxed", "relaxed", "relaxed"),
    ("mood_sad", "sad", "sad"),
]


# MARK: - EffNet (ONNX)


def onnx_reference(path):
    """Returns run(batch) -> (activations [n, 400], embeddings [n, 1280])."""
    import onnxruntime

    session = onnxruntime.InferenceSession(path, providers=["CPUExecutionProvider"])
    inputs = session.get_inputs()
    for item in inputs:
        print(f"ONNX input: {item.name} {item.shape} {item.type}")
    for item in session.get_outputs():
        print(f"ONNX output: {item.name} {item.shape} {item.type}")
    input_info = inputs[0]
    rank = len(input_info.shape)

    def run(batch):
        feed = batch if rank == 3 else batch[:, None, :, :]
        results = session.run(None, {input_info.name: feed.astype(np.float32)})
        activations = embeddings = None
        for result in results:
            if result.shape[-1] == STYLES:
                activations = result.reshape(len(batch), STYLES)
            elif result.shape[-1] == EMBEDDING:
                embeddings = result.reshape(len(batch), EMBEDDING)
        if activations is None or embeddings is None:
            raise SystemExit("The ONNX model must output 400 styles and 1280-d embeddings.")
        return activations, embeddings

    return run, rank


# MARK: - Heads (TensorFlow frozen graphs)


def read_head(pb_path):
    """Walks a head's graph back from `model/Softmax` and returns its steps
    in forward order: ("matmul", W), ("bias", b), ("activation", name),
    ("softmax", None)."""
    import tensorflow as tf

    graph_def = tf.compat.v1.GraphDef()
    with open(pb_path, "rb") as handle:
        graph_def.ParseFromString(handle.read())
    nodes = {node.name: node for node in graph_def.node}

    def clean(name):
        return name.split(":")[0].lstrip("^")

    def constant(name):
        node = nodes[clean(name)]
        while node.op == "Identity":
            node = nodes[clean(node.input[0])]
        if node.op != "Const":
            raise SystemExit(f"{pb_path}: expected a constant behind {name}, found {node.op}")
        return tf.make_ndarray(node.attr["value"].tensor)

    steps = []
    node = nodes["model/Softmax"]
    while True:
        if node.op == "Softmax":
            steps.append(("softmax", None))
        elif node.op in ("BiasAdd", "Add", "AddV2"):
            steps.append(("bias", constant(node.input[1]).astype(np.float32)))
        elif node.op == "MatMul":
            kernel = constant(node.input[1]).astype(np.float32)
            if node.attr["transpose_b"].b:
                kernel = kernel.T
            steps.append(("matmul", kernel))
        elif node.op in ("Relu", "Relu6", "Elu", "Selu", "Sigmoid", "Tanh"):
            steps.append(("activation", node.op))
        elif node.op == "Identity":
            pass
        elif node.op == "Placeholder":
            break
        else:
            raise SystemExit(f"{pb_path}: unsupported op {node.op} ({node.name})")
        node = nodes[clean(node.input[0])]
    steps.reverse()
    summary = [value if kind == "activation" else kind for kind, value in steps]
    print(f"{os.path.basename(pb_path)}: {summary}")
    return steps, graph_def


def tensorflow_head(graph_def):
    """Returns run(embeddings [n, 1280]) -> softmax [n, classes]."""
    import tensorflow as tf

    graph = tf.Graph()
    with graph.as_default():
        tf.compat.v1.import_graph_def(graph_def, name="")
    session = tf.compat.v1.Session(graph=graph)
    feed = graph.get_tensor_by_name("model/Placeholder:0")
    fetch = graph.get_tensor_by_name("model/Softmax:0")

    def run(embeddings):
        try:
            return session.run(fetch, {feed: embeddings})
        except Exception:  # noqa: BLE001 - a fixed batch of one
            return np.concatenate([session.run(fetch, {feed: row[None, :]}) for row in embeddings])

    return run


def torch_head(steps):
    import torch

    functions = {
        "Relu": torch.relu,
        "Relu6": lambda tensor: torch.clamp(tensor, 0, 6),
        "Elu": torch.nn.functional.elu,
        "Selu": torch.selu,
        "Sigmoid": torch.sigmoid,
        "Tanh": torch.tanh,
    }

    class Head(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.kinds = []
            for index, (kind, value) in enumerate(steps):
                self.kinds.append((kind, value if kind == "activation" else None))
                if kind in ("matmul", "bias"):
                    self.register_buffer(f"value{index}", torch.tensor(value))

        def forward(self, x):
            for index, (kind, activation) in enumerate(self.kinds):
                if kind == "matmul":
                    x = x @ getattr(self, f"value{index}")
                elif kind == "bias":
                    x = x + getattr(self, f"value{index}")
                elif kind == "activation":
                    x = functions[activation](x)
                elif kind == "softmax":
                    x = torch.softmax(x, dim=-1)
            return x

    return Head().eval()


# MARK: - The fused model


def to_torch(path, rank, heads, positives):
    import onnx
    import torch
    from onnx2torch import convert

    graph = convert(onnx.load(path))
    graph.eval()

    class StylesAndMoods(torch.nn.Module):
        """[batch, 128, 96] mel patches → ([batch, 400] styles, [batch, moods])."""

        def __init__(self):
            super().__init__()
            self.inner = graph
            self.heads = torch.nn.ModuleList(heads)
            self.positives = positives

        def forward(self, melspectrogram):
            feed = melspectrogram if rank == 3 else melspectrogram.unsqueeze(1)
            result = self.inner(feed)
            outputs = result if isinstance(result, (tuple, list)) else [result]
            activations = embeddings = None
            for item in outputs:
                if item.shape[-1] == STYLES:
                    activations = item.reshape(item.shape[0], STYLES)
                elif item.shape[-1] == EMBEDDING:
                    embeddings = item.reshape(item.shape[0], EMBEDDING)
            moods = torch.stack(
                [head(embeddings)[:, positive] for head, positive in zip(self.heads, self.positives)],
                dim=1,
            )
            return activations, moods

    return StylesAndMoods().eval()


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
        inputs=[ct.TensorType(name="melspectrogram", shape=(batch, PATCH_FRAMES, BANDS), dtype=np.float32)],
        outputs=[
            ct.TensorType(name="activations", dtype=np.float32),
            ct.TensorType(name="moods", dtype=np.float32),
        ],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.iOS17,
    )
    model.author = "Pablo Alonso-Jiménez, Xavier Serra, Dmitry Bogdanov (MTG, Universitat Pompeu Fabra)"
    model.license = "CC BY-NC-SA 4.0 (https://creativecommons.org/licenses/by-nc-sa/4.0/). Non-commercial use only."
    model.short_description = (
        f"Discogs-EffNet: {labels_count} Discogs music styles and {len(HEADS)} mood heads "
        "from 128x96 mel patches. Converted to Core ML by the Apollo project (format change only)."
    )
    return model


# MARK: - Checks


def test_batches():
    real = frontend.patches(frontend.mel_frames(frontend.synthetic_signal(seconds=30)))
    rng = np.random.default_rng(3)
    noise = rng.uniform(0.0, 5.0, size=(3, PATCH_FRAMES, BANDS))
    return [
        ("1 real patch", real[:1]),
        ("3 random patches", noise),
        (f"{len(real)} real patches", real),
    ]


def reference(effnet, tf_heads, positives, batch):
    activations, embeddings = effnet(batch.astype(np.float32))
    moods = np.stack(
        [run(embeddings)[:, positive] for run, positive in zip(tf_heads, positives)],
        axis=1,
    )
    return activations, moods


def check_heads(effnet, tf_heads, torch_heads):
    import torch

    _, embeddings = effnet(test_batches()[2][1].astype(np.float32))
    for (stem, _, _), tf_run, head in zip(HEADS, tf_heads, torch_heads):
        expected = tf_run(embeddings)
        with torch.no_grad():
            rebuilt = head(torch.tensor(embeddings)).numpy()
        diff = float(np.abs(rebuilt - expected).max())
        print(f"{stem}: max |PyTorch - TensorFlow| = {diff:.2e}; mean {expected.mean(axis=0).round(3).tolist()}")
        if diff > 1e-4:
            raise SystemExit(f"{stem}: the rebuilt head differs from TensorFlow.")


def predict(model, batch, max_batch):
    styles, moods = [], []
    for start in range(0, len(batch), max_batch):
        chunk = batch[start:start + max_batch].astype(np.float32)
        output = model.predict({"melspectrogram": chunk})
        styles.append(np.asarray(output["activations"]).reshape(len(chunk), STYLES))
        moods.append(np.asarray(output["moods"]).reshape(len(chunk), len(HEADS)))
    return np.concatenate(styles), np.concatenate(moods)


def verify(model, effnet, tf_heads, positives, max_batch):
    """Raises ValueError when Core ML disagrees with the references."""
    worst = 0.0
    for name, batch in test_batches():
        expected_styles, expected_moods = reference(effnet, tf_heads, positives, batch)
        styles, moods = predict(model, batch, max_batch)
        style_diff = float(np.abs(styles - expected_styles).max())
        mood_diff = float(np.abs(moods - expected_moods).max())
        worst = max(worst, style_diff, mood_diff)
        means = expected_moods.mean(axis=0).round(3).tolist()
        print(f"{name}: styles {style_diff:.2e}, moods {mood_diff:.2e}; moods {means}")
    if worst > TOLERANCE:
        raise ValueError(f"Core ML differs from the references by {worst:.2e} (tolerance {TOLERANCE:.0e}).")


# MARK: - Release files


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
        "version": VERSION,
        "name": "discogs-effnet-bsdynamic-1 + mood heads",
        "package": "DiscogsEffnet.mlpackage",
        "input": "melspectrogram",
        "output": "activations",
        "moodsOutput": "moods",
        "moods": [name for _, name, _ in HEADS],
        "maxBatch": max_batch,
        "patchFrames": PATCH_FRAMES,
        "bands": BANDS,
        "sampleRate": frontend.SAMPLE_RATE,
        "labels": labels,
        "files": files,
        "license": "CC BY-NC-SA 4.0",
        "licenseURL": "https://creativecommons.org/licenses/by-nc-sa/4.0/",
        "attribution": (
            "Discogs-EffNet and its danceability and mood heads by Pablo Alonso-Jiménez, Xavier Serra, "
            "Dmitry Bogdanov and the Music Technology Group, Universitat Pompeu Fabra (essentia.upf.edu). "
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
    parser.add_argument("--heads", required=True, help="folder with <head>-discogs-effnet-1.pb and .json")
    parser.add_argument("--out", required=True)
    parser.add_argument("--source", action="append", default=[])
    args = parser.parse_args()

    with open(args.metadata, encoding="utf-8") as handle:
        metadata = json.load(handle)
    labels = metadata.get("classes") or metadata.get("labels") or []
    if len(labels) != STYLES:
        raise SystemExit(f"Expected {STYLES} labels, found {len(labels)}.")

    effnet, rank = onnx_reference(args.onnx)

    tf_heads, torch_heads, positives = [], [], []
    for stem, _, positive in HEADS:
        base = os.path.join(args.heads, f"{stem}-discogs-effnet-1")
        with open(base + ".json", encoding="utf-8") as handle:
            classes = json.load(handle)["classes"]
        if positive not in classes:
            raise SystemExit(f"{stem}: no class {positive!r} in {classes}")
        steps, graph_def = read_head(base + ".pb")
        tf_heads.append(tensorflow_head(graph_def))
        torch_heads.append(torch_head(steps))
        positives.append(classes.index(positive))
        print(f"{stem}: classes {classes}, positive {positive!r} at {classes.index(positive)}")
    check_heads(effnet, tf_heads, torch_heads)

    module = to_torch(args.onnx, rank, torch_heads, positives)
    model = None
    for max_batch in (MAX_BATCH, 1):
        try:
            candidate = to_coreml(module, len(labels), max_batch)
            verify(candidate, effnet, tf_heads, positives, max_batch)
        except Exception as error:  # noqa: BLE001 - report and try the fallback
            print(f"Batch up to {max_batch}: failed ({error})")
            continue
        model = candidate
        print(f"Converted with batches of up to {max_batch} patches.")
        break
    if model is None:
        raise SystemExit("Conversion failed.")
    write_release(model, labels, args.out, args.source, max_batch)


if __name__ == "__main__":
    main()
