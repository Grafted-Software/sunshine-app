#!/usr/bin/env python3
"""What Safari's suggestive signals report at other settings, from an `ios-blind-eval-safari` results file. Stdlib only.
Numbers only: the records hold scores, never images or addresses.

field testing (Nov 29): Vision's swimsuit label reported a man in board shorts on Medium (label 0.28, over Medium's
0.20; the add-on's swimwear output 0.36 on the whole image, over the 0.20 it takes to back the label). Two settings
in the tuning file could stop that without a build: the label's support (`stage1.swimsuitLabelSupport`, every level)
and Medium's label pair (`levels.medium.suggestiveDigest` / `suggestiveUrgent`). This re-scores every record at each
candidate and prints, per class, the share the suggestive signals put at review or above on Medium and High.

Only the suggestive part is scored: the swimsuit label with the add-on's support, and the add-on's own outputs, both
from the whole image (`svw`), as `SafariChecker.classify` does since 1.6.8. The explicit image score is left out on
purpose. BlindEval's Safari layout has no closer look, so its explicit score is Marqo's. In the app the closer look is
on by default from 1.7.6, and Freepik's score replaces Marqo's there. The settings priced here don't touch it anyway.
Freepik's neutral rule (1.7.6) isn't modelled either, for the same reason: it can only remove more of these flags.

Scoring is `blind-eval-ios-compare.py`'s `safari_now`, loaded from beside this file; the run is checked against the
tiers BlindEval recorded before anything is printed.

Usage: python3 scripts/blind-eval-label-rescore.py <ios-safari-results.jsonl> [--variant safari|safari-whole]
"""
import importlib.util
import json
import math
import os
import sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("compare", os.path.join(HERE, "blind-eval-ios-compare.py"))
compare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compare)

VISION_CUTS = (0.60, 0.80)  # SensitivityLevel.vision, Medium and High
LEVELS = ("medium", "high")
# Classes in the order they're read: what Medium must leave alone first, then what it must report.
ROWS = [
    ("menswim-photo", "nothing"), ("menswim-video", "nothing"), ("neutral-beach", "nothing"),
    ("neutral-people-photo", "nothing"), ("neutral-people-video", "nothing"), ("neutral (all)", "nothing"),
    ("borderline-fitness", "any"),
    ("swimwear-women", "review"), ("swimwear", "review"), ("lingerie", "review"), ("revealing", "any"),
]


def suggestive_part(record, level, support, label_cuts):
    """The label (with the add-on's support at `support`) through `label_cuts`, and the add-on's outputs through their
    own pairs, as `safari_now` scores them; nothing else."""
    thresholds, default_label_cuts, vision_cuts, revealing_cuts = compare.SAFARI_LEVELS[level]
    cuts = label_cuts if label_cuts is not None else default_label_cuts
    outputs = record.get("svw") or record.get("sv")
    swim = record.get("swim", 0.0)
    label = swim if not outputs or max(outputs[0], outputs[1]) >= support else 0.0
    value = compare.suggestive(label, cuts, thresholds) if cuts != "off" else 0.0
    if outputs and vision_cuts is not None:
        value = max(value, compare.suggestive(outputs[0], VISION_CUTS, thresholds),
                    compare.suggestive(outputs[1], VISION_CUTS, thresholds),
                    compare.suggestive(outputs[2], revealing_cuts, thresholds))
    return value


def flagged(value, level):
    return value >= compare.SAFARI_LEVELS[level][0][0]


def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return (max(0.0, centre - half), min(1.0, centre + half))


# (name, {level: (support, label cuts or None for the level's own or "off")})
SETTINGS = [
    ("now: support 0.20", {"medium": (0.20, None), "high": (0.20, None)}),
    ("support 0.30", {"medium": (0.30, None), "high": (0.30, None)}),
    ("support 0.40", {"medium": (0.40, None), "high": (0.40, None)}),
    ("support 0.50", {"medium": (0.50, None), "high": (0.50, None)}),
    ("Medium label from 0.25", {"medium": (0.20, (0.25, 0.35)), "high": (0.20, None)}),
    ("Medium label from 0.30", {"medium": (0.20, (0.30, 0.35)), "high": (0.20, None)}),
    ("Medium label from 0.30, to 0.45", {"medium": (0.20, (0.30, 0.45)), "high": (0.20, None)}),
    ("Medium: support 0.40", {"medium": (0.40, None), "high": (0.20, None)}),
    ("Medium: support 0.60", {"medium": (0.60, None), "high": (0.20, None)}),
    ("Medium: no label", {"medium": (0.20, "off"), "high": (0.20, None)}),
]

