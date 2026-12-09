#!/usr/bin/env python3
"""What Safari monitoring did, from the app's console log (Settings -> Diagnostics -> share the log). Stdlib only.

The log holds scores, never content or addresses (docs/PROJECT.md "Console log"). This counts its Safari lines:
how many images and video frames were scored, how many reached the cut-offs and which signal decided each, what
the two-look rule did with them, how many pages a listed word flagged, and what couldn't be checked. Then it scores
the same lines again by other rules (tiles off, Apple's check off, each Marqo check), so a setting can be judged on
the phone's own browsing before it changes.

  safari-log-summary.py <console.log> [--concerning 0.60] [--urgent 0.80]

Without the options, the cut-offs are read from the log's own `safari-flagged` lines (the ones in force), else High's.
The level's suggestive cut-offs follow from them (`SensitivityLevel` in Core/Detection/Episodes.swift and the server's
tuning example): High 0.60 / 0.80, Medium 0.60 / 0.90, Low 0.75 / 0.95; any other pair counts no suggestive signal.

Lines read (Safari/SafariWebExtensionHandler.swift, Core/Capture/SafariReport.swift):
  safari-scored sexual= nsfw=best/whole swim=raw(curve) kw= sca= tiles= sv=s/u/r [svw=s/u/r] mq=best/whole img=
                [s2=n/l/m/h s2score= s2ms= [s2urgent=capped] | s2=below-gate [s2under=n/l/m/h s2underscore=|failed [s2asked=1]]
                 | s2=missing|failed] [overruled=] WxH mem= avail=
                cfg=...[,s2:0|1][,gw:0|1,lw:0|1[,aw:0|1]][,ub:0|1][,nv:0.95|off][,ks:0|1] kind=
  safari-stage2 loaded in N ms units= mem=A->BMB avail=CMB | load-failed | released mem=
  safari-page-scored kw=word|~word|0 [by=address|search|image|alone] chars= [part=load|added|search] [ks=0|1]
  safari-page-supported kw=word by=image score=   (1.7.7: a word that waited, counted when an image supported it)
  safari-hold raw= image|frame          safari-held review|urgent raw= look=   (urgent: 1.7.6)
  safari-early-frame raw= after=Ns   (Dec 6: a held video's frame before its second look, not counted as it)
  safari-flagged tier= score= digest= urgent= event= look= [urgent=confirmed|held] [review=confirmed]
  safari-event category= tier=          safari-fetch-failed reason=   safari-decode-failed   safari-unreadable video

The replay is exact for the rule the phone ran (it prints how many lines it reproduces) and for rules that use
numbers the line holds: each model's best crop and whole image. With Safari's closer look on (Nov 10, `s2:1`), the
explicit score as run is Freepik's `s2score=` where it ran, 0 below the gate, and the image models' score capped just
under urgent where the model was missing or failed. Lines from before Nov 10 hold only the add-on's best crop, so
their "tiles off" rows keep it and overstate what stays; newer lines give its whole-image outputs (`svw=`). Since
1.6.8 (Nov 12) `cfg=` ends `gw:1,lw:1`: the closer look's gate read Marqo's whole image (the line already says whether
Freepik ran) and the swimsuit label took its support from the add-on's whole image (`svw=`), which the replay follows;
from Nov 14 it ends `gw:1,lw:1,aw:1`, and the add-on's own outputs counted from its whole image (`svw=`) too. For older
lines with `svw=` it adds three what-ifs: the label's support from the whole image, the add-on from the whole image,
and the gate on Marqo's whole image at 0.05 (only how many lines that sends Freepik: what Freepik would say isn't in
the log). It counts lines before the two-look and episode rules, not alerts.

Last, Freepik's verdict beside each flag (Nov 27, field testing): each line at or above concerning with what decided it
and Freepik's P(neutral) where it has one (`s2=n…` where it decided, 1.7.0's `s2under=n…` under the gate), then the
same lines by the rule "a flag counts only when Freepik doesn't call the image neutral" at 0.99, 0.95 and 0.90. A
flag Freepik never looked at (Marqo's whole image under 0.05) has no verdict and is kept and counted apart; so is an
explicit listed word read in an image, which counts alone under the rule too.

From 1.7.6 (Nov 27) the phone runs that rule (`cfg=…,nv:0.95`, or `nv:off`): a line whose add-on or swimsuit label
Freepik's neutral overruled carries `overruled=` (the suggestive score it removed), and the replay counts that score
for nothing; a look Freepik took under the gate only because such a flag asked carries `s2asked=1`. `kw=` is the word
as it counted: an ambiguous word read in an image takes its support from Freepik's score where it decided, and none
under the gate. On 1.7.6 lines `kw=` is thus the word as it counted against Freepik's score, so the what-if rows
without the closer look (the Marqo rows) take an ambiguous word as Freepik decided it and can run slightly low; older
logs aren't affected. A look under the gate that came back without a verdict logs `s2under=failed` (no P(neutral), no
`s2underscore=`): its flag counted as before. The last section also lists every overruled line, and its what-ifs put
those lines back where a stricter cut-off wouldn't have overruled them.
"""
import collections
import datetime
import math
import re
import sys

