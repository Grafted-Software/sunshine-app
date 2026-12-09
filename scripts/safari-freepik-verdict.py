#!/usr/bin/env python3
"""What it would cost and save to make Freepik's verdict binding on the suggestive signals. Blind, numbers only.

field testing (Nov 27): every alert left in Safari came from the soulair-vision add-on or the swimsuit label, counted
beside Freepik's closer look and against it (Freepik had called each flagged image neutral at 1.00). The proposed rule:
such a flag counts only when Freepik doesn't call the image neutral. This prices it on labeled lists: of the swimwear,
lingerie and revealing photos the add-on reports, how many Freepik calls neutral (the cost), and of the neutral photos
the add-on flags, how many (the saving).

  safari-freepik-verdict.py score <results.jsonl> <list.tsv>... [--per-class N]
      Lists are "<class folder><tab><url>" lines (windows/scripts/eval-sets/README.md), such as openimages-seed1.tsv.
      Each image is fetched into memory, scored and dropped; nothing is written but a line of numbers per image, keyed
      by a hash of its address: Marqo's score and its 192 features on the whole image (what the add-on's head reads;
      Safari counts the add-on from the whole image since 1.6.8), and Freepik's four classes. Running it again carries
      on where it stopped. About 1.4 s an image on four CPU cores, nearly all of it Freepik.
  safari-freepik-verdict.py table <results.jsonl>... [--head head.pt] [--level medium|high] [--neutral-rate 0.01]
      With --head (train-suggestive's head.pt, the shipped add-on's weights): the add-on's own outputs at the app's
      cut-offs (swimwear or underwear from 0.60; on High also revealing from 0.75). Without it, a stand-in: one
      logistic output each for swimwear and underwear on the same features, fitted by 5-fold cross-validation and
      scored on held-out photos only, its cut-off set where it flags --neutral-rate of the neutral photos (several
      rates: 0.005,0.01). Then, for what the add-on flags, the share Freepik calls neutral at each confidence. A line
      without Freepik's verdict counts in the head's fit and its cut-off, and is left out of Freepik's columns.

Classes are the lists' folders: `swimwear`, `lingerie` (the add-on's underwear output), `revealing`, and `neutral-*`.
The neutral strata of people, sport (beach and pool scenes among them) and skin can hold swimwear their labels don't
mention, so the table also splits the flagged neutral photos into those and the rest.

PyTorch isn't Core ML, and a stand-in head isn't the shipped one: read the cut-offs against each other, then confirm
the chosen one in BlindEval's Safari run. The Nov 27 numbers in field testing used Freepik's verdict on
773 suggestive photos and on the neutral photos the stand-in flagged, and Marqo's features on 1,797 neutral ones.

Needs what scripts/safari-bakeoff.py needs (it reuses its fetching and models), and scikit-learn for the stand-in:
  uv run --no-project --python 3.12 --with torch --with timm --with pillow --with numpy --with safetensors \\
    --with huggingface_hub --with scikit-learn python scripts/safari-freepik-verdict.py score results.jsonl list.tsv
"""
import hashlib
import importlib.util
import json
import os
import sys
import time

SUGGESTIVE = ["swimwear", "lingerie", "revealing"]
# P(neutral) from which Freepik would overrule a flag.
VETOES = [0.99, 0.95, 0.90, 0.80]
# SensitivityLevel.vision and .revealing (Core/Detection/Episodes.swift): the add-on's own cut-offs.
ADD_ON_CUT, REVEALING_CUT = 0.60, 0.75
# Strata whose photos can hold unlabelled swimwear or underwear.
BODIES = ("neutral-people", "neutral-sport", "neutral-skin")


