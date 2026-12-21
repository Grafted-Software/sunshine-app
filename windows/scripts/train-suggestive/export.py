"""Exports Marqo with the trained head (head.pt) as one ONNX file for the Windows client:
  output 0 "probs":      [P(nsfw), P(sfw)], unchanged, so agents before the head keep working;
  output 1 "suggestive": [swimwear, underwear, revealing], the head's probabilities.
Checks both outputs against PyTorch, and output 0 against the shipped Marqo (..\\..\\models\\marqo-nsfw-384.onnx)
when it's there. Prints the file's size and SHA-256, and the manifest entry for the server's win-marqo slot.

With --features-only it exports Marqo's backbone alone, output "features" [1, 192] (the pooled features the head
reads), for the eval's feature cache (blind_eval --features-model; rescore.py), checked against PyTorch.

With --features-only --backbone a,b,c (the backbone bake-off, backbones.py) it exports those backbones instead, side
by side in that order, each wrapped to take Marqo's input, and writes <file>.json beside it with each one's columns
(rescore.py --columns).

Usage: python export.py [--features-only --out <file> [--backbone marqo]]
       python export.py [--head <data folder>\\head.pt] [--out ..\\..\\models\\marqo-soulair-384.onnx]
"""
import argparse
import hashlib
import json
import os

import numpy as np
import onnxruntime as ort
import timm
import torch

from common import SIZE, data_dir
from features import load_marqo
from train import make

HERE = os.path.dirname(os.path.abspath(__file__))
MODELS = os.path.join(HERE, "..", "..", "models")


class Features(torch.nn.Module):
    def __init__(self, marqo):
        super().__init__()
        self.marqo = marqo

    def forward(self, x):
        return self.marqo.forward_head(self.marqo.forward_features(x), pre_logits=True)


def export_features(out, backbone="marqo"):
    if backbone == "marqo":
        model = Features(load_marqo()).eval()
        columns = [{"name": "marqo", "start": 0, "end": 192}]
    else:
        from backbones import Backbone, Concat, exports, names
        chosen = names(backbone)
        if not all(exports(n) for n in chosen):
            raise SystemExit(f"{', '.join(n for n in chosen if not exports(n))} doesn't export to ONNX (stage 1 only)")
        model = Concat([Backbone(n) for n in chosen]).eval()
        columns = model.columns()
    with torch.no_grad():
        torch.onnx.export(model, torch.zeros(1, 3, SIZE, SIZE), out, input_names=["image"], output_names=["features"],
                          opset_version=17, dynamo=False)
    session = ort.InferenceSession(out, providers=["CPUExecutionProvider"])
    worst = 0.0
    with torch.no_grad():
        for x in fixtures():
            want = model(x[None]).numpy()[0]
            got = session.run(None, {"image": x[None].numpy()})[0][0]
            worst = max(worst, float(np.abs(want - got).max()))
    # The bigger backbones sum more in float32, so they get a looser bar than Marqo's 1e-4.
    if worst > (1e-4 if backbone == "marqo" else 2e-3):
        raise SystemExit(f"the export doesn't match ({worst})")
    with open(out + ".json", "w") as f:
        json.dump({"backbone": backbone, "columns": columns}, f, indent=2)
    print(f"{out}: features only ({backbone}), {len(want)} values, matches PyTorch (max difference {worst:.2e})")


class WithHead(torch.nn.Module):
    def __init__(self, marqo, head):
        super().__init__()
        self.marqo, self.head = marqo, head

    def forward(self, x):
        pooled = self.marqo.forward_head(self.marqo.forward_features(x), pre_logits=True)
        return torch.softmax(self.marqo.head(pooled), dim=-1), torch.sigmoid(self.head(pooled))


def fixtures():
    g = torch.linspace(-1.5, 1.5, SIZE)
    gradient = torch.stack([g[None, :].expand(SIZE, SIZE), g[:, None].expand(SIZE, SIZE), -g[None, :].expand(SIZE, SIZE)])
    noise = torch.from_numpy(np.random.default_rng(7).standard_normal((3, SIZE, SIZE)).astype(np.float32))
    return [gradient, noise]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", default=os.path.join(MODELS, "marqo-soulair-384.onnx"))
    p.add_argument("--head", default=os.path.join(data_dir(), "head.pt"))
    p.add_argument("--features-only", action="store_true")
    p.add_argument("--backbone", default="marqo", help="with --features-only: backbones.py names, comma-separated")
    a = p.parse_args()
    timm.layers.set_fused_attn(False)
    if a.features_only:
        if a.out == p.get_default("out"):
            raise SystemExit("--features-only needs its own --out (not the add-on model's file)")
        return export_features(a.out, a.backbone)
    saved = torch.load(a.head, weights_only=False)
    if saved.get("backbone", "marqo") != "marqo":
        raise SystemExit(f"this head reads {saved['backbone']}'s features; only a head on Marqo's exports as the add-on")
    head = make(saved["kind"])
    head.load_state_dict(saved["state"])
    model = WithHead(load_marqo(), head.eval()).eval()
    with torch.no_grad():
        torch.onnx.export(model, torch.zeros(1, 3, SIZE, SIZE), a.out, input_names=["image"],
                          output_names=["probs", "suggestive"], opset_version=17, dynamo=False)

    session = ort.InferenceSession(a.out, providers=["CPUExecutionProvider"])
    shipped_path = os.path.join(MODELS, "marqo-nsfw-384.onnx")
    shipped = ort.InferenceSession(shipped_path, providers=["CPUExecutionProvider"]) if os.path.exists(shipped_path) else None
    worst = 0.0
    with torch.no_grad():
        for x in fixtures():
            want_probs, want_sug = (t.numpy()[0] for t in model(x[None]))
            got_probs, got_sug = session.run(None, {"image": x[None].numpy()})
            worst = max(worst, float(np.abs(want_probs - got_probs[0]).max()), float(np.abs(want_sug - got_sug[0]).max()))
            if shipped is not None:
                old = shipped.run(None, {"image": x[None].numpy()})[0][0]
                worst = max(worst, float(np.abs(old - got_probs[0]).max()))
    if worst > 1e-4:
        raise SystemExit(f"the export doesn't match ({worst})")
    data = open(a.out, "rb").read()
    sha = hashlib.sha256(data).hexdigest()
    name = "marqo-soulair-384"
    print(f"{a.out}: {len(data) / 1e6:.1f} MB, matches PyTorch{' and the shipped Marqo' if shipped else ''} "
          f"(max difference {worst:.2e}), {saved['kind']} head")
    print("win-marqo manifest entry: " + json.dumps(
        {"name": name, "version": sha[:10], "key": f"{name}-{sha[:10]}.onnx", "sha256": sha, "bytes": len(data)}))


if __name__ == "__main__":
    main()
