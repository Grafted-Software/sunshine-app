"""Freepik/nsfw_image_detector (EVA02-Base 448, MIT) -> Core ML, for Sunshine iOS stage 2.

Same pinned revision as windows/scripts/export-models.py. The wrapper takes a
0-255 RGB image (what Vision hands a VNCoreMLRequest), applies the model's CLIP
mean/std, and ends in a softmax over neutral / low / medium / high.
"""
import hashlib, os, sys, json
import numpy as np
import torch, timm
import coremltools as ct
from huggingface_hub import hf_hub_download
from safetensors.torch import load_file

REPO = "Freepik/nsfw_image_detector"
REV = "15b85477e4fd2000db76ae9aae0f89a72f95e2e3"
ARCH = "eva02_base_patch14_448"
SIZE = 448
LABELS = ["neutral", "low", "medium", "high"]
MEAN = [0.48145466, 0.4578275, 0.40821073]
STD = [0.26862954, 0.26130258, 0.27577711]
OUT = sys.argv[1] if len(sys.argv) > 1 else "FreepikNSFW.mlpackage"

class Wrapped(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model
        self.register_buffer("mean", torch.tensor(MEAN).view(1, 3, 1, 1) * 255)
        self.register_buffer("std", torch.tensor(STD).view(1, 3, 1, 1) * 255)
    def forward(self, image):
        x = (image - self.mean) / self.std
        return torch.softmax(self.model(x), dim=-1)

timm.layers.set_fused_attn(False)
weights = hf_hub_download(REPO, "model.safetensors", revision=REV)
print("weights sha256", hashlib.sha256(open(weights, "rb").read()).hexdigest(), flush=True)
model = timm.create_model(ARCH, pretrained=False, num_classes=4)
state = load_file(weights)
state = {k: v.float() for k, v in state.items()}
model.load_state_dict(state, strict=True)
wrapped = Wrapped(model).eval()

example = torch.rand(1, 3, SIZE, SIZE) * 255
with torch.no_grad():
    ref = wrapped(example).numpy()[0]
    print("torch probs on noise", dict(zip(LABELS, [round(float(p), 4) for p in ref])), flush=True)
    traced = torch.jit.trace(wrapped, example)
    traced_out = traced(example).numpy()[0]
    print("trace max diff", float(np.abs(ref - traced_out).max()), flush=True)

mlmodel = ct.convert(
    traced,
    inputs=[ct.ImageType(name="image", shape=(1, 3, SIZE, SIZE), color_layout=ct.colorlayout.RGB, scale=1.0)],
    classifier_config=ct.ClassifierConfig(LABELS),
    convert_to="mlprogram",
    minimum_deployment_target=ct.target.iOS17,
    compute_precision=ct.precision.FLOAT16,
    compute_units=ct.ComputeUnit.ALL,
)
mlmodel.author = "Freepik (model, MIT); converted for Sunshine"
mlmodel.license = "MIT"
mlmodel.short_description = f"Freepik nsfw_image_detector @ {REV[:10]}: neutral / low / medium / high"
mlmodel.version = REV[:10]
fp16_path = OUT.replace(".mlpackage", "-fp16.mlpackage")
mlmodel.save(fp16_path)
print("saved", fp16_path, flush=True)

# 8-bit per-channel linear weights: half the fp16 size, well under coremltools' accuracy risk for palettization.
from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel"))
small = linear_quantize_weights(mlmodel, cfg)
small.save(OUT)
print("saved", OUT, flush=True)

def du(path):
    total = 0
    for root, _, files in os.walk(path):
        for f in files:
            total += os.path.getsize(os.path.join(root, f))
    return total / 1e6
print(f"sizes: fp16 {du(fp16_path):.1f} MB, int8 {du(OUT):.1f} MB", flush=True)
