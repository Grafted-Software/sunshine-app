"""Picks the suggestive head's training candidates from Open Images V7 (labels only; no image is downloaded or opened
here).

Reads each split's human-verified image labels and bounding boxes (train, validation, test).
- A class is positive when one of its labels is verified present, or a human drew a box for it. For Swimwear,
  Brassiere and Miniskirt, which have boxes, the largest non-drawing box must cover --min-box of the image (2%: a
  garment's box, not the person's), so distant figures don't count. An image with only a small box for a class is
  ambiguous and is left out. An image without any boxes can't be checked and counts by its label.
- Neutral images are the blind eval's strata (people, sport, food, skin, drawings, screens), plus hard negatives: a
  beach, pool, swim, gym, dress or shorts scene with swimwear and underwear verified absent; men in swim shorts
  (menswim); and statues, sculpture, religious art and paintings (art), where a bare chest doesn't count.
- Left out everywhere: images labelled with a child or Nipple, and every image in the blind eval's lists.
- Train and validation (for the head) are split 90/10 by image ID, the same way every run.

Writes candidates.tsv (id, swimwear, underwear, revealing, bucket, split, oi_split) to the data folder
(common.data_dir()): up to SPARE x TARGETS per bucket, images with boxes first (Open Images' public copy holds the
box-annotated train images and all of validation and test; other train images mostly answer 404), then by a seeded
rank. fetch.py downloads in that order until each bucket has its target.

Usage: python pick.py [--eval-list ../eval-sets/openimages-seed1.tsv] [--min-box 0.02] [--seed 1]
"""
import argparse
import hashlib
import os
import urllib.request

import polars as pl

from common import (ART_NEUTRAL, BOXED, CLASSES, GROUPS, HARD_ABSENT, HARD_CONTEXT, MAN, MEN_NEUTRAL, MINORS, NEUTRAL,
                    NUDITY, SPARE, TARGETS, WOMAN, data_dir)

V7 = "https://storage.googleapis.com/openimages/v7"
SPLITS = {
    "train": (f"{V7}/oidv7-train-annotations-human-imagelabels.csv",
              "https://storage.googleapis.com/openimages/v6/oidv6-train-annotations-bbox.csv"),
    "validation": (f"{V7}/oidv7-val-annotations-human-imagelabels.csv",
                   "https://storage.googleapis.com/openimages/v5/validation-annotations-bbox.csv"),
    "test": (f"{V7}/oidv7-test-annotations-human-imagelabels.csv",
             "https://storage.googleapis.com/openimages/v5/test-annotations-bbox.csv"),
}


def fetch(url, path):
    if os.path.exists(path):
        return path
    print(f"downloading {os.path.basename(path)} (label text only)", flush=True)
    urllib.request.urlretrieve(url, path + ".part")
    os.replace(path + ".part", path)
    return path


def rank(seed, image_id):
    return hashlib.sha256(f"{seed}:{image_id}".encode()).hexdigest()


