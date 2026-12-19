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
"""
import re

import torch

TOKENS = (70, 140, 280, 560, 1120)
ROUNDED = ("vision_tower.", "embed_vision.", "language_model.layers.", "language_model.ple.")


def parse(name):
    """'w4g32+t140' -> (bits or None, group or None, tokens)."""
    bits = group = None
    tokens = 280
    for part in name.split("+"):
        if part == "bf16":
            continue
        m = re.fullmatch(r"w(\d)(?:g(\d+))?", part)
        if m:
            bits = int(m.group(1))
            group = int(m.group(2)) if m.group(2) else (None if bits >= 8 else 64)
            continue
        m = re.fullmatch(r"t(\d+)", part)
        if m and int(m.group(1)) in TOKENS:
            tokens = int(m.group(1))
            continue
        raise ValueError(f"unknown variant part {part!r} in {name!r}")
    return bits, group, tokens


def round_weight(w, bits, group):
    """Symmetric weight-only rounding: per output channel, in groups of `group` inputs (None: the whole row)."""
    out_f, in_f = w.shape
    g = group or in_f
    pad = (-in_f) % g
    x = w.float()
    if pad:
        x = torch.nn.functional.pad(x, (0, pad))
    x = x.reshape(out_f, -1, g)
    qmax = 2 ** (bits - 1) - 1
    scale = x.abs().amax(-1, keepdim=True) / qmax
    scale[scale == 0] = 1
    x = (x / scale).round().clamp(-qmax - 1, qmax) * scale
    return x.reshape(out_f, -1)[:, :in_f].to(w.dtype)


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
        self.rounded = {}
        for bits, group, _ in self.parsed.values():
            if bits and (bits, group) not in self.rounded:
                self.rounded[(bits, group)] = [round_weight(w, bits, group) for w in self.original]
        self.current = None

    def parameters_rounded(self):
        return sum(w.numel() for w in self.original)

    def apply(self, name):
        bits, group, tokens = self.parsed[name]
        weights = self.rounded[(bits, group)] if bits else self.original
        key = (bits, group)
        if self.current != key:
            with torch.no_grad():
                for (_, m), w in zip(self.linears, weights):
                    m.weight.copy_(w.to(m.weight.device, m.weight.dtype))
            self.current = key
        self.image_processor.max_soft_tokens = tokens
