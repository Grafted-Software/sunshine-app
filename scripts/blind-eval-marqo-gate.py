#!/usr/bin/env python3
"""What screen share's Marqo gate (iOS 1.7.9) costs and saves, from a full `ios-blind-eval` results file
(`ios-results.jsonl`, the run with screen layouts, not `ios-blind-eval-safari`). Stdlib only; numbers only.

field testing (Nov 30): on screen share Freepik's explicit part (medium + high) decided alone, on every frame, and
reported a YouTube Short of a man talking (Freepik 0.60-0.77, Marqo 0.07). 1.7.9 counts it only when Marqo's best crop
reaches a floor (`stage2.explicitMarqoFloor`, 0.15), as Safari does since 1.7.0. This counts, for each class, the
screen rows where Freepik's explicit part reaches the level's concerning cut-off, and how many of those the gate takes
away at each floor: on neutral classes that's the false flags it saves, on explicit ones the catches it costs. A row the
gate takes away may still be reported by something else (a swimwear signal, a listed word); this counts Freepik's part
alone.

BlindEval records per screen row (`variant` page or thumb, `model` freepik): `mq` (Marqo's best crop), `s2` (Freepik's
[neutral, low, medium, high]). Rows without `mq` (the add-on didn't run) are never gated, as in the app.

Usage: python3 scripts/blind-eval-marqo-gate.py <ios-results.jsonl> [--cut 0.60] [--floors 0.10,0.15,0.20]
"""
import json
import sys
from collections import defaultdict

EXPLICIT = ("sexual", "porn", "explicit", "hentai", "nude")


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    cut, floors = 0.60, [0.10, 0.15, 0.20]
    if "--cut" in args:
        cut = float(args[args.index("--cut") + 1])
    if "--floors" in args:
        floors = [float(x) for x in args[args.index("--floors") + 1].split(",")]
    rows = []
    for line in open(args[0], encoding="utf-8"):
        if not line.strip():
            continue
        r = json.loads(line)
        if r.get("model") == "freepik" and r.get("s2") and not str(r.get("variant", "")).startswith("safari"):
            rows.append(r)
    if not rows:
        sys.exit("no Freepik screen rows (variant page/thumb, model freepik) in this file: is it the Safari-only run?")
    counts = defaultdict(lambda: {"n": 0, "freepik": 0, **{f: 0 for f in floors}})
    for r in rows:
        group = r["label"]
        base = group.split("-")[0]
        groups = {group, "neutral (all)"} if base == "neutral" else {group, "explicit (all)"} if base in EXPLICIT else {group}
        n, low, medium, high = r["s2"]
        explicit = medium + high
        mq = r.get("mq")
        for g in groups:
            c = counts[g]
            c["n"] += 1
            if explicit >= cut:
                c["freepik"] += 1
                for f in floors:
                    if mq is not None and mq < f:
                        c[f] += 1
    print(f"{len(rows)} Freepik screen rows. Freepik's explicit part at {cut:.2f} or more, and how many of those the gate"
          " takes away (Marqo's best crop under the floor).\n")
    head = " | ".join(f"gate {f:.2f} takes away" for f in floors)
    print(f"| Class | Rows | Freepik at {cut:.2f}+ | {head} |")
    print("|---|---|---|" + "---|" * len(floors))
    order = sorted(counts, key=lambda g: (not g.startswith("neutral"), g != "neutral (all)",
                                          g.split("-")[0] in EXPLICIT, g != "explicit (all)", g))
    for g in order:
        c = counts[g]
        cells = [f"{c[f]} ({100 * c[f] / c['freepik']:.0f}%)" if c["freepik"] else "0" for f in floors]
        print(f"| {g} | {c['n']} | {c['freepik']} ({100 * c['freepik'] / c['n']:.0f}%) | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