def load(split, root, relevant):
    """{image id: (verified-present labels, verified-absent labels)}, {image id: {boxed label: largest box}}, and
    the ids that have any box, for one split."""
    labels_url, boxes_url = SPLITS[split]
    labels_csv = fetch(labels_url, os.path.join(root, f"{split}-imagelabels.csv"))
    boxes_csv = fetch(boxes_url, os.path.join(root, f"{split}-bbox.csv"))
    boxes = pl.scan_csv(boxes_csv, schema_overrides={"IsDepiction": pl.Int8})
    boxable = set(boxes.select("ImageID").unique().collect(engine="streaming")["ImageID"].to_list())
    big = (boxes.filter(pl.col("LabelName").is_in(list(BOXED)) & (pl.col("IsDepiction") == 0))
           .with_columns(((pl.col("XMax") - pl.col("XMin")) * (pl.col("YMax") - pl.col("YMin"))).alias("area"))
           .group_by("ImageID", "LabelName").agg(pl.col("area").max()).collect(engine="streaming"))
    areas = {}
    for image_id, label, area in big.iter_rows():
        areas.setdefault(image_id, {})[label] = area
    labels = pl.scan_csv(labels_csv).filter(pl.col("LabelName").is_in(list(relevant)))
    pos = labels.filter(pl.col("Confidence") == 1).group_by("ImageID").agg(pl.col("LabelName"))
    neg = labels.filter(pl.col("Confidence") == 0).group_by("ImageID").agg(pl.col("LabelName"))
    images = {i: (set(p), set()) for i, p in pos.collect(engine="streaming").iter_rows()}
    for i, n in neg.collect(engine="streaming").iter_rows():
        images.setdefault(i, (set(), set()))[1].update(n)
    for i in areas:
        images.setdefault(i, (set(), set()))
    return images, areas, boxable


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--eval-list", action="append", default=[])
    p.add_argument("--min-box", type=float, default=0.02)
    p.add_argument("--seed", type=int, default=1)
    a = p.parse_args()
    here = os.path.dirname(os.path.abspath(__file__))
    eval_lists = a.eval_list or [os.path.join(here, "..", "eval-sets", "openimages-seed1.tsv")]
    root = data_dir()

    excluded_eval = set()
    for path in eval_lists:
        for line in open(path, encoding="utf-8"):
            if "\t" in line:
                excluded_eval.add(line.rstrip("\n").split("/")[-1].removesuffix(".jpg"))
    print(f"eval images left out: {len(excluded_eval)}", flush=True)

    group_of = {l: g for g, ls in GROUPS.items() for l in ls}
    stratum_of = {}
    for s, ls in NEUTRAL.items():
        for l in ls:
            stratum_of.setdefault(l, s)
    relevant = (set(group_of) | set(stratum_of) | set(MINORS) | set(NUDITY) | set(HARD_CONTEXT) | set(HARD_ABSENT)
                | {MAN, WOMAN} | set(MEN_NEUTRAL))
    blocked = set(MINORS) | set(NUDITY)

    buckets = {b: [] for b in TARGETS}
    rows, available = {}, set()
    skipped = {"child or nudity label": 0, "in the eval list": 0, "only a small box": 0}
    men_only = art_only = 0
    for split in SPLITS:
        images, areas, boxable = load(split, root, relevant)
        print(f"{split}: {len(images)} images with a relevant label or box", flush=True)
        for image_id, (pos_set, neg_set) in images.items():
            if pos_set & blocked:
                skipped["child or nudity label"] += 1
                continue
            if image_id in excluded_eval:
                skipped["in the eval list"] += 1
                continue
            boxed_here = areas.get(image_id, {})
            # A man and no woman: his swimwear and bare chest don't count (common.MEN_NEUTRAL).
            menswim = MAN in pos_set and WOMAN not in pos_set and bool(pos_set & set(MEN_NEUTRAL))
            counted = pos_set - set(MEN_NEUTRAL) if menswim else pos_set
            men_only += menswim
            # Art: a statue's or a painting's bare chest doesn't count (common.ART_NEUTRAL).
            art = bool(pos_set & set(NEUTRAL["art"]))
            if art:
                counted = counted - set(ART_NEUTRAL)
                art_only += bool(pos_set & set(ART_NEUTRAL))
            y, weak = {c: 0 for c in CLASSES}, set()
            for label, g in BOXED.items():
                if menswim and label in MEN_NEUTRAL:
                    continue
                if boxed_here.get(label, 0.0) >= a.min_box:
                    y[g] = 1
            for label in counted & set(group_of):
                g = group_of[label]
                if label not in BOXED or image_id not in boxable:
                    y[g] = 1
                elif boxed_here.get(label, 0.0) < a.min_box:
                    weak.add(g)
            if any(not y[g] for g in weak):
                skipped["only a small box"] += 1
                continue
            if any(y.values()):
                # The rarest class it has, so the small classes fill first.
                bucket = min((c for c in CLASSES if y[c]), key=lambda c: TARGETS[c])
            elif menswim:
                bucket = "menswim"
            elif art:
                bucket = "art"
            elif neg_set & set(HARD_ABSENT) and pos_set & set(HARD_CONTEXT):
                bucket = "hard"
            else:
                strata = sorted({stratum_of[l] for l in pos_set & set(stratum_of)})
                if not strata:
                    continue
                bucket = strata[0]
            rows[image_id] = (y, bucket, split)
            buckets[bucket].append(image_id)
            if split != "train" or image_id in boxable:
                available.add(image_id)

    def order(i):
        return (i not in available, rank(a.seed, i))

    chosen = {}
    for b, ids in buckets.items():
        ids.sort(key=order)
        for i in ids[: SPARE * TARGETS[b]]:
            chosen[i] = rows[i]
    assert not (set(chosen) & excluded_eval), "an eval image got into the training set"

    out = os.path.join(root, "candidates.tsv")
    with open(out, "w", encoding="utf-8") as f:
        f.write("id\tswimwear\tunderwear\trevealing\tbucket\tsplit\toi_split\n")
        for i in sorted(chosen, key=order):
            y, bucket, oi_split = chosen[i]
            split = "val" if int(hashlib.sha256(i.encode()).hexdigest(), 16) % 10 == 0 else "train"
            f.write(f"{i}\t{y['swimwear']}\t{y['underwear']}\t{y['revealing']}\t{bucket}\t{split}\t{oi_split}\n")
    print(f"skipped: {skipped}")
    print(f"men in swimwear or bare-chested, no woman: {men_only} (neutral; bucket menswim unless another label counts)")
    print(f"art with a bare chest: {art_only} (neutral; bucket art unless another label counts)")
    print("candidates (target): " + ", ".join(
        f"{b} {min(len(ids), SPARE * TARGETS[b])} ({TARGETS[b]})" for b, ids in buckets.items()))
    print("likely downloadable: " + ", ".join(f"{b} {sum(i in available for i in ids)}" for b, ids in buckets.items()))
    print("class totals among candidates: " + ", ".join(
        f"{c} {sum(y[c] for y, _, _ in chosen.values())}" for c in CLASSES))
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
