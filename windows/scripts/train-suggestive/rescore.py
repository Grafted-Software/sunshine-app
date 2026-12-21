"""Rescores blind_eval results with another add-on head, from the feature cache: no images, no GPU, seconds.

A cache run (`blind-eval.ps1 -FeaturesModel <backbone onnx> -AlwaysLook`, as sunshine-eval's run-pc.ps1 -Cache does)
writes each region's scores (<run>.jsonl) and Marqo's pooled features (<run>.features.ndjson). The add-on is a small
head on those features (train.py), so a retrained head's outputs are the head applied to them: this writes the
results again with `head` replaced, for eval_summary --tuning --tiers and the scorecard, as a real run would give.
The backbone, the regions and the closer looks don't change with the head (the cache looked everywhere, and the replay
decides which looks count).

--check <results.jsonl> compares with a real blind_eval run of the same head's exported model (a sample is enough):
every region both have must agree within --tolerance (default 0.002; the GPU's and PyTorch's float sums differ), or
it exits 1. That's the replica check: the shortcut must give what the app's own code gives.

--columns START:END reads only those features of each region: a cache made with several backbones side by side
(export.py --features-only --backbone a,b,c, whose .json beside the model gives each one's columns).

Usage: python rescore.py --results <run.jsonl[.gz]> [--results ...] --features <run.features.ndjson[.gz]> [...]
                         --head <head.pt> --out <rescored.jsonl> [--columns START:END] [--check <real.jsonl>]
                         [--tolerance 0.002]
Prints counts and PASS or FAIL only.
"""
import argparse
import gzip
import json
import sys

import numpy as np
import torch

from train import make


def lines(path):
    with (gzip.open(path, "rt", encoding="utf-8") if path.endswith(".gz") else open(path, encoding="utf-8")) as f:
        for line in f:
            if line.strip():
                yield json.loads(line)


def key(r):
    return (r["id"], r["variant"], int(r["region"]))


def load_head(path):
    saved = torch.load(path, weights_only=False, map_location="cpu")
    head = make(saved["kind"], saved.get("features", 192))
    head.load_state_dict(saved["state"])
    return head.eval()


def apply(head, features):
    """{key: [swimwear, underwear, revealing]} for {key: features}, in batches."""
    keys = list(features)
    out = {}
    with torch.no_grad():
        for i in range(0, len(keys), 8192):
            chunk = keys[i:i + 8192]
            x = torch.tensor(np.stack([features[k] for k in chunk]), dtype=torch.float32)
            for k, p in zip(chunk, torch.sigmoid(head(x)).numpy().tolist()):
                out[k] = p
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--results", action="append", required=True)
    p.add_argument("--features", action="append", required=True)
    p.add_argument("--head", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--columns", help="START:END, the slice of each region's features the head reads")
    p.add_argument("--check")
    p.add_argument("--tolerance", type=float, default=0.002)
    a = p.parse_args()

    start, end = (int(v) for v in a.columns.split(":")) if a.columns else (None, None)
    features = {}
    for path in a.features:
        for r in lines(path):
            features[key(r)] = np.asarray(r["f"][start:end], dtype=np.float32)
    outputs = apply(load_head(a.head), features)

    written = missing = 0
    with open(a.out, "w", encoding="utf-8") as out:
        for path in a.results:
            for r in lines(path):
                if r.get("region") is not None:
                    h = outputs.get(key(r))
                    if h is None:
                        missing += 1
                        continue
                    r["head"] = [round(v, 7) for v in h]
                out.write(json.dumps(r, separators=(",", ":")) + "\n")
                written += 1
    print(f"rescored {written} records ({len(features)} regions with features)")
    if missing:
        print(f"FAIL: {missing} regions have no features in the cache")
        sys.exit(1)

    if a.check:
        worst, n = 0.0, 0
        for r in lines(a.check):
            if r.get("region") is None or r.get("head") is None:
                continue
            h = outputs.get(key(r))
            if h is None:
                continue
            worst = max(worst, max(abs(x - y) for x, y in zip(h, r["head"])))
            n += 1
        ok = n > 0 and worst <= a.tolerance
        print(f"replica check: {n} regions compared, largest difference {worst:.5f}: {'PASS' if ok else 'FAIL'}")
        if not ok:
            sys.exit(1)


if __name__ == "__main__":
    main()