PAIR = re.compile(r"(\w[\w-]*)=(\S+)")
SIZE = re.compile(r"\b(\d{2,4})x(\d{2,4})\b")
SUPPORT = 0.30  # Detector.sensitiveSupportScore: Apple's check counts in Safari from this explicit score
LABEL_SUPPORT = 0.20  # CaptureDefaults.swimsuitLabelSupport
WHOLE_GATE = 0.05  # CaptureDefaults.defaultSafariCloserLookGate since 1.6.8, on Marqo's whole image
OLD_GATE = 0.15  # the gate until 1.6.8, on the explicit image score's best crop
# (concerning, urgent) -> the swimsuit label's pair, the add-on's pair, the add-on's revealing pair.
LEVELS = {
    (0.60, 0.80): ("High", (0.10, 0.25), (0.60, 0.80), (0.75, 0.90)),
    (0.60, 0.90): ("Medium", (0.20, 0.35), (0.60, 0.80), None),
    (0.75, 0.95): ("Low", None, None, None),
}
EPSILON = 0.005  # the log holds two places
NEUTRAL = re.compile(r"n(\d(?:\.\d+)?)/")  # Freepik's P(neutral) in `s2=n0.98/l0.00/m0.02/h0.00`
VETOES = (0.99, 0.95, 0.90)  # P(neutral) from which the candidate rule lets Freepik overrule a flag
# Core/Detection/keywords.txt as `kw=` logs them (no star): explicit words count alone. The server's tuning can replace
# the lists; a word not here is taken as ambiguous.
EXPLICIT_WORDS = {"porn", "xxx", "nsfw", "hentai", "onlyfans", "camgirl", "nudes"}


def number(text, default=0.0):
    try:
        return float(text)
    except (TypeError, ValueError):
        return default


def pair(text):
    """'0.62/0.10' -> (0.62, 0.10): the best crop, then the whole image. A single number counts for both."""
    if not text:
        return 0.0, 0.0
    parts = [number(p) for p in text.split("/")]
    return parts[0], parts[-1]


def share(k, n):
    return f"{k} ({100 * k / n:.1f}%)" if n else f"{k}"


class Line:
    """One `safari-scored` line's numbers."""

    def __init__(self, rest, stamp=""):
        fields = dict(PAIR.findall(rest))
        self.stamp = stamp
        self.sexual = number(fields.get("sexual"))
        self.image = number(fields.get("img"))
        self.lovoo_best, self.lovoo_whole = pair(fields.get("nsfw"))
        self.has_marqo = "mq" in fields
        self.marqo_best, self.marqo_whole = pair(fields.get("mq"))
        self.vision = [number(v) for v in fields["sv"].split("/")] if "sv" in fields else None
        self.vision_whole = [number(v) for v in fields["svw"].split("/")] if "svw" in fields else None
        # Safari's closer look: Freepik's explicit score where it ran, else why it didn't (None when it was off).
        self.stage2_score = number(fields["s2score"]) if "s2score" in fields else None
        stage2 = fields.get("s2")
        self.stage2 = None if stage2 is None else "ran" if self.stage2_score is not None else stage2
        # 1.7.0: Freepik at urgent held just under it without Marqo at concerning; Freepik's verdict under the gate.
        self.stage2_capped = fields.get("s2urgent") == "capped"
        self.stage2_under = number(fields["s2underscore"]) if "s2underscore" in fields else None
        # Freepik's P(neutral) where it decided, else where it looked under the gate; None when it didn't look.
        verdict = NEUTRAL.match(fields.get("s2", "")) or NEUTRAL.match(fields.get("s2under", ""))
        self.freepik_neutral = float(verdict.group(1)) if verdict else None
        # 1.7.6: the suggestive score Freepik's neutral overruled (None when nothing was), and a look under the gate
        # Freepik took only because a flag asked.
        self.overruled = number(fields["overruled"]) if "overruled" in fields else None
        self.asked = fields.get("s2asked") == "1"
        self.under_failed = fields.get("s2under") == "failed"  # 1.7.6: a look under the gate with no verdict
        self.available = number(fields.get("avail", "").removesuffix("MB"), None)
        self.label = number((fields.get("swim") or "0").split("(")[0])
        self.keyword = fields.get("kw", "0")
        self.sensitive = fields.get("sca", "0")  # 1 counted, ~1 found but didn't count, 0
        self.kind = fields.get("kind", "?")
        cfg = dict(part.split(":") for part in fields.get("cfg", "").split(",") if ":" in part)
        self.mode = cfg.get("mq", "marqo" if self.has_marqo else "lovoo")
        self.lovoo_ran = cfg.get("lovoo", "1") == "1" or not self.has_marqo
        self.sensitive_on = cfg.get("sca", "1") == "1"
        # 1.6.8: None on older lines, which ran the gate and the label's support on the best crop.
        self.gate_whole = cfg["gw"] == "1" if "gw" in cfg else None
        self.label_whole = cfg["lw"] == "1" if "lw" in cfg else None
        # 1.6.8 from Nov 14: None on older lines, which counted the add-on's own outputs from its best crop.
        self.addon_whole = cfg["aw"] == "1" if "aw" in cfg else None
        # 1.7.6: Freepik's neutral rule, its cut-off or "off"; None on older lines, which didn't have it.
        self.neutral_rule = cfg.get("nv")
        size = SIZE.search(rest)
        self.side = min(int(size.group(1)), int(size.group(2))) if size else 0

    def whole(self):
        """The explicit score the whole image alone would have had under the Marqo check in force."""
        if self.mode == "marqo" and self.has_marqo:
            return self.marqo_whole
        if self.mode == "strict":
            return min(self.lovoo_whole, self.marqo_whole)
        if self.mode == "both":
            return math.sqrt(self.lovoo_whole * self.marqo_whole)
        return self.lovoo_whole