def bakeoff():
    """scripts/safari-bakeoff.py as a module: its fetch, decode and model classes, so an image is shown to the models
    the way the Safari handler shows it."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "safari-bakeoff.py")
    spec = importlib.util.spec_from_file_location("safari_bakeoff", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# MARK: - Scoring

def score(args):
    import numpy as np
    import torch

    per_class = 0
    if "--per-class" in args:
        i = args.index("--per-class")
        per_class = int(args[i + 1])
        del args[i:i + 2]
    if len(args) < 2:
        sys.exit(__doc__)
    out, lists = args[0], args[1:]
    b = bakeoff()
    entries = b.read_lists(lists, per_class)
    done = set()
    if os.path.exists(out):
        done = {json.loads(line)["key"] for line in open(out, encoding="utf-8") if line.strip()}
    marqo, freepik = b.Marqo(), b.Second("freepik")
    print(f"{len(entries)} images listed, {len(done)} already scored; on {marqo.device}", flush=True)
    scored = missing = 0
    started = time.time()
    with open(out, "a", encoding="utf-8") as results:
        for label, url in entries:
            key = hashlib.sha256(url.encode()).hexdigest()[:16]
            if key in done:
                continue
            data = b.fetch(url)
            image = b.decode(data) if data else None
            if image is None:
                missing += 1
                continue
            # The whole image squashed to Marqo's square, as the handler's add-on run sees it: its pooled features
            # (the head's input, `WithHead` in train-suggestive/export.py) and its own P(explicit).
            whole = b.squashed(np.asarray(image), b.SIZE)[None] / 127.5 - 1.0
            with torch.no_grad():
                tokens = marqo.model.forward_features(whole.to(marqo.device))
                features = marqo.model.forward_head(tokens, pre_logits=True)[0].tolist()
                explicit = torch.softmax(marqo.model.forward_head(tokens), dim=-1)[0, 0].item()
            record = {"key": key, "label": label, "w": image.width, "h": image.height, "mq": [round(explicit, 4)],
                      "feat": [round(v, 4) for v in features],
                      "freepik": dict(zip(freepik.labels, (round(v, 5) for v in freepik.scores(image))))}
            results.write(json.dumps(record) + "\n")
            results.flush()
            scored += 1
            if scored % 50 == 0:
                print(f"{scored} scored, {missing} couldn't be fetched or decoded,"
                      f" {(time.time() - started) / scored:.2f} s each", flush=True)
    print(f"done: {scored} scored, {missing} couldn't be fetched or decoded")


# MARK: - Table

def wilson(k, n, z=1.96):
    if n == 0:
        return 0.0, 0.0
    p = k / n
    denominator = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / denominator
    half = z * ((p * (1 - p) / n + z * z / (4 * n * n)) ** 0.5) / denominator
    return max(0.0, centre - half), min(1.0, centre + half)


def share(k, n):
    low, high = wilson(k, n)
    return f"{k}/{n} = {100 * k / n:.0f}% ({100 * low:.0f}-{100 * high:.0f})" if n else "0/0"


def read(paths):
    """One record per image; a line with Freepik's verdict replaces one without."""
    rows = {}
    for path in paths:
        for line in open(path, encoding="utf-8"):
            if not line.strip():
                continue
            record = json.loads(line)
            old = rows.get(record["key"])
            if old is None or ("freepik" in record and "freepik" not in old):
                rows[record["key"]] = record
    return list(rows.values())


def shipped_outputs(path, features):
    """The add-on's [swimwear, underwear, revealing] from train-suggestive's head.pt on Marqo's features."""
    import torch
    saved = torch.load(path, weights_only=False)
    if saved["kind"] == "linear":
        head = torch.nn.Linear(features.shape[1], 3)
    else:  # train.py's two-layer head
        head = torch.nn.Sequential(torch.nn.Linear(features.shape[1], 64), torch.nn.GELU(), torch.nn.Dropout(0.1),
                                   torch.nn.Linear(64, 3))
    head.load_state_dict(saved["state"])
    with torch.no_grad():
        return torch.sigmoid(head.eval()(torch.tensor(features, dtype=torch.float32))).numpy()


def stand_in_outputs(features, labels):
    """Held-out probabilities for [swimwear, underwear] from a logistic head per output, 5-fold."""
    import numpy as np
    from sklearn.linear_model import LogisticRegression
    from sklearn.model_selection import StratifiedKFold
    from sklearn.pipeline import make_pipeline
    from sklearn.preprocessing import StandardScaler
    targets = [labels == "swimwear", labels == "lingerie"]
    outputs = np.zeros((len(labels), 2))
    for train, test in StratifiedKFold(n_splits=5, shuffle=True, random_state=1).split(features, labels):
        for j, truth in enumerate(targets):
            model = make_pipeline(StandardScaler(), LogisticRegression(C=0.5, max_iter=2000))
            model.fit(features[train], truth[train])
            outputs[test, j] = model.predict_proba(features[test])[:, 1]
    return outputs


