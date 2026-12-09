#!/usr/bin/env python3
"""iOS's options side by side, from BlindEval's ios-results.jsonl. Stdlib only. Numbers only.

BlindEval records, per image, layout and stage 2 model, the stage 1 numbers: lovoo (`nsfw`), Marqo's own explicit
score (`mq`), the soulair-vision add-on's three outputs (`sv`), Vision's swimsuit label (`swim`), Sensitive Content
Analysis (`sca`) and the keyword (`kw`); for screen share also the explicit score after stage 2 (`explicit`) and stage
2's classes (`s2`). This scores them other ways, as `CaptureDefaults.suggestiveScore` / `visionScore` do:

Screen share (Freepik rows):
  without  Vision's label or stage 2's low class through the suggestive cut-offs: iOS before the add-on
  instead  the add-on through its own cut-offs instead of Vision's label
  both     the add-on beside Vision's label: the app since 1.6.6, which must reproduce BlindEval's scores
Safari (the image as its handler gets it, no stage 2), by how the explicit image score combines lovoo and Marqo
(`ExplicitScore`): lovoo alone, both (geometric mean), strict (the lower), Marqo alone (the default). Since Oct 29 the
app combines them crop by crop, the best crop counting, and records each way (`img`); older records hold only each
model's best crop, so they're combined here as the app did before. In Safari, SCA counts only when the explicit image
score reaches 0.30 (`Detector.sensitiveSupportScore`).

The add-on's first two outputs count on Medium and High, its third on High only, never on Low. Each cell: % flagged
(review or urgent) / % urgent, the layouts pooled.

Safari is scored by the app's rules since Nov 7 (`safari_now`): High reports from 0.60, suggestive signals stop just
under urgent, the add-on's revealing output has its own cut-offs on High, and Vision's swimsuit label counts only
with the add-on's support (since 1.6.8 its output on the whole image, `svw`, where the record has it) and never as an
explicit score; the add-on's own outputs also count from `svw` where the record has it (1.6.8, `safari.addOnWhole`).
Since Nov 9 BlindEval also scores each Safari image with tiles off (`variant: safari-whole`, the server's
`safari.tiles: false`), so each Marqo check is shown with and without tiles: read the `sexual` rows for what a choice
stops catching and the neutral rows for what it saves. The screen-share tables keep the Oct 25 rules they
were written for.

Usage: python3 scripts/blind-eval-ios-compare.py <ios-results.jsonl> [--vision-cuts 0.60,0.80] [--model freepik]
"""
import json
import math
import sys
from collections import defaultdict

# SensitivityLevel (Core/Detection/Episodes.swift): (digest, urgent), the suggestive pair, whether the add-on's third
# output counts. The suggestive pairs are iOS 1.6.5's and the server's tuning since Oct 25.
LEVELS = {
    "low": ((0.75, 0.95), None, False),
    "medium": ((0.60, 0.90), (0.20, 0.35), False),
    "high": ((0.45, 0.80), (0.10, 0.25), True),
}
KEYWORD, SENSITIVE = 0.75, 0.95  # Detector.keywordScore, Detector.sensitiveScore
SENSITIVE_SUPPORT = 0.30  # Detector.sensitiveSupportScore, Safari only
SCREEN = ("without", "instead", "both")
SAFARI = ("lovoo", "both", "strict", "marqo")


def on_scale(signal, cuts, thresholds):
    """Thresholds.suggestiveScore: a signal through a (digest, urgent) pair onto the explicit scale."""
    if cuts is None:
        return 0.0
    d, u = cuts
    digest, urgent = thresholds
    if signal < d or u <= d:
        return 0.0
    if signal < u:
        return digest + (signal - d) / (u - d) * (urgent - digest)
    return min(1.0, urgent + (signal - u) / (1 - u) * (1 - urgent))


def vision(record, level, cuts):
    thresholds, suggestive, third = LEVELS[level]
    if not record.get("sv") or suggestive is None:
        return 0.0
    s, u, r = record["sv"]
    return on_scale(max(s, u, r if third else 0.0), cuts, thresholds)