class Rules:
    """The level's cut-offs, and a line's score by them (`SafariChecker.classify`)."""

    def __init__(self, concerning, urgent):
        self.concerning, self.urgent = concerning, urgent
        key = next((k for k in LEVELS if abs(k[0] - concerning) < 0.001 and abs(k[1] - urgent) < 0.001), None)
        self.level, self.label_cuts, self.vision_cuts, self.revealing_cuts = LEVELS.get(key, ("custom", None, None, None))

    def scaled(self, signal, cuts):
        """Thresholds.suggestiveScore: a suggestive signal on the explicit scale, stopping just under urgent."""
        if cuts is None or signal < cuts[0]:
            return 0.0
        score = self.concerning + (signal - cuts[0]) / (cuts[1] - cuts[0]) * (self.urgent - self.concerning)
        return min(score, self.urgent - 0.01)

    def explicit(self, line):
        """The explicit image score as the phone counted it: the closer look's when it was on."""
        if line.stage2 is None:
            return line.image
        if line.stage2 == "ran":
            if line.stage2_capped:  # 1.7.0: "Urgent needs both models"
                return min(line.stage2_score, max(self.concerning, self.urgent - 0.01))
            return line.stage2_score
        if line.stage2 == "below-gate":
            return 0.0
        return min(line.image, max(0.0, self.urgent - 0.01))  # missing or failed: never urgent alone

    def sensitive_counted(self, line):
        """Whether Apple's check counted: with the closer look on, against its explicit score, not the logged `sca=`."""
        if line.stage2 is None:
            return line.sensitive == "1"
        return line.sensitive in ("1", "~1") and self.explicit(line) >= SUPPORT

    def suggestive(self, line, whole=False, label_whole=None, addon_whole=None):
        """(score, what decided it) of the swimsuit label and the add-on; `whole` uses its whole-image outputs
        where the line has them (tiles off). `label_whole` takes the label's support from the add-on's whole image
        (`CaptureDefaults.safariLabelSupport`: its best crop where the line has no `svw=`), and `addon_whole` the
        add-on's own outputs (`CaptureDefaults.safariAddOn`, the same way); None: as the line ran."""
        parts = []
        crop = line.vision_whole if whole and line.vision_whole else line.vision
        if label_whole is None:
            label_whole = bool(line.label_whole)
        if addon_whole is None:
            addon_whole = bool(line.addon_whole)
        support = (line.vision_whole or line.vision) if label_whole else crop
        outputs = (line.vision_whole or line.vision) if addon_whole else crop
        label = line.label if not support or max(support[0], support[1]) >= LABEL_SUPPORT else 0.0
        parts.append((self.scaled(label, self.label_cuts), "Vision's swimsuit label"))
        if outputs:
            parts.append((self.scaled(outputs[0], self.vision_cuts), "add-on: swimwear"))
            parts.append((self.scaled(outputs[1], self.vision_cuts), "add-on: underwear"))
            parts.append((self.scaled(outputs[2], self.revealing_cuts), "add-on: revealing"))
        return max(parts)

    def score(self, line, explicit, sensitive=True, whole=False, label_whole=None, addon_whole=None, overrule=None,
              word=True):
        """`overrule`: the add-on and the label count for nothing (True), count (False), or as the line ran (None: by
        its `overruled=`, 1.7.6). `word`: a listed word read in the image counts as `kw=` says."""
        if overrule is None:
            overrule = line.overruled is not None
        value = max(explicit, 0.0 if overrule else self.suggestive(line, whole, label_whole, addon_whole)[0])
        if word and line.keyword != "0" and not line.keyword.startswith("~"):
            value = max(value, 0.75)
        if sensitive and line.sensitive in ("1", "~1") and explicit >= SUPPORT:
            value = max(value, 0.95)
        return value

    def decided(self, line, overrule=None):
        """Which part of the logged score reached concerning: the strongest. `overrule` as in `score`."""
        if overrule is None:
            overrule = line.overruled is not None
        suggestive, what = (0.0, "other") if overrule else self.suggestive(line)
        explicit = self.explicit(line)
        if self.sensitive_counted(line):
            return "Apple's nudity check"
        if line.stage2 == "ran" and explicit >= self.concerning - EPSILON and explicit >= suggestive:
            return "explicit score, Freepik's closer look"
        if explicit >= self.concerning - EPSILON and explicit >= suggestive:
            alone = line.whole() >= self.concerning - EPSILON
            return "explicit image score, whole image too" if alone else "explicit image score, on a tile only"
        if line.keyword != "0" and not line.keyword.startswith("~") and suggestive < 0.75:
            return "listed word read in the image"
        return what if suggestive >= self.concerning - EPSILON else "other"