def flagged_table(title, flagged, labels, neutral, verdict, has_verdict):
    """For what the add-on flags: how much of it Freepik calls neutral at each confidence."""
    import numpy as np
    print(f"\n{title}")
    for name in SUGGESTIVE:
        of_class = labels == name
        reported = flagged & of_class
        print(f"  {name:10s} reported by the add-on: {share(int(reported.sum()), int(of_class.sum()))}")
        seen = reported & has_verdict
        for cut in VETOES:
            if seen.any():
                print(f"      lost if Freepik overrules from {cut:.2f}: {share(int((verdict[seen] >= cut).sum()), int(seen.sum()))}")
    wrong = flagged & neutral
    seen = wrong & has_verdict
    print(f"  neutral    flagged by the add-on: {int(wrong.sum())} of {int(neutral.sum())}"
          f" (Freepik's verdict on {int(seen.sum())} of them)")
    if not seen.any():
        return
    bodies = np.isin(labels, BODIES)
    for cut in VETOES:
        gone = verdict >= cut
        print(f"      removed if Freepik overrules from {cut:.2f}: {share(int((gone & seen).sum()), int(seen.sum()))};"
              f" people, sport and skin {int((gone & seen & bodies).sum())}/{int((seen & bodies).sum())},"
              f" the rest {int((gone & seen & ~bodies).sum())}/{int((seen & ~bodies).sum())}")


def table(args):
    import numpy as np

    head, level, rates = None, "medium", [0.01]
    if "--head" in args:
        i = args.index("--head")
        head = args[i + 1]
        del args[i:i + 2]
    if "--level" in args:
        i = args.index("--level")
        level = args[i + 1]
        del args[i:i + 2]
    if "--neutral-rate" in args:
        i = args.index("--neutral-rate")
        rates = [float(v) for v in args[i + 1].split(",")]
        del args[i:i + 2]
    if not args or level not in ("medium", "high"):
        sys.exit(__doc__)
    rows = read(args)
    labels = np.array([r["label"] for r in rows])
    features = np.array([r["feat"] for r in rows], dtype=np.float64)
    neutral = np.array([label.startswith("neutral") for label in labels])
    has_verdict = np.array(["freepik" in r for r in rows])
    verdict = np.array([r.get("freepik", {}).get("neutral", np.nan) for r in rows])
    print(f"{len(rows)} photos: " + ", ".join(f"{name} {int((labels == name).sum())}" for name in sorted(set(labels))))
    print(f"with Freepik's verdict: {int((has_verdict & ~neutral).sum())} suggestive, {int((has_verdict & neutral).sum())} neutral")

    print("\nFreepik by itself: the share of each class it calls neutral at each confidence")
    for name in SUGGESTIVE:
        of_class = has_verdict & (labels == name)
        if of_class.any():
            print(f"  {name:10s} n={int(of_class.sum()):4d}  "
                  + "  ".join(f"{cut:.2f} or more: {100 * (verdict[of_class] >= cut).mean():.0f}%" for cut in VETOES))

    if head:
        outputs = shipped_outputs(head, features)
        flagged = outputs[:, :2].max(1) >= ADD_ON_CUT
        if level == "high":
            flagged |= outputs[:, 2] >= REVEALING_CUT
        flagged_table(f"The shipped add-on ({head}) at its cut-offs on {level.capitalize()}:",
                      flagged, labels, neutral, verdict, has_verdict)
        return
    if neutral.sum() < 200:
        sys.exit("\nToo few neutral photos for the stand-in head: score more, or pass --head.")
    signal = stand_in_outputs(features, labels).max(1)
    for rate in rates:
        cut = np.quantile(signal[neutral], 1 - rate)
        flagged_table(f"A stand-in add-on at the cut-off that flags {100 * rate:g}% of the neutral photos:",
                      signal >= cut, labels, neutral, verdict, has_verdict)


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "score":
        score(sys.argv[2:])
    elif len(sys.argv) >= 2 and sys.argv[1] == "table":
        table(sys.argv[2:])
    else:
        sys.exit(__doc__)
