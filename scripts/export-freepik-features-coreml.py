"""Core ML export of Freepik/nsfw_image_detector that also outputs its 768 pooled features.

Same weights, revision, wrapper and int8 weight quantisation as scripts/export-freepik-coreml.py (the shipped stage 2
model), but not a classifier: two outputs, `probs` (the 4-way softmax, in the shipped model's order) and `features`
(timm `forward_head(forward_features(x), pre_logits=True)`: the mean of the final block's patch tokens, then `fc_norm`;
the input of Freepik's own classifier layer). BlindEval records the features for every crop its stage 2 scores
(`--features`), so a small head trained elsewhere can be replayed on iOS's own crops. The apps download it from the
server's `stage2-features` slot (packed with scripts/pack-model.py, named FreepikNSFW) for the head they run on those
features (`Core/Detection/FreepikHead.swift`).

    uv run --no-project --python 3.12 --with torch --with timm --with coremltools --with safetensors \
      --with huggingface_hub --with pillow python scripts/export-freepik-features-coreml.py <out.mlpackage> \
      [--check <reference.npz> --shipped <FreepikNSFW.mlpackage>]

`--check` takes a reference: an npz holding `ref_features` [768] (the features of a synthetic 480 x 640 picture, made
by `reference_picture()` below, through the reference preprocessing) and, optionally, `ref_probs`. It compares this
export's features on that picture with them (cosine) and this export's probabilities with the shipped model's on
the same inputs. Prints numbers and PASS or FAIL only.
"""
import argparse
import hashlib
import os
import sys

import numpy as np
import torch
import torch.nn.functional as F
import timm
import coremltools as ct
from huggingface_hub import hf_hub_download
from safetensors.torch import load_file

REPO = "Freepik/nsfw_image_detector"
REV = "15b85477e4fd2000db76ae9aae0f89a72f95e2e3"
ARCH = "eva02_base_patch14_448"
SIZE = 448
MEAN = [0.48145466, 0.4578275, 0.40821073]
STD = [0.26862954, 0.26130258, 0.27577711]


class Wrapped(torch.nn.Module):
    """A 0-255 RGB image in (what Vision hands a VNCoreMLRequest); the softmax and the pooled features out."""

    def __init__(self, model):
        super().__init__()
        self.model = model
        self.register_buffer("mean", torch.tensor(MEAN).view(1, 3, 1, 1) * 255)
        self.register_buffer("std", torch.tensor(STD).view(1, 3, 1, 1) * 255)

    def forward(self, image):
        x = (image - self.mean) / self.std
        features = self.model.forward_head(self.model.forward_features(x), pre_logits=True)
        return torch.softmax(self.model.head(features), dim=-1), features


def load():
    timm.layers.set_fused_attn(False)
    weights = hf_hub_download(REPO, "model.safetensors", revision=REV)
    print("weights sha256", hashlib.sha256(open(weights, "rb").read()).hexdigest()[:16], flush=True)
    model = timm.create_model(ARCH, pretrained=False, num_classes=4)
    model.load_state_dict({k: v.float() for k, v in load_file(weights).items()}, strict=True)
    return Wrapped(model).eval()