def replay(lines, rules):
    both = [line for line in lines if line.lovoo_ran and line.has_marqo]
    marqo = [line for line in lines if line.has_marqo]
    if not marqo:
        return
    # (name, lines, explicit score, Apple's check counts (None: the explicit score alone), tiles off)
    table = [
        ("Marqo alone, with tiles (the shipped default)", marqo, lambda l: l.marqo_best, True, False),
        ("Marqo alone, with tiles, Apple's check off", marqo, lambda l: l.marqo_best, False, False),
        ("Marqo alone, tiles off, Apple's check off", marqo, lambda l: l.marqo_whole, False, True),
        ("Both (geometric mean), tiles off, Apple's check off", both, lambda l: math.sqrt(l.lovoo_whole * l.marqo_whole), False, True),
        ("Strict, tiles off, Apple's check off", both, lambda l: min(l.lovoo_whole, l.marqo_whole), False, True),
        ("The explicit score alone: Marqo with tiles", marqo, lambda l: l.marqo_best, None, False),
        ("The explicit score alone: Marqo, tiles off", marqo, lambda l: l.marqo_whole, None, True),
        ("The explicit score alone: the built-in NSFW model with tiles", both, lambda l: l.lovoo_best, None, False),
        ("The add-on and the swimsuit label alone", lines, lambda l: 0.0, False, False),
    ]
    looked = [line for line in lines if line.stage2 == "ran"]
    if looked:
        table.append(("Freepik's closer look alone, where it ran (its s2score)", looked, lambda l: l.stage2_score, None, False))
    print("\nThe same lines by other rules. Lines at or above concerning / urgent, before the two-look rule"
          " (video frames, images):")
    ran = collections.Counter(f"{line.mode}{'' if line.sensitive_on else ', Apple check off'}" for line in lines)
    as_run = [rules.score(line, rules.explicit(line)) for line in lines]
    same = sum(abs(a - line.sexual) <= 0.015 for a, line in zip(as_run, lines))
    print(f"  As the phone ran ({', '.join(f'{k}: {v}' for k, v in ran.most_common())}): "
          f"{sum(v >= rules.concerning - EPSILON for v in as_run)} / {sum(v >= rules.urgent - EPSILON for v in as_run)}"
          f"  on {len(lines)} lines; the replay reproduces {same} of their logged scores")
    for name, subset, explicit, sensitive, whole in table:
        if not subset:
            continue
        values = [(explicit(l) if sensitive is None else rules.score(l, explicit(l), sensitive, whole), l.kind) for l in subset]
        high = [kind for value, kind in values if value >= rules.concerning - EPSILON]
        urgent = sum(value >= rules.urgent - EPSILON for value, _ in values)
        print(f"  {name}: {len(high)} / {urgent}  ({high.count('frame')}, {high.count('image')})  on {len(subset)} lines")
    # 1.6.8's rules on older lines that log the whole image's numbers (`svw=`, `mq=best/whole`).
    older = [l for l in lines if l.vision_whole and l.has_marqo]
    label_older = [l for l in older if l.label_whole is None]
    if label_older:
        before = [rules.score(l, rules.explicit(l)) for l in label_older]
        after = [rules.score(l, rules.explicit(l), label_whole=True) for l in label_older]
        high = [l.kind for v, l in zip(after, label_older) if v >= rules.concerning - EPSILON]
        print(f"  Label support from the whole image: {len(high)} / {sum(v >= rules.urgent - EPSILON for v in after)}"
              f"  ({high.count('frame')}, {high.count('image')})  on {len(label_older)} older lines"
              f" (as run: {sum(v >= rules.concerning - EPSILON for v in before)}"
              f" / {sum(v >= rules.urgent - EPSILON for v in before)}; lower on"
              f" {sum(a < b - EPSILON for a, b in zip(after, before))} lines)")
    addon_older = [l for l in older if l.addon_whole is None]
    if addon_older:
        before = [rules.score(l, rules.explicit(l)) for l in addon_older]
        after = [rules.score(l, rules.explicit(l), addon_whole=True) for l in addon_older]
        high = [l.kind for v, l in zip(after, addon_older) if v >= rules.concerning - EPSILON]
        print(f"  The add-on from the whole image: {len(high)} / {sum(v >= rules.urgent - EPSILON for v in after)}"
              f"  ({high.count('frame')}, {high.count('image')})  on {len(addon_older)} older lines"
              f" (as run: {sum(v >= rules.concerning - EPSILON for v in before)}"
              f" / {sum(v >= rules.urgent - EPSILON for v in before)}; lower on"
              f" {sum(a < b - EPSILON for a, b in zip(after, before))} lines)")
    gate_older = [l for l in older if l.gate_whole is None]
    if gate_older:
        sent = [l for l in gate_older if l.marqo_whole >= WHOLE_GATE - EPSILON]
        ran = [l for l in gate_older if l.stage2 == "ran"]
        tile = sum(1 for l in ran if l.marqo_whole < OLD_GATE - EPSILON)
        gone = sum(1 for l in ran if l.marqo_whole < WHOLE_GATE - EPSILON)
        print(f"  Gate on Marqo's whole image at {WHOLE_GATE:.2f}: {len(sent)} of {len(gate_older)} older lines would be"
              f" sent to Freepik (as run: {len(ran)}, {tile} of them through a tile alone, whole image under"
              f" {OLD_GATE:.2f}; {gone} would no longer be sent); what Freepik would say isn't in the log")
    if both:
        marqo_flags = [l for l in both if l.marqo_best >= rules.concerning - EPSILON]
        lovoo_flags = [l for l in both if l.lovoo_best >= rules.concerning - EPSILON]
        agree = sum(1 for l in marqo_flags if l.lovoo_best >= rules.concerning - EPSILON)
        print(f"  Where both models ran: Marqo flags {len(marqo_flags)}, the built-in NSFW model {len(lovoo_flags)},"
              f" both {agree}.")


