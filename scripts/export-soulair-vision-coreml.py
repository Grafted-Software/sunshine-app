"""Marqo with the soulair-vision add-on -> Core ML, for the iOS blind evaluation (plan Task 8) and later iOS stage 1.

Builds Marqo (ViT-Tiny 384, Apache-2.0) from the revision the Windows client ships
(windows/scripts/train-suggestive/common.py) and the add-on from its trained weights: train.py's head.pt as a
safetensors file (tensors, with the head's kind in its metadata), so loading it can't run code. The
wrapper takes a 0-255 RGB image (what Vision hands a VNCoreMLRequest), normalizes it as the Windows scan does
((x/255 - 0.5) / 0.5), and has the Windows ONNX file's two outputs:
  probs       [P(explicit), P(not)], Marqo's own;
  suggestive  the add-on's three probabilities (swimwear, underwear, revealing).

Before converting, PyTorch must match the Windows model on two fixed inputs (round 1's weights only). On macOS the
Core ML model is checked against PyTorch too; elsewhere it can't run a prediction.

Usage: python scripts/export-soulair-vision-coreml.py <soulair-vision-head.safetensors> [SoulairVision.mlpackage]
Needs torch and torchvision (from the same index), timm, coremltools, huggingface_hub, safetensors, numpy, pillow.
Known to work: torch 2.14, timm 1.0.30, coremltools 9.0 (docs/LEARNINGS.md).
"""
import hashlib
import os
import platform
import sys

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "windows", "scripts", "train-suggestive"))
from common import MARQO_ARCH, MARQO_REPO, MARQO_REVISION, SIZE  # noqa: E402
from train import make  # noqa: E402

# Round 1 (Oct 25): the Windows file marqo-soulair-384-dc32fdc8b9.onnx on export.py's two fixed inputs.
ROUND1 = {
    "head_sha256": "0924ae17f4ab6531185ecf51fcfca3ae9dbffdbb7392222e287d5bb03125e6ad",
    "fixtures": [
        {"probs": [0.06242, 0.93758], "suggestive": [6.8e-05, 0.000379, 0.00044]},
        {"probs": [0.204521, 0.795479], "suggestive": [0.004539, 0.025986, 0.008458]},
    ],
}


class Wrapped(torch.nn.Module):
    def __init__(self, marqo, head):
        super().__init__()
        self.marqo, self.head = marqo, head

    def forward(self, image):
        x = image / 127.5 - 1.0
        pooled = self.marqo.forward_head(self.marqo.forward_features(x), pre_logits=True)
        return torch.softmax(self.marqo.head(pooled), dim=-1), torch.sigmoid(self.head(pooled))


def fixtures():
    """export.py's two inputs, in the model's normalized space."""
    g = torch.linspace(-1.5, 1.5, SIZE)
    gradient = torch.stack([g[None, :].expand(SIZE, SIZE), g[:, None].expand(SIZE, SIZE), -g[None, :].expand(SIZE, SIZE)])
    noise = torch.from_numpy(np.random.default_rng(7).standard_normal((3, SIZE, SIZE)).astype(np.float32))
    return [gradient, noise]


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    head_path = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else "SoulairVision.mlpackage"

    import timm
    from huggingface_hub import hf_hub_download
    from safetensors import safe_open
    from safetensors.torch import load_file

    timm.layers.set_fused_attn(False)
    weights = hf_hub_download(MARQO_REPO, "model.safetensors", revision=MARQO_REVISION)
    marqo = timm.create_model(MARQO_ARCH, pretrained=False, num_classes=2)
    marqo.load_state_dict(load_file(weights), strict=True)
    head_sha = hashlib.sha256(open(head_path, "rb").read()).hexdigest()
    with safe_open(head_path, "pt") as f:
        kind = (f.metadata() or {}).get("kind", "mlp")
    head = make(kind)
    head.load_state_dict(load_file(head_path), strict=True)
    model = Wrapped(marqo.eval(), head.eval()).eval()
    print(f"add-on {kind}, sha256 {head_sha[:10]}", flush=True)

    worst = 0.0
    with torch.no_grad():
        for x, want in zip(fixtures(), ROUND1["fixtures"]):
            probs, suggestive = (t.numpy()[0] for t in model((x[None] + 1.0) * 127.5))
            worst = max(worst, float(np.abs(probs - want["probs"]).max()),
                        float(np.abs(suggestive - want["suggestive"]).max()))
            print(f"torch on a fixed input: probs {[round(float(v), 5) for v in probs]}"
                  f" suggestive {[round(float(v), 6) for v in suggestive]}", flush=True)
    if head_sha == ROUND1["head_sha256"]:
        if worst > 1e-4:
            sys.exit(f"PyTorch doesn't match the Windows model ({worst:.2e}): wrong weights or wrong normalization")
        print(f"PyTorch matches the Windows model (max difference {worst:.2e})", flush=True)
    else:
        print("not round 1's weights: no Windows reference to check against", flush=True)

    import coremltools as ct

    example = torch.rand(1, 3, SIZE, SIZE) * 255
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, SIZE, SIZE), color_layout=ct.colorlayout.RGB, scale=1.0)],
        outputs=[ct.TensorType(name="probs"), ct.TensorType(name="suggestive")],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
        compute_units=ct.ComputeUnit.ALL,
    )
    mlmodel.author = "Marqo (model, Apache-2.0) with Sunshine's soulair-vision add-on"
    mlmodel.license = "Apache-2.0"
    mlmodel.short_description = f"Marqo nsfw-image-detection-384 @ {MARQO_REVISION[:10]} + soulair-vision {head_sha[:10]}"
    mlmodel.version = head_sha[:10]
    mlmodel.save(out)
    size = sum(os.path.getsize(os.path.join(r, f)) for r, _, files in os.walk(out) for f in files)
    print(f"saved {out} ({size / 1e6:.1f} MB)", flush=True)

    if platform.system() == "Darwin":
        from PIL import Image

        loaded = ct.models.MLModel(out)
        worst = 0.0
        for x in fixtures():
            pixels = ((x + 1.0) * 127.5).clamp(0, 255).round().to(torch.uint8)
            with torch.no_grad():
                want = [t.numpy()[0] for t in model(pixels[None].float())]
            got = loaded.predict({"image": Image.fromarray(pixels.permute(1, 2, 0).numpy(), "RGB")})
            worst = max(worst, float(np.abs(np.ravel(got["probs"]) - want[0]).max()),
                        float(np.abs(np.ravel(got["suggestive"]) - want[1]).max()))
        if worst > 0.03:
            sys.exit(f"Core ML doesn't match PyTorch ({worst:.3f})")
        print(f"Core ML matches PyTorch (max difference {worst:.4f}, fp16)", flush=True)


if __name__ == "__main__":
    main()
