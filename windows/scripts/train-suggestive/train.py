"""Trains the suggestive head on features.npz (numbers only): a linear layer, and a small two-layer one, from Marqo's
192 features to swimwear / underwear / revealing, each its own probability. Keeps the one with the better average
precision on validation, and reports what it does at the app's suggestive cut-offs:
- per class, recall at 0.10 / 0.20 / 0.25 / 0.35 / 0.50 (High's and Medium's review and urgent cut-offs, and 0.50);
- per neutral bucket, how many images the Medium signal (max of swimwear and underwear) and the High signal (max of
  all three) would flag at the same cut-offs.
Validation images are counted once per layout (page and thumbnail).

Hard negatives (common.HARD_NEGATIVES: beach and pool scenes, men in swim shorts, cooking close-ups, statues and art) count
--neg-weight times in the loss (default 3), so the head learns to leave them alone. Per bucket works too:
--neg-weight menswim=3,cooking=3,hard=1 (a bucket left out counts 1). Only negatives are weighted, so the
outputs can only shift down, never flag more.

Mining (--mine K): fit once, then count K times more every neutral training look the head still scores at or over
--mine-cut (default 0.35, under the app's review cut-offs) on any output, on top of its --neg-weight, and fit again
from scratch. It teaches the head the neutral looks it gets wrong, from the same labelled photos (never eval images).

Usage: python train.py [--epochs 60] [--seed 1] [--neg-weight 3 | --neg-weight menswim=3,cooking=3,hard=1]
                       [--mine 3] [--mine-cut 0.35] [--out <folder>]
Writes head.pt (the chosen head and its report) and head-report.json to --out (default: the data folder).
"""
import argparse
import json
import os

import numpy as np
import torch

from common import CLASSES, FEATURES, HARD_NEGATIVES, data_dir

CUTS = [0.10, 0.20, 0.25, 0.35, 0.50]


def make(kind, features=FEATURES):
    """The head, on `features` inputs: Marqo's 192 unless head.pt says otherwise (the backbone bake-off)."""
    if kind == "linear":
        return torch.nn.Linear(features, len(CLASSES))
    return torch.nn.Sequential(torch.nn.Linear(features, 64), torch.nn.GELU(), torch.nn.Dropout(0.1),
                               torch.nn.Linear(64, len(CLASSES)))


def average_precision(score, truth):
    if truth.sum() == 0:
        return float("nan")
    order = np.argsort(-score)
    hits = truth[order]
    precision = np.cumsum(hits) / np.arange(1, len(hits) + 1)
    return float((precision * hits).sum() / hits.sum())


