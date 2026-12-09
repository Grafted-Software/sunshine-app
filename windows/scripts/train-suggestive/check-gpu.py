"""Checks the GPU is usable for training: its name and compute capability, and how fast Marqo's ViT-Tiny runs on it.

Usage: python check-gpu.py
"""
import time

import timm
import torch

from common import MARQO_ARCH, SIZE, selftest

selftest()
print(f"torch {torch.__version__}, CUDA {torch.version.cuda}")
if not torch.cuda.is_available():
    raise SystemExit("no CUDA GPU: install the CUDA build (requirements.txt) and a current NVIDIA driver")
props = torch.cuda.get_device_properties(0)
print(f"{props.name}, sm_{props.major}{props.minor}, {props.total_memory / 2**30:.0f} GB")
model = timm.create_model(MARQO_ARCH, pretrained=False, num_classes=2).cuda().eval().half()
x = torch.randn(256, 3, SIZE, SIZE, device="cuda", dtype=torch.half)
with torch.no_grad():
    model(x)
    torch.cuda.synchronize()
    start = time.time()
    for _ in range(5):
        model(x)
    torch.cuda.synchronize()
print(f"ViT-Tiny at {SIZE} px: {5 * 256 / (time.time() - start):.0f} images a second")