def beside_freepik(lines, rules):
    """Freepik's verdict beside each line that reached concerning, and the same lines by the rule "a flag counts only
    when Freepik doesn't call the image neutral". Freepik's own explicit score at concerning is never neutral at
    these levels, so the rule only touches the other signals: the add-on, the swimsuit label, an ambiguous listed
    word (an explicit one counts alone). From 1.7.6 the phone runs the rule: the lines it overruled are listed too,
    and a what-if at a stricter cut-off puts back the ones it wouldn't have overruled."""

    def ruled(line, cut):
        """The line's score by the rule at `cut`: with Freepik's P(neutral) at or above it, the add-on, the label and
        an ambiguous word count for nothing; under it (or without a verdict) they count, even where the phone's own
        rule overruled them."""
        veto = line.freepik_neutral is not None and line.freepik_neutral >= cut - EPSILON
        word = not veto or line.keyword in EXPLICIT_WORDS
        return rules.score(line, rules.explicit(line), overrule=veto, word=word)

    seen = [line for line in lines if line.freepik_neutral is not None]
    if not seen:
        return
    print("\nFreepik's verdict beside each flag (its P(neutral), where it decided or looked under the gate):")
    print(f"  Of the {len(seen)} lines it looked at, it called "
          + ", ".join(f"{share(sum(l.freepik_neutral >= v - EPSILON for l in seen), len(seen))} neutral at {v:.2f} or more"
                      for v in VETOES) + ".")
    marqo = [l for l in lines if l.has_marqo and l.marqo_best >= rules.concerning - EPSILON]
    if marqo:
        verdicts = [l for l in marqo if l.freepik_neutral is not None]
        agreed = sum(1 for l in verdicts
                     if (l.stage2_score if l.stage2_score is not None else l.stage2_under or 0.0) >= rules.concerning - EPSILON)
        print(f"  Marqo alone (best crop) reached concerning on {len(marqo)} lines; Freepik had a verdict on"
              f" {len(verdicts)} and scored {agreed} of them at concerning or above.")
    high = [line for line in lines if line.sexual >= rules.concerning - EPSILON]
    for line in high:
        verdict = ("Freepik's look failed" if line.under_failed else "Freepik didn't look") \
            if line.freepik_neutral is None else f"Freepik neutral {line.freepik_neutral:.2f}"
        print(f"  {line.stamp[11:19]} {line.kind}, scored {line.sexual:.2f}: {rules.decided(line)}; {verdict}")
    if not high:
        print("  No line reached concerning.")
    # 1.7.6: the lines the phone's own rule overruled, with what would have decided them.
    overruled = [line for line in lines if line.overruled is not None]
    if overruled:
        cuts = collections.Counter(line.neutral_rule or "?" for line in overruled)
        asked = sum(line.asked for line in overruled)
        print(f"  Overruled by Freepik's neutral (1.7.6; cut-off {', '.join(cuts)}): {len(overruled)} lines,"
              f" {asked} of them from a look under the gate a flag asked for:")
        for line in overruled:
            neutral = "?" if line.freepik_neutral is None else f"{line.freepik_neutral:.2f}"
            print(f"  {line.stamp[11:19]} {line.kind}, overruled {line.overruled:.2f}:"
                  f" {rules.decided(line, overrule=False)}; Freepik neutral {neutral}{' (asked)' if line.asked else ''}")
    flagged = [l for l in lines if rules.score(l, rules.explicit(l), overrule=False) >= rules.concerning - EPSILON]
    if not flagged:
        return
    unseen = sum(line.freepik_neutral is None for line in flagged)
    print(f"  If a flag counted only when Freepik's P(neutral) is under the cut-off (without the rule:"
          f" {len(flagged)} lines at or above concerning, {unseen} of them with no verdict, kept):")
    for v in VETOES:
        kept = [(l, value) for l in flagged for value in [ruled(l, v)] if value >= rules.concerning - EPSILON]
        print(f"    under {v:.2f}: {len(kept)} at or above concerning"
              f" / {sum(value >= rules.urgent - EPSILON for _, value in kept)} at urgent"
              f"  ({sum(l.kind == 'frame' for l, _ in kept)}, {sum(l.kind != 'frame' for l, _ in kept)})")


