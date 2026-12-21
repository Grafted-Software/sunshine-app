#!/usr/bin/env python3
"""Adds Freepik's features as a second output to the ONNX closer look Windows and Android run (slot `win-freepik`).

The features are the 768 numbers its classifier layer reads; the head (`src/core/head.rs`) reads them too. No weight
changes: the graph gains one output, `features`, after the probabilities, so the four scores stay bit for bit what they
were. `--check` runs both files on the same inputs and compares.

    pip install onnx onnxruntime numpy
    python freepik-features-onnx.py <freepik-nsfw-448-int8.onnx> <out.onnx> --check
"""
import argparse, hashlib, sys

import numpy as np
import onnx

ap = argparse.ArgumentParser()
ap.add_argument("model")
ap.add_argument("out")
ap.add_argument("--check", action="store_true")
a = ap.parse_args()

TENSOR = "/model/fc_norm/LayerNormalization_output_0"
m = onnx.load(a.model)
assert len(m.graph.output) == 1, "it already has a second output"
assert any(TENSOR in n.output for n in m.graph.node), f"no tensor {TENSOR}"
# Outputs are named by their tensor, so a node that only passes the features on gives them their name.
m.graph.node.append(onnx.helper.make_node("Identity", [TENSOR], ["features"]))
m.graph.output.append(onnx.helper.make_tensor_value_info("features", onnx.TensorProto.FLOAT, [1, 768]))
onnx.checker.check_model(m)
onnx.save(m, a.out)
data = open(a.out, "rb").read()
print("sha256", hashlib.sha256(data).hexdigest(), "bytes", len(data))

if a.check:
    import onnxruntime as ort

    was, now = (ort.InferenceSession(p, providers=["CPUExecutionProvider"]) for p in (a.model, a.out))
    name = was.get_inputs()[0].name
    worst = 0.0
    for seed in range(4):
        x = np.random.default_rng(seed).normal(0, 1, (1, 3, 448, 448)).astype(np.float32)
        old, (new, features) = was.run(None, {name: x})[0], now.run(None, {name: x})
        assert features.shape == (1, 768) and np.isfinite(features).all()
        worst = max(worst, float(np.abs(old - new).max()))
    print(f"largest difference in the four scores: {worst:.1e}", "PASS" if worst < 1e-6 else "FAIL")
    sys.exit(worst >= 1e-6)