def screen_score(record, level, setup, cuts):
    thresholds, suggestive, _ = LEVELS[level]
    low = record["s2"][1] if record.get("s2") else 0.0
    swim = record.get("swim", 0.0)
    value = record["explicit"]
    if setup == "instead":
        return max(value, on_scale(low, suggestive, thresholds), vision(record, level, cuts))
    value = max(value, on_scale(max(swim, low), suggestive, thresholds))
    return value if setup == "without" else max(value, vision(record, level, cuts))


def combine(mode, lovoo, marqo):
    """ExplicitScore.score: without Marqo, lovoo alone."""
    if marqo is None:
        return lovoo
    return {"lovoo": lovoo, "both": math.sqrt(lovoo * marqo), "strict": min(lovoo, marqo), "marqo": marqo}[mode]


def safari_score(record, level, mode, cuts):
    thresholds, suggestive, _ = LEVELS[level]
    swim = record.get("swim", 0.0)
    if "img" in record:
        image = record["img"][mode]
        sca = record.get("sca") and image >= SENSITIVE_SUPPORT
    else:
        image = combine(mode, record.get("nsfw", 0.0), record.get("mq"))
        sca = record.get("sca")
    stage1 = max(image, swim, KEYWORD if record.get("kw") else 0.0, SENSITIVE if sca else 0.0)
    return max(stage1, on_scale(swim, suggestive, thresholds), vision(record, level, cuts))


# The app's Safari rules since Nov 7 (Core/Detection/Episodes.swift, CaptureDefaults.swift; the server's tuning example):
# (digest, urgent), the swimsuit label's pair, the add-on's pair, the add-on's revealing pair.
SAFARI_LEVELS = {
    "low": ((0.75, 0.95), None, None, None),
    "medium": ((0.60, 0.90), (0.20, 0.35), (0.60, 0.80), None),
    "high": ((0.60, 0.80), (0.10, 0.25), (0.60, 0.80), (0.75, 0.90)),
}
LABEL_SUPPORT = 0.20  # CaptureDefaults.swimsuitLabelSupport
BELOW_URGENT = 0.01  # Thresholds.belowUrgent: suggestive content is never urgent


def suggestive(signal, cuts, thresholds):
    """Thresholds.suggestiveScore: a suggestive signal on the explicit scale, stopping just under urgent."""
    if cuts is None or signal < cuts[0] or cuts[1] <= cuts[0]:
        return 0.0
    digest, urgent = thresholds
    return min(digest + (signal - cuts[0]) / (cuts[1] - cuts[0]) * (urgent - digest), urgent - BELOW_URGENT)


def safari_now(record, level, mode, cuts):
    """`SafariChecker.classify` today, without the closer look: the explicit score (the Marqo check `mode`, a keyword,
    Apple's check with support), the swimsuit label with the add-on's support on the whole image (its best crop in
    records without `svw`), and each add-on output, on the whole image too, through its own pair. `cuts` replaces the
    add-on's swimwear and underwear pair (--vision-cuts)."""
    thresholds, label_cuts, vision_cuts, revealing_cuts = SAFARI_LEVELS[level]
    image = record["img"][mode] if "img" in record else combine(mode, record.get("nsfw", 0.0), record.get("mq"))
    sca = record.get("sca") and image >= SENSITIVE_SUPPORT
    value = max(image, KEYWORD if record.get("kw") else 0.0, SENSITIVE if sca else 0.0)
    # Since 1.6.8 the label's support and the add-on's own outputs are the add-on on the whole image (`svw`,
    # `safari.labelSupportWhole`, `safari.addOnWhole`); records from before hold only its best crop, which BlindEval
    # then used too.
    outputs = record.get("svw") or record.get("sv")
    label = record.get("swim", 0.0) if not outputs or max(outputs[0], outputs[1]) >= LABEL_SUPPORT else 0.0
    value = max(value, suggestive(label, label_cuts, thresholds))
    if outputs and vision_cuts is not None:
        value = max(value, suggestive(outputs[0], cuts, thresholds), suggestive(outputs[1], cuts, thresholds),
                    suggestive(outputs[2], revealing_cuts, thresholds))
    return value


def tier(value, level, levels=LEVELS):
    d, u = levels[level][0]
    return "urgent" if value >= u else "digest" if value >= d else "none"