SUPPORT_SCORE = 0.30  # KeywordSupport.imageScore
SUPPORT_SECONDS = 120  # PageSupport.seconds


def keyword_rule(pages, late, scored, rules):
    """1.7.7's keyword support rule: what it did where the phone ran it (`ks=1`), and on older lines what it would
    have done. The replay is host-blind (the log holds no hosts): a word counts if any image or video frame within
    two minutes, before or after, reached an explicit score of 0.30 as the phone counted it, so it's an upper bound
    on what the rule keeps."""
    ruled = [f for f in pages if f.get("ks") == "1"]
    old = [f for f in pages if "ks" not in f]
    print("\nThe keyword support rule (1.7.7): a listed word in page text counts only in the address, as an explicit"
          " word in a search, or with an image's support")
    if ruled:
        by = collections.Counter(f.get("by", "?") for f in ruled if f.get("kw", "0") not in ("0",)
                                 and not f["kw"].startswith("~"))
        held = collections.Counter(f["kw"][1:] for f in ruled if f.get("kw", "").startswith("~")
                                   and f["kw"][1:] in EXPLICIT_WORDS)
        searches = sum(1 for f in ruled if f.get("part") == "search")
        print(f"  as the phone ran it, on {len(ruled)} page lines ({searches} searches): counted by "
              + (", ".join(f"{k} {v}" for k, v in by.most_common()) or "nothing")
              + "; explicit words held back: " + (", ".join(f"{k} {v}" for k, v in held.most_common()) or "none")
              + f"; counted later when an image supported them: {len(late)}")
    if old:
        times = [(datetime.datetime.fromisoformat(line.stamp.replace("Z", "+00:00")), rules.explicit(line))
                 for line in scored if line.stamp]
        supporting = [t for t, score in times if score >= SUPPORT_SCORE]
        alone = [f for f in old if f.get("kw", "0") in EXPLICIT_WORDS]
        print(f"  replayed on {len(old)} older page lines (host-blind, an upper bound): image and frame lines at an"
              f" explicit score of {SUPPORT_SCORE:.2f} or more: {len(supporting)} of {len(times)}")
        kept = 0
        for f in alone:
            at = datetime.datetime.fromisoformat(f["stamp"].replace("Z", "+00:00"))
            near = [score for t, score in times if abs((t - at).total_seconds()) <= SUPPORT_SECONDS]
            best = max(near, default=0.0)
            kept += best >= SUPPORT_SCORE
            print(f"  {f['stamp'][11:19]} {f['kw']} ({f.get('part', '?')}): {len(near)} image lines within"
                  f" {SUPPORT_SECONDS} s, best {best:.2f}: {'kept' if best >= SUPPORT_SCORE else 'dropped'}")
        if alone:
            print(f"  explicit words that counted alone: {len(alone)}; the rule keeps at most {kept}")


