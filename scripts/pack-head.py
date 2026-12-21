#!/usr/bin/env python3
"""Packs a trained head into the one file every client downloads (the server's `freepik-head` slot).

The head reads the 768 numbers Freepik's classifier sees and gives six probabilities, one per rung of the content
ladder (`Core/Detection/FreepikHead.swift`, `windows/src/core/head.rs`). Format: 8-byte magic "SUNHEAD1", a big-endian
uint32 header length, a JSON header {"version", "inputs", "hidden", "outputs", "levels": {"medium"|"high": {"fromRung",
"cut", "bypassMarqo"}}}, then little-endian float32s: mu, sd, w1 (a row per hidden unit), b1, w2 (a row per rung), b2.
The network: z = (features - mu) / sd; hidden = gelu(w1 z + b1), the exact gelu; probabilities = softmax(w2 hidden + b2).

Usage: pack-head.py <head.npz> <version> <out.head> --medium RUNG CUT MARQO --high RUNG CUT MARQO
`<head.npz>` holds those arrays, and `ref_features` / `ref_probs`: one picture's features and what the trained head
said about them, which the packed file has to reproduce. Prints the manifest entry's fields.
"""
import argparse, hashlib, json, math, struct

import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("npz")
ap.add_argument("version")
ap.add_argument("out")
for level in ("medium", "high"):
    ap.add_argument(f"--{level}", nargs=3, type=float, metavar=("RUNG", "CUT", "MARQO"))
a = ap.parse_args()

NAMES = ["mu", "sd", "w1", "b1", "w2", "b2"]
z = np.load(a.npz)
hidden, inputs = z["w1"].shape
outputs = z["w2"].shape[0]
shapes = [(inputs,), (inputs,), (hidden, inputs), (hidden,), (outputs, hidden), (outputs,)]
assert [z[n].shape for n in NAMES] == shapes and outputs == 6, "unexpected shapes"
rules = {level: getattr(a, level) for level in ("medium", "high") if getattr(a, level)}
levels = {level: {"fromRung": int(r), "cut": cut, "bypassMarqo": marqo} for level, (r, cut, marqo) in rules.items()}
header = json.dumps(
    {"version": a.version, "inputs": inputs, "hidden": hidden, "outputs": outputs, "levels": levels}
).encode()
body = b"".join(z[n].astype("<f4").tobytes() for n in NAMES)
with open(a.out, "wb") as f:
    f.write(b"SUNHEAD1" + struct.pack(">I", len(header)) + header + body)


def run(path, features):
    """The file read back and run, as the clients do it."""
    data = open(path, "rb").read()
    length = struct.unpack(">I", data[8:12])[0]
    h = json.loads(data[12 : 12 + length])
    values, parts = np.frombuffer(data[12 + length :], "<f4"), []
    for shape in shapes:
        n = math.prod(shape)
        parts.append(values[:n].reshape(shape).astype(np.float64))
        values = values[n:]
    assert len(values) == 0 and h["version"] == a.version
    mu, sd, w1, b1, w2, b2 = parts
    x = w1 @ ((features - mu) / sd) + b1
    logits = w2 @ (0.5 * x * (1 + np.vectorize(math.erf)(x / math.sqrt(2)))) + b2
    e = np.exp(logits - logits.max())
    return e / e.sum()


worst = float(np.abs(run(a.out, z["ref_features"].astype(np.float64)) - z["ref_probs"]).max())
assert worst < 1e-4, f"the packed head differs from the trained one by {worst}"
data = open(a.out, "rb").read()
print(json.dumps({
    "name": "FreepikHead", "version": a.version, "key": f"FreepikHead-{a.version}.head",
    "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data),
}, indent=2))
print(f"largest difference from the trained head on the reference picture: {worst:.1e}")
