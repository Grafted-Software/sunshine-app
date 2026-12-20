"""Smaller versions of EmbeddingGemma 2's picture path, simulated in PyTorch, for score-lists.py --variants (Dec 19).

The question is whether the model still scores pictures the same way once it is small enough for a phone: fewer
picture tokens, and 8-, 6- or 4-bit weights. Weights are rounded the way weight-only quantization rounds them
(symmetric, per output channel, in groups along the input) and kept in bfloat16, so the scores show the rounding's
effect, not a runtime's speed. Core ML palettization and ONNX Runtime's 4-bit kernels round a little differently; the
device check comes later.

Only the layers a picture passes through are rounded: the vision tower, its projection into the language layers, the
language layers and the per-layer projection. The word table (text only) and the text prompts' vectors stay as they
are: prompts would ship as vectors worked out ahead of time.

Variant names, joined with "+": bf16 (as published), w8 (8-bit, per channel), w6, w4 (groups of 64), w4g32 (groups of
32: smaller groups, closer to the original, slightly larger), t140 / t70 (picture tokens; 280 by default).
Dec 20, toward ~150 MB: a trailing "c" calibrates the rounding (w4c, w4cg32): each group's scale is searched over
clipping ratios for the least squared error instead of taken from the group's largest weight, as Core ML's and
GPTQ-style tools do; it needs no pictures. vN / lN round the vision side (vision tower and its projection) and the
language side (language layers and per-layer projection) separately, e.g. v4c+l6 (4-bit vision, 6-bit language).
"""
import re

import torch

TOKENS = (70, 140, 280, 560, 1120)
VISION = ("vision_tower.", "embed_vision.")
LANGUAGE = ("language_model.layers.", "language_model.ple.")
ROUNDED = VISION + LANGUAGE
CLIPS = (1.0, 0.95, 0.9, 0.85, 0.8, 0.75, 0.7, 0.65, 0.6)


def parse(name):
    """'w4g32+t140' -> ((vision bits, group, calibrated), (language bits, group, calibrated), tokens); bits None: as is."""
    side = {"v": None, "l": None}
    tokens = 280
    for part in name.split("+"):
        if part == "bf16":
            continue
        m = re.fullmatch(r"([wvl])(\d)(c)?(?:g(\d+))?", part)
        if m:
            bits = int(m.group(2))
            group = int(m.group(4)) if m.group(4) else (None if bits >= 8 else 64)
            spec = (bits, group, bool(m.group(3)))
            for s in ("v", "l") if m.group(1) == "w" else (m.group(1),):
                side[s] = spec
            continue
        m = re.fullmatch(r"t(\d+)", part)
        if m and int(m.group(1)) in TOKENS:
            tokens = int(m.group(1))
            continue
        raise ValueError(f"unknown variant part {part!r} in {name!r}")
    return side["v"], side["l"], tokens


def round_weight(w, bits, group, calibrated=False):
    """Symmetric weight-only rounding: per output channel, in groups of `group` inputs (None: the whole row).
    calibrated: each group's scale is the clipping ratio (CLIPS) with the least squared error."""
    out_f, in_f = w.shape
    g = group or in_f
    pad = (-in_f) % g
    x = w.float()
    if pad:
        x = torch.nn.functional.pad(x, (0, pad))
    x = x.reshape(out_f, -1, g)
    qmax = 2 ** (bits - 1) - 1
    amax = x.abs().amax(-1, keepdim=True)
    amax[amax == 0] = 1

    def q(scale):
        return (x / scale).round().clamp(-qmax - 1, qmax) * scale

    if not calibrated:
        y = q(amax / qmax)
    else:
        y, best = None, None
        for r in CLIPS:
            cand = q(amax * r / qmax)
            err = (cand - x).pow(2).sum(-1, keepdim=True)
            if y is None:
                y, best = cand, err
            else:
                better = err < best
                y = torch.where(better, cand, y)
                best = torch.where(better, err, best)
    return y.reshape(out_f, -1)[:, :in_f].to(w.dtype)


class Variants:
    """Switches one loaded EmbeddingGemma 2 (a sentence-transformers model) between variants in place."""

    def __init__(self, st, names):
        self.names = list(names)
        if not self.names or self.names[0] != "bf16":
            raise ValueError("--variants must start with bf16, the reference the others are compared with")
        self.parsed = {n: parse(n) for n in self.names}
        module = st[0]
        model = getattr(module, "auto_model", None) or module.model
        self.image_processor = module.processor.image_processor
        self.linears = [(n, m) for n, m in model.named_modules()
                        if isinstance(m, torch.nn.Linear) and n.startswith(ROUNDED)]
        if not self.linears:
            raise RuntimeError("no picture-path layers found to round")
        self.original = [m.weight.detach().to("cpu", copy=True) for _, m in self.linears]
        self.vision = [n.startswith(VISION) for n, _ in self.linears]
        cache = {}

        def rounded(i, spec):
            if spec is None:
                return self.original[i]
            if (i, spec) not in cache:
                cache[(i, spec)] = round_weight(self.original[i], *spec)
            return cache[(i, spec)]

        self.weights = {}
        for v, l, _ in self.parsed.values():
            if (v, l) not in self.weights and (v or l):
                self.weights[(v, l)] = [rounded(i, v if vis else l) for i, vis in enumerate(self.vision)]
        self.current = None

    def parameters_rounded(self):
        return sum(w.numel() for w in self.original)

    def megabytes(self, name):
        """The rounded layers' size at this variant: bits per weight plus a 16-bit scale per group."""
        v, l, _ = self.parsed[name]
        total = 0.0
        for w, vis in zip(self.original, self.vision):
            spec = v if vis else l
            bits, group = (spec[0], spec[1]) if spec else (16, None)
            per = bits + (16 / (group or w.shape[1]) if spec else 0)
            total += w.numel() * per / 8
        return total / 1e6

    def apply(self, name):
        v, l, tokens = self.parsed[name]
        key = (v, l)
        if self.current != key:
            weights = self.weights[key] if (v or l) else self.original
            with torch.no_grad():
                for (_, m), w in zip(self.linears, weights):
                    m.weight.copy_(w.to(m.weight.device, m.weight.dtype))
            self.current = key
        self.image_processor.max_soft_tokens = tokens