def main():
    args = sys.argv[1:]
    cuts = {}
    for flag in ("--concerning", "--urgent"):
        if flag in args:
            i = args.index(flag)
            cuts[flag] = float(args[i + 1])
            del args[i:i + 2]
    if len(args) != 1:
        sys.exit(__doc__)

    scored, pages, flagged, late = [], [], [], []
    holds = collections.Counter()
    early = 0
    dropped = collections.Counter()
    events = collections.Counter()
    unchecked = collections.Counter()
    days = set()
    stage2_lines = []
    for line in open(args[0], encoding="utf-8", errors="replace"):
        stamp, _, message = line.rstrip("\n").partition(" ")
        if not message.startswith("safari-"):
            continue
        kind, _, rest = message.partition(" ")
        fields = dict(PAIR.findall(rest))
        days.add(stamp[:10])
        if kind == "safari-scored":
            scored.append(Line(rest, stamp))
        elif kind == "safari-page-scored":
            fields["stamp"] = stamp
            pages.append(fields)
        elif kind == "safari-page-supported":
            late.append(fields)
        elif kind == "safari-flagged":
            # `urgent=` appears twice on a held line (the cut-off, then `urgent=held`), so keep the text too.
            fields["text"] = rest
            flagged.append(fields)
        elif kind == "safari-hold":
            holds["frame" if rest.endswith("frame") else "image"] += 1
        elif kind == "safari-early-frame":
            early += 1
        elif kind == "safari-held":
            look = fields.get("look", "?")
            level = "urgent" if rest.startswith("urgent") else "concerning"
            dropped[f"{level}, " + ("the next frame scored lower" if look.startswith("next") else look)] += 1
        elif kind == "safari-event":
            events[(fields.get("category", "?"), fields.get("tier", "?"))] += 1
        elif kind == "safari-fetch-failed":
            unchecked["image not fetched: " + fields.get("reason", "?")] += 1
        elif kind == "safari-decode-failed":
            unchecked["image not decoded"] += 1
        elif kind == "safari-unreadable":
            unchecked["video frames not readable"] += 1
        elif kind == "safari-stage2":
            stage2_lines.append(rest.split(" ", 1)[0])  # loaded, load-failed, released, failed

    def in_force(name, default):
        for f in reversed(flagged):
            found = re.search(name + r"=(\d\.\d+)", f["text"])
            if found:
                return float(found.group(1))
        return default

    rules = Rules(cuts.get("--concerning") or in_force("digest", 0.60), cuts.get("--urgent") or in_force("urgent", 0.80))
    concerning, urgent = rules.concerning, rules.urgent
    n = len(scored)
    print(f"Safari lines on {len(days)} day(s). Cut-offs: concerning from {concerning:.2f}, urgent from {urgent:.2f}"
          f" ({rules.level}).\n")
    print(f"Images and video frames scored: {n}")
    kinds = collections.Counter(line.kind for line in scored)
    print("  by kind: " + ", ".join(f"{k} {share(v, n)}" for k, v in kinds.most_common()))
    sides = collections.Counter("under 150 px" if line.side < 150 else "150-299 px" if line.side < 300 else "300 px or more"
                                for line in scored if line.side)
    print("  by short side: " + ", ".join(f"{k} {share(v, n)}" for k, v in sides.most_common()))

    high = [line for line in scored if line.sexual >= concerning - EPSILON]
    print(f"\nScored at or above concerning, before the two-look rule: {share(len(high), n)};"
          f" at or above urgent: {share(sum(line.sexual >= urgent - EPSILON for line in high), n)}")
    for reason, count in collections.Counter(rules.decided(line) for line in high).most_common():
        print(f"  {reason}: {share(count, len(high))}")
    print(f"  of these, video frames: {share(sum(line.kind == 'frame' for line in high), len(high))};"
          f" short side under 150 px: {share(sum(0 < line.side < 150 for line in high), len(high))}")
    with_check = [line for line in scored if line.sensitive_on]
    counted = sum(rules.sensitive_counted(line) for line in with_check)
    found = sum(line.sensitive in ("1", "~1") for line in with_check)
    print(f"Apple's nudity check said yes on {share(found, len(with_check))} of the lines it ran on;"
          f" {counted} counted, {found - counted} didn't (too little support).")
    closer = [line for line in scored if line.stage2 is not None]
    if closer:
        states = collections.Counter(line.stage2 for line in closer)
        print(f"Safari's closer look was on for {share(len(closer), n)}: Freepik looked at {states.get('ran', 0)}"
              f" ({', '.join(f'{k} {v}' for k, v in states.most_common() if k != 'ran') or 'none other'}).")
        under = [line for line in closer if line.stage2_under is not None]
        if under:
            print(f"  Under the gate, never counted (1.7.0's s2under=): Freepik looked at {len(under)};"
                  f" {sum(l.stage2_under >= concerning - EPSILON for l in under)} at concerning or above"
                  f", {sum(l.stage2_under >= urgent - EPSILON for l in under)} at urgent.")
            asked = sum(line.asked for line in under)
            if asked:
                print(f"  Of these, {asked} only because a flag from the add-on or the label asked (1.7.6's s2asked=1).")
        failed = [line for line in closer if line.under_failed]
        if failed:
            print(f"  Looks under the gate with no verdict (1.7.6's s2under=failed): {len(failed)}"
                  f" ({sum(line.asked for line in failed)} asked by a flag); their flags counted as before.")
        rule = collections.Counter(line.neutral_rule for line in closer if line.neutral_rule is not None)
        if rule:
            overruled = sum(line.overruled is not None for line in closer)
            print(f"  Freepik's neutral rule (1.7.6's nv:, lines): {', '.join(f'{k} {v}' for k, v in rule.most_common())};"
                  f" it overruled {overruled}.")
        capped = sum(line.stage2_capped for line in closer)
        if capped:
            print(f"  Urgent needs both models (1.7.0's s2urgent=capped): {capped} held just under urgent.")
    available = [line.available for line in scored if line.available is not None]
    if available:
        text = f"Handler memory still available (avail=): at least {min(available):.0f} MB"
        looked = [line.available for line in closer if line.stage2 == "ran" and line.available is not None]
        if looked:
            text += f"; on lines Freepik looked at, at least {min(looked):.0f} MB"
        print(text)
    loads = collections.Counter(stage2_lines)
    if loads:
        print("Closer-look model lines: " + ", ".join(f"{k} {v}" for k, v in loads.most_common()))

    print(f"\nTwo looks: held {sum(holds.values())} ({', '.join(f'{k} {v}' for k, v in holds.items()) or 'none'});"
          f" not reported after the second look: {sum(dropped.values())}"
          f" ({', '.join(f'{k}: {v}' for k, v in dropped.items()) or 'none'})")
    if early:
        print(f"  a held video's frame that came before its second look (Dec 6, not counted as it): {early}")
    looks = collections.Counter()
    for f in flagged:
        look = f.get("look", "none")
        look = "next frame" if look.startswith("next") else look
        text = f["text"]
        outcome = "urgent confirmed" if "urgent=confirmed" in text else "urgent held, reported as concerning" \
            if "urgent=held" in text else "concerning confirmed" if "review=confirmed" in text else "as scored"
        looks[(f.get("tier", "?"), look, outcome)] += 1
    print(f"Flag lines: {len(flagged)}; with an event sent: {sum(1 for f in flagged if f.get('event') == '1')}"
          " (the rest fell inside a running episode)")
    for (tier, look, outcome), count in looks.most_common():
        print(f"  tier={tier} look={look}: {outcome}: {count}")

    words = collections.Counter(f.get("kw", "0") for f in pages)
    hits = {w: c for w, c in words.items() if w != "0" and not w.startswith("~")}
    near = {w: c for w, c in words.items() if w.startswith("~")}
    print(f"\nPage texts scored: {len(pages)}; flagged by a listed word: {share(sum(hits.values()), len(pages))}")
    for word, count in sorted(hits.items(), key=lambda item: -item[1]):
        print(f"  {word}: {count}")
    if near:
        print("  matched but not counted: " + ", ".join(f"{w[1:]} {c}" for w, c in sorted(near.items())))
    # Since 1.6.8 (Nov 14) each line says whether the text was the page's first read or text it added later.
    parts = collections.Counter(f["part"] for f in pages if "part" in f)
    if parts:
        flags = collections.Counter(f["part"] for f in pages
                                    if "part" in f and f.get("kw", "0") != "0" and not f["kw"].startswith("~"))
        print("  by part: " + ", ".join(f"{p} {c} (flagged {flags.get(p, 0)})" for p, c in parts.most_common())
              + (f"; lines without part= {len(pages) - sum(parts.values())}" if len(pages) > sum(parts.values()) else ""))

    print("\nEvents sent: " + (", ".join(f"{category} {tier}: {count}" for (category, tier), count in events.most_common()) or "none"))
    print("Couldn't be checked: " + (", ".join(f"{k} {v}" for k, v in unchecked.most_common()) or "nothing logged"))
    keyword_rule(pages, late, scored, rules)
    replay(scored, rules)
    beside_freepik(scored, rules)


if __name__ == "__main__":
    main()
