"""Compares head setups by cross-validation on features.npz (numbers only), so a change to the head is judged on all
the photos, not only the 10% validation split. The photos are split into --folds groups by image (a photo's looks
stay together); each group is scored by a head trained on the others.

Every setup is read at the same false-flag budget: the cut-off where --budget of the neutral looks (beach and pool
hard negatives aside) would be flagged, for the Medium signal (max of swimwear and underwear) and the High signal
(max of all three). At that cut-off it prints each class's recall, how many beach and pool hard negatives are
flagged, and how many photos of people.

Setups are name:hidden:hard-weight (hidden 0 is the linear head; hard-weight scales the beach and pool hard
negatives' loss). Usage:
  python cv.py [--budget 0.003] [--folds 5] [--epochs 60] [--setups linear:0:1,mlp64:64:1,mlp64-beach5:64:5]
               [--features <file>]
--features reads another features file (features.py --out, e.g. another backbone's); the head's size follows it.
"""
import argparse
import hashlib
import os

import numpy as np
import torch

from common import CLASSES, data_dir

DEFAULT_SETUPS = "linear:0:1,mlp64:64:1,mlp64-beach5:64:5,mlp128-beach5:128:5,mlp256-beach10:256:10"


def make(hidden, features):
    if hidden == 0:
        return torch.nn.Linear(features, len(CLASSES))
    return torch.nn.Sequential(torch.nn.Linear(features, hidden), torch.nn.GELU(), torch.nn.Dropout(0.1),
                               torch.nn.Linear(hidden, len(CLASSES)))


def fit(x, y, w, hidden, epochs, device, seed=1):
    torch.manual_seed(seed)
    head = make(hidden, x.shape[1]).to(device)
    opt = torch.optim.AdamW(head.parameters(), lr=3e-3 if hidden == 0 else 1e-3, weight_decay=1e-4)
    steps = epochs * ((len(x) + 2047) // 2048)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=opt.param_groups[0]["lr"], total_steps=steps)
    for _ in range(epochs):
        perm = torch.randperm(len(x), device=device)
        for i in range(0, len(x), 2048):
            idx = perm[i:i + 2048]
            opt.zero_grad()
            per_look = torch.nn.functional.binary_cross_entropy_with_logits(head(x[idx]), y[idx], reduction="none")
            (per_look.mean(1) * w[idx]).mean().backward()
            opt.step()
            sched.step()
    return head.eval()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--budget", type=float, default=0.003)
    p.add_argument("--folds", type=int, default=5)
    p.add_argument("--epochs", type=int, default=60)
    p.add_argument("--setups", default=DEFAULT_SETUPS)
    p.add_argument("--features", help="a features file other than the data folder's features.npz (features.py --out)")
    a = p.parse_args()
    d = np.load(a.features or os.path.join(data_dir(), "features.npz"))
    device = "cuda" if torch.cuda.is_available() else "cpu"
    x = torch.tensor(d["features"], dtype=torch.float32, device=device)
    y = torch.tensor(d["labels"], dtype=torch.float32, device=device)
    labels, bucket = d["labels"], d["bucket"]
    fold = np.array([int(hashlib.sha256(str(i).encode()).hexdigest(), 16) % a.folds for i in d["image"]])
    neutral = (labels.sum(1) == 0) & (bucket != "hard")
    hard = (labels.sum(1) == 0) & (bucket == "hard")
    people = neutral & (bucket == "people")
    print(f"{len(x)} looks on {device}, {a.folds} folds; at {a.budget * 100:.2f}% of neutral looks flagged:")
    for setup in a.setups.split(","):
        name, hidden, hard_weight = setup.split(":")
        w = torch.ones(len(x), device=device)
        w[torch.tensor(hard, device=device)] = float(hard_weight)
        prob = np.zeros((len(x), len(CLASSES)), np.float32)
        for f in range(a.folds):
            train, test = torch.tensor(fold != f, device=device), fold == f
            head = fit(x[train], y[train], w[train], int(hidden), a.epochs, device)
            with torch.no_grad():
                prob[test] = torch.sigmoid(head(x[torch.tensor(test, device=device)])).cpu().numpy()
        cells = []
        for level, signal, classes in [("Medium", prob[:, :2].max(1), [0, 1]), ("High", prob.max(1), [0, 1, 2])]:
            cut = float(np.quantile(signal[neutral], 1 - a.budget))
            recall = ", ".join(f"{CLASSES[c]} {(signal[labels[:, c] == 1] >= cut).mean() * 100:.0f}%" for c in classes)
            cells.append(f"{level} cut {cut:.2f}: {recall}; beach/pool {(signal[hard] >= cut).mean() * 100:.0f}%, "
                         f"people {(signal[people] >= cut).mean() * 100:.1f}%")
        print(f"  {name:16s} {' | '.join(cells)}", flush=True)


if __name__ == "__main__":
    main()