def fit(kind, x, y, w, epochs, seed, device):
    torch.manual_seed(seed)
    head = make(kind, x.shape[1]).to(device)
    # No class weights: the app compares the outputs with fixed cut-offs, so they have to stay probabilities.
    # Weighting the rare classes up would push every output up, neutral images' too. `w` weights whole looks: the hard
    # negatives up, which can only push outputs down.
    loss_fn = torch.nn.BCEWithLogitsLoss(reduction="none")
    opt = torch.optim.AdamW(head.parameters(), lr=3e-3 if kind == "linear" else 1e-3, weight_decay=1e-4)
    steps = epochs * ((len(x) + 2047) // 2048)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=opt.param_groups[0]["lr"], total_steps=steps)
    for _ in range(epochs):
        perm = torch.randperm(len(x), device=device)
        for i in range(0, len(x), 2048):
            idx = perm[i:i + 2048]
            opt.zero_grad()
            (loss_fn(head(x[idx]), y[idx]).mean(1) * w[idx]).sum().div(w[idx].sum()).backward()
            opt.step()
            sched.step()
    return head.eval()


def report(prob, labels, buckets, variants):
    r = {"ap": {}, "recall": {}, "neutral_flagged": {}}
    for j, c in enumerate(CLASSES):
        truth = labels[:, j].astype(bool)
        r["ap"][c] = average_precision(prob[:, j], truth)
        r["recall"][c] = {f"{t:.2f}": float((prob[truth, j] >= t).mean()) if truth.any() else float("nan") for t in CUTS}
    neutral = labels.sum(1) == 0
    medium, high = prob[:, :2].max(1), prob.max(1)
    for b in sorted(set(buckets[neutral])):
        m = neutral & (buckets == b)
        r["neutral_flagged"][b] = {"n": int(m.sum()),
                                   "medium": {f"{t:.2f}": float((medium[m] >= t).mean()) for t in CUTS},
                                   "high": {f"{t:.2f}": float((high[m] >= t).mean()) for t in CUTS}}
    r["layouts"] = sorted(set(variants))
    # Per layout (Dec 18: iOS's crops, tile-wide and tile-fine, against the page and thumbnail looks): each neutral
    # bucket's share flagged on Medium's outputs, and each class's recall, at the cut-offs.
    r["by_layout"] = {}
    for layout in r["layouts"]:
        at = variants == layout
        r["by_layout"][layout] = {
            "neutral_medium": {b: {f"{t:.2f}": float((medium[neutral & at & (buckets == b)] >= t).mean())
                                   for t in CUTS} for b in sorted(set(buckets[neutral & at]))},
            "recall": {c: {f"{t:.2f}": float((prob[labels[:, j].astype(bool) & at, j] >= t).mean())
                           for t in CUTS} for j, c in enumerate(CLASSES) if (labels[:, j].astype(bool) & at).any()},
        }
    return r


def show(name, r):
    print(f"\n{name}: average precision " + ", ".join(f"{c} {r['ap'][c]:.3f}" for c in CLASSES))
    print("  recall at " + " / ".join(f"{t:.2f}" for t in CUTS))
    for c in CLASSES:
        print(f"    {c:10s} " + " / ".join(f"{r['recall'][c][f'{t:.2f}']:.2f}" for t in CUTS))
    print("  neutral flagged (Medium signal | High signal) at " + " / ".join(f"{t:.2f}" for t in CUTS))
    for b, v in r["neutral_flagged"].items():
        med = " / ".join(f"{v['medium'][f'{t:.2f}'] * 100:4.1f}" for t in CUTS)
        hi = " / ".join(f"{v['high'][f'{t:.2f}'] * 100:4.1f}" for t in CUTS)
        print(f"    {b:9s} n={v['n']:5d}  {med} %  |  {hi} %")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--epochs", type=int, default=60)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--neg-weight", default="3")
    p.add_argument("--mine", type=float, default=0.0)
    p.add_argument("--mine-cut", type=float, default=0.35)
    p.add_argument("--out")
    p.add_argument("--features", help="a features file other than the data folder's features.npz (features.py --out)")
    a = p.parse_args()
    root = data_dir()
    d = np.load(a.features or os.path.join(root, "features.npz"))
    device = "cuda" if torch.cuda.is_available() else "cpu"
    train, val = d["split"] == "train", d["split"] == "val"
    x = torch.tensor(d["features"][train], dtype=torch.float32, device=device)
    y = torch.tensor(d["labels"][train], dtype=torch.float32, device=device)
    if "=" in a.neg_weight:
        weights = {b: float(v) for b, v in (part.split("=") for part in a.neg_weight.split(","))}
        unknown = set(weights) - set(HARD_NEGATIVES)
        if unknown:
            raise SystemExit(f"--neg-weight: {', '.join(sorted(unknown))} isn't one of {', '.join(HARD_NEGATIVES)}")
    else:
        weights = {b: float(a.neg_weight) for b in HARD_NEGATIVES}
    negative = d["labels"][train].sum(1) == 0
    w_np = np.ones(int(train.sum()), dtype=np.float32)
    for b, v in weights.items():
        w_np[negative & (d["bucket"][train] == b)] = v
    w = torch.tensor(w_np, device=device)
    print("hard negatives: " + ", ".join(f"{b} {int((d['bucket'][train] == b).sum())} x{weights.get(b, 1.0):g}"
                                         for b in HARD_NEGATIVES))
    xv = torch.tensor(d["features"][val], dtype=torch.float32, device=device)
    print(f"train {int(train.sum())} looks ({', '.join(f'{c} {int(d['labels'][train][:, j].sum())}' for j, c in enumerate(CLASSES))}), "
          f"validation {int(val.sum())} looks")

    best, mined = None, {}
    for kind in ("linear", "mlp"):
        head = fit(kind, x, y, w, a.epochs, a.seed, device)
        if a.mine:
            with torch.no_grad():
                high = torch.sigmoid(head(x)).max(1).values.cpu().numpy()
            hit = negative & (high >= a.mine_cut)
            mined[kind] = {b: int((hit & (d["bucket"][train] == b)).sum()) for b in sorted(set(d["bucket"][train][hit]))}
            print(f"{kind}: mined {int(hit.sum())} neutral looks at or over {a.mine_cut:g}, x{a.mine:g}")
            w_mined = w.clone()
            w_mined[torch.tensor(hit, device=device)] *= a.mine
            head = fit(kind, x, y, w_mined, a.epochs, a.seed, device)
        with torch.no_grad():
            prob = torch.sigmoid(head(xv)).cpu().numpy()
        r = report(prob, d["labels"][val], d["bucket"][val], d["variant"][val])
        show(kind, r)
        score = np.nanmean(list(r["ap"].values()))
        if best is None or score > best[0]:
            best = (score, kind, head, r)
    score, kind, head, r = best
    out = a.out or root
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, "head.pt")
    mining = {"weight": a.mine, "cut": a.mine_cut, "looks": mined.get(kind, {})} if a.mine else None
    backbone = str(d["backbone"]) if "backbone" in d.files else "marqo"
    torch.save({"kind": kind, "state": {k: v.cpu() for k, v in head.state_dict().items()}, "classes": CLASSES,
                "report": r, "neg_weight": weights, "mining": mining, "backbone": backbone,
                "features": int(x.shape[1])}, path)
    with open(os.path.join(out, "head-report.json"), "w") as f:
        json.dump({"kind": kind, "backbone": backbone, "features": int(x.shape[1]), "neg_weight": weights,
                   "mining": mining, **r}, f, indent=2)
    print(f"\nkept the {kind} head (mean average precision {score:.3f}); wrote {path}")


if __name__ == "__main__":
    main()
