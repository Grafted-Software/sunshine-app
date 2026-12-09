"""Builds the two image models Sunshine for Windows runs, as ONNX, from pinned Hugging Face revisions.

  models/marqo-nsfw-384.onnx         Marqo/nsfw-image-detection-384 (Apache-2.0): ViT-Tiny, 5.6M params.
                                     Stage 1, every photo region. Output: [P(nsfw), P(sfw)].
  models/freepik-nsfw-448-int8.onnx  Freepik/nsfw_image_detector (MIT): EVA02-Base, 86M params, int8 weights.
                                     Stage 2, only on suspicious regions. Output: [P(neutral), P(low), P(medium), P(high)].

Both take one NCHW float32 RGB image, already resized and normalized (see `core::image` in the Rust crate), and
end in a softmax. Each export is checked against PyTorch on fixed inputs before it's written.

Usage (Python 3.11+): pip install -r scripts/requirements-models.txt && python scripts/export-models.py
"""

import hashlib
import os
import sys

import numpy as np
import onnxruntime as ort
import timm
import torch
from huggingface_hub import hf_hub_download
from onnxruntime.quantization import QuantType, quantize_dynamic
from safetensors.torch import load_file

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "models")

MODELS = {
    "marqo-nsfw-384.onnx": dict(
        repo="Marqo/nsfw-image-detection-384",
        revision="0c26ec22111b83f106d72a55f611ec35962bcb65",
        arch="vit_tiny_patch16_384",
        classes=2,
        size=384,
        quantize=False,
    ),
    "freepik-nsfw-448-int8.onnx": dict(
        repo="Freepik/nsfw_image_detector",
        revision="15b85477e4fd2000db76ae9aae0f89a72f95e2e3",
        arch="eva02_base_patch14_448",
        classes=4,
        size=448,
        quantize=True,
    ),
}


class WithSoftmax(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, x):
        return torch.softmax(self.model(x), dim=-1)


def fixtures(size):
    """Deterministic inputs: a smooth gradient and seeded noise, both in normalized range."""
    g = torch.linspace(-1.5, 1.5, size)
    gradient = torch.stack([g[None, :].expand(size, size), g[:, None].expand(size, size), -g[None, :].expand(size, size)])
    noise = torch.from_numpy(np.random.default_rng(7).standard_normal((3, size, size)).astype(np.float32))
    return torch.stack([gradient, noise])


def export(name, spec):
    weights = hf_hub_download(spec["repo"], "model.safetensors", revision=spec["revision"])
    print(f"{spec['repo']}@{spec['revision'][:10]} sha256={hashlib.sha256(open(weights, 'rb').read()).hexdigest()}")
    model = timm.create_model(spec["arch"], pretrained=False, num_classes=spec["classes"])
    model.load_state_dict(load_file(weights), strict=True)
    model = WithSoftmax(model).eval()

    size = spec["size"]
    path = os.path.join(OUT, name)
    fp32 = path.replace("-int8", "") + ".fp32.tmp" if spec["quantize"] else path
    with torch.no_grad():
        torch.onnx.export(model, torch.zeros(1, 3, size, size), fp32, input_names=["image"], output_names=["probs"],
                          opset_version=17, dynamo=False)
    if spec["quantize"]:
        # Weights to int8, activations quantized on the fly: ~4x smaller and faster on CPU.
        quantize_dynamic(fp32, path, weight_type=QuantType.QInt8)
        os.remove(fp32)

    session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])
    worst = 0.0
    with torch.no_grad():
        for x in fixtures(size):
            want = model(x[None]).numpy()[0]
            got = session.run(None, {"image": x[None].numpy()})[0][0]
            worst = max(worst, float(np.abs(want - got).max()))
    limit = 0.05 if spec["quantize"] else 1e-4
    print(f"  {name}: {os.path.getsize(path) / 1e6:.1f} MB, max |onnx - torch| = {worst:.5f} (limit {limit})")
    if worst > limit:
        sys.exit(f"{name} doesn't match PyTorch")
    print(f"  sha256={hashlib.sha256(open(path, 'rb').read()).hexdigest()}")


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    timm.layers.set_fused_attn(False)
    for name, spec in MODELS.items():
        export(name, spec)