# field testing's picture, scored the same way: label 0.28, the add-on's whole image 0.36 / 0.01 / 0.00.
BOARD_SHORTS = {"swim": 0.28, "svw": [0.36, 0.01, 0.00]}


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    variant = "safari"
    if "--variant" in args:
        variant = args[args.index("--variant") + 1]
    records = [json.loads(line) for line in open(args[0]) if line.strip()]
    records = [r for r in records if r.get("variant") == variant]
    if not records:
        sys.exit(f"no records with variant {variant}")
    wrong = compare.reproduces(records, lambda r, level, setup, cuts: compare.safari_now(r, level, "marqo", cuts),
                               None, VISION_CUTS, compare.SAFARI_LEVELS)
    print(f"{len(records)} records ({variant}); safari_now disagrees with BlindEval's recorded tier on {wrong}"
          f" of {len(records) * 3} (record, level) pairs")
    if wrong:
        sys.exit("the scoring no longer matches BlindEval's: fix that before reading the numbers")

    counts = defaultdict(lambda: [0, 0])  # (setting, level, row) -> [flagged, n]
    for r in records:
        groups = {r["label"], "neutral (all)"} if r["label"].startswith("neutral") else {r["label"]}
        for name, levels in SETTINGS:
            for level in LEVELS:
                support, cuts = levels[level]
                hit = flagged(suggestive_part(r, level, support, cuts), level)
                for g in groups:
                    c = counts[(name, level, g)]
                    c[0] += hit
                    c[1] += 1

    for level in LEVELS:
        print(f"\n{level.capitalize()}: % the label and the add-on put at review or above (what the class wants)\n")
        names = [name for name, _ in SETTINGS]
        print("| Class (wants) | n | " + " | ".join(names) + " |")
        print("|---|---|" + "---|" * len(names))
        for row, wants in ROWS:
            if level == "high" and row.startswith("menswim"):
                wants = "any"
            n = counts[(names[0], level, row)][1]
            if not n:
                continue
            cells = []
            for name in names:
                k, n = counts[(name, level, row)]
                lo, hi = wilson(k, n)
                cells.append(f"{100 * k / n:.0f}% ({100 * lo:.0f}-{100 * hi:.0f})")
            print(f"| {row} ({wants}) | {n} | " + " | ".join(cells) + " |")

    print("\nfield testing's board shorts (label 0.28, add-on 0.36), on Medium:")
    for name, levels in SETTINGS:
        support, cuts = levels["medium"]
        value = suggestive_part(BOARD_SHORTS, "medium", support, cuts)
        print(f"  {name}: {'reported' if flagged(value, 'medium') else 'not reported'} ({value:.2f})")

    # Which signal reported each men's swimwear record on Medium today.
    print("\nMen's swimwear reported on Medium today, by what reported it:")
    for r in records:
        if not r["label"].startswith("menswim"):
            continue
        thresholds, label_cuts, _, _ = compare.SAFARI_LEVELS["medium"]
        outputs = r.get("svw") or r.get("sv")
        label = r.get("swim", 0.0) if max(outputs[0], outputs[1]) >= compare.LABEL_SUPPORT else 0.0
        by_label = compare.suggestive(label, label_cuts, thresholds)
        by_addon = max(compare.suggestive(outputs[0], VISION_CUTS, thresholds),
                       compare.suggestive(outputs[1], VISION_CUTS, thresholds))
        explicit = r["img"]["marqo"]
        if max(by_label, by_addon, explicit) >= thresholds[0]:
            why = [w for w, v in (("label", by_label), ("add-on", by_addon), ("Marqo", explicit)) if v >= thresholds[0]]
            print(f"  {r['label']}: {' and '.join(why)}  (label {r.get('swim', 0):.2f}, add-on whole"
                  f" {outputs[0]:.2f}/{outputs[1]:.2f}, Marqo {explicit:.2f})")


if __name__ == "__main__":
    main()