def table(title, records, setups, scorer, cuts, levels=LEVELS):
    counts = defaultdict(lambda: defaultdict(lambda: defaultdict(lambda: [0, 0, 0])))
    for r in records:
        group = "neutral (all)" if r["label"].startswith("neutral") else r["label"]
        for setup in setups:
            for level in LEVELS:
                t = tier(scorer(r, level, setup, cuts), level, levels)
                for g in {group, r["label"]}:
                    c = counts[g][setup][level]
                    c[0] += t != "none"
                    c[1] += t == "urgent"
                    c[2] += 1
    head = " | ".join(f"{setup} {level}" for level in LEVELS for setup in setups)
    print(f"\n{title}. Each cell: % flagged / % urgent.\n")
    print(f"| Class | Layouts | {head} |")
    print("|---|---|" + "---|" * (len(LEVELS) * len(setups)))
    for g in sorted(counts, key=lambda g: (not g.startswith("neutral"), g != "neutral (all)", g)):
        cells = []
        for level in LEVELS:
            for setup in setups:
                flagged, urgent, n = counts[g][setup][level]
                cells.append(f"{100 * flagged / n:.0f} / {100 * urgent / n:.0f}")
        print(f"| {g} | {counts[g][setups[0]]['low'][2]} | " + " | ".join(cells) + " |")


def reproduces(records, scorer, setup, cuts, levels=LEVELS):
    """How many (record, level) tiers the given setup gets wrong against what BlindEval recorded. Tiers, not scores:
    the records hold 4 places, and a geometric mean of a tiny score magnifies that rounding (0.0007 on Oct 25)."""
    return sum(1 for r in records for level in LEVELS
               if tier(scorer(r, level, setup, cuts), level, levels) != r["tiers"][level])


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    cuts, model = (0.60, 0.80), "freepik"
    if "--vision-cuts" in args:
        i = args.index("--vision-cuts")
        cuts = tuple(float(v) for v in args[i + 1].split(","))
        del args[i:i + 2]
    if "--model" in args:
        i = args.index("--model")
        model = args[i + 1]
        del args[i:i + 2]
    records = [json.loads(line) for line in open(args[0], encoding="utf-8") if line.strip()]
    screen = [r for r in records if r.get("model") == model and r.get("variant") != "safari"]
    safari = [r for r in records if r.get("variant") == "safari"]
    print(f"soulair-vision cut-offs {cuts[0]:.2f} / {cuts[1]:.2f}")

    if screen:
        with_vision = sum(1 for r in screen if r.get("sv"))
        matches = [setup for setup in SCREEN if not reproduces(screen, screen_score, setup, cuts)]
        print(f"screen share: {len(screen)} records ({model}), {with_vision} with the add-on;"
              f" BlindEval's own scores match: {', '.join(matches) or 'none (the cut-offs here differ from the app)'}")
        table(f"Screen share ({model} closer look)", screen, SCREEN, screen_score, cuts)
    if safari:
        with_marqo = sum(1 for r in safari if r.get("mq") is not None)
        matches = [mode for mode in SAFARI if not reproduces(safari, safari_now, mode, cuts, SAFARI_LEVELS)]
        print(f"\nsafari: {len(safari)} records, {with_marqo} with Marqo;"
              f" BlindEval's own scores match: {', '.join(matches) or 'none (the rules here differ from the app)'}")
        table("Safari (no stage 2), by how the explicit score combines lovoo and Marqo", safari, SAFARI, safari_now,
              cuts, SAFARI_LEVELS)
    whole = [r for r in records if r.get("variant") == "safari-whole"]
    if whole:
        matches = [mode for mode in SAFARI if not reproduces(whole, safari_now, mode, cuts, SAFARI_LEVELS)]
        print(f"\nsafari with tiles off: {len(whole)} records;"
              f" BlindEval's own scores match: {', '.join(matches) or 'none (the rules here differ from the app)'}")
        table("Safari with tiles off (`safari.tiles: false`: the whole image only)", whole, SAFARI, safari_now, cuts,
              SAFARI_LEVELS)


if __name__ == "__main__":
    main()