def reference_picture(h=480, w=640):
    """The reference's synthetic 8-bit RGB picture: smooth gradients plus a checker, made by a formula (no file)."""
    y, x = np.mgrid[0:h, 0:w].astype(np.float64)
    r = 127.5 + 127.5 * np.sin(x / 37.0) * np.cos(y / 53.0)
    g = 255.0 * x / (w - 1)
    b = np.where(((x // 40) + (y // 40)) % 2 == 0, 220.0, 35.0)
    return np.clip(np.stack([r, g, b], -1).round(), 0, 255).astype(np.uint8)


def reference_input(rgb):
    """The reference preprocessing up to the model's 448 input, in 0..255: 2x2 mip halving while the long edge halved
    stays at least 384, a 384 x 384 bilinear squash (half-pixel centres, no antialias), then bilinear to 448.
    (The picture is first shrunk to at most 672 px; the reference picture already is.)"""
    x = torch.from_numpy(rgb).permute(2, 0, 1)[None].float()
    while max(x.shape[-2:]) // 2 >= 384 and min(x.shape[-2:]) >= 2:
        h, w = x.shape[-2] // 2, x.shape[-1] // 2
        x = F.avg_pool2d(x[..., : h * 2, : w * 2], 2)
    x = F.interpolate(x, size=(384, 384), mode="bilinear", align_corners=False, antialias=False)
    return F.interpolate(x, size=(SIZE, SIZE), mode="bilinear", align_corners=False)


def as_pil(x):
    from PIL import Image
    return Image.fromarray(x[0].permute(1, 2, 0).clamp(0, 255).round().byte().numpy(), "RGB")


def cosine(a, b):
    a, b = np.asarray(a, np.float64).ravel(), np.asarray(b, np.float64).ravel()
    return float(a @ b / (np.linalg.norm(a) * np.linalg.norm(b)))


def check(out, reference, shipped, wrapped):
    ref = np.load(reference)
    pic = reference_input(reference_picture())
    ok = True
    with torch.no_grad():
        _, torch_feat = wrapped(pic.round())
    c = cosine(torch_feat.numpy(), ref["ref_features"])
    print(f"torch float32 features vs reference: cosine {c:.5f}", flush=True)
    mine = ct.models.MLModel(out)
    got = mine.predict({"image": as_pil(pic)})
    c = cosine(got["features"], ref["ref_features"])
    print(f"Core ML features vs reference: cosine {c:.5f} ({'PASS' if c >= 0.99 else 'FAIL'})", flush=True)
    ok &= c >= 0.99
    if shipped:
        theirs = ct.models.MLModel(shipped)
        out_name = [o.name for o in theirs.get_spec().description.output if o.type.WhichOneof("Type") == "dictionaryType"][0]
        labels = ["neutral", "low", "medium", "high"]
        rng = np.random.default_rng(0)
        pictures = [pic, torch.from_numpy(rng.uniform(0, 255, (1, 3, SIZE, SIZE)).astype(np.float32))]
        for k in range(4):
            yy, xx = np.mgrid[0:SIZE, 0:SIZE]
            p = np.stack([(xx * (k + 1)) % 256, (yy * (k + 2)) % 256, ((xx + yy) * (k + 3)) % 256]).astype(np.float32)
            pictures.append(torch.from_numpy(p)[None])
        worst = 0.0
        for p in pictures:
            image = as_pil(p)
            a = np.array(mine.predict({"image": image})["probs"]).ravel()
            d = theirs.predict({"image": image})[out_name]
            b = np.array([d[l] for l in labels])
            worst = max(worst, float(np.abs(a - b).max()))
        print(f"probabilities vs the shipped model, {len(pictures)} pictures: largest difference {worst:.5f} "
              f"({'PASS' if worst <= 0.02 else 'FAIL'})", flush=True)
        ok &= worst <= 0.02
    print("check: " + ("PASS" if ok else "FAIL"), flush=True)
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--check")
    ap.add_argument("--shipped")
    a = ap.parse_args()
    wrapped = load()
    example = torch.rand(1, 3, SIZE, SIZE) * 255
    with torch.no_grad():
        probs, feats = wrapped(example)
        whole = torch.softmax(wrapped.model((example - wrapped.mean) / wrapped.std), -1)
        print("forward vs forward_head + head: max diff", float((probs - whole).abs().max()), flush=True)
        traced = torch.jit.trace(wrapped, example)
    if not os.path.exists(a.out):
        mlmodel = ct.convert(
            traced,
            inputs=[ct.ImageType(name="image", shape=(1, 3, SIZE, SIZE), color_layout=ct.colorlayout.RGB, scale=1.0)],
            outputs=[ct.TensorType(name="probs"), ct.TensorType(name="features")],
            convert_to="mlprogram",
            minimum_deployment_target=ct.target.iOS17,
            compute_precision=ct.precision.FLOAT16,
            compute_units=ct.ComputeUnit.ALL,
        )
        from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
        cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel"))
        small = linear_quantize_weights(mlmodel, cfg)
        small.author = "Freepik (model, MIT); converted for Sunshine"
        small.license = "MIT"
        small.short_description = f"Freepik nsfw_image_detector @ {REV[:10]}: probabilities and pooled features"
        small.version = REV[:10]
        small.save(a.out)
        print("saved", a.out, flush=True)
    if a.check and not check(a.out, a.check, a.shipped, wrapped):
        sys.exit(1)


if __name__ == "__main__":
    main()
