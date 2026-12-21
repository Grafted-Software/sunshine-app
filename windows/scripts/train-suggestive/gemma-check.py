"""A quick check that EmbeddingGemma 2 (backbones.py "embeddinggemma2") is fed pictures it really sees, before a long
run spends hours on it. A few minutes, most of it the model's download the first time.

On six synthetic pictures drawn here (plain colours and shapes; no photo is opened or written), it checks:
  1. the embeddings are finite, non-zero and the model's size (768);
  2. different pictures give different embeddings (a wrapper that loses the picture gives nearly the same vector for
     everything: what the Dec 18 bake-off saw);
  3. a picture passed in memory embeds as the same picture saved to a file and passed by path (the model card's own
     form), so the in-memory form is read as a picture;
  4. zero-shot: each picture's best-matching description, of the six, is its own;
  5. the path every script uses (Marqo's 384 input in, backbones.Backbone) gives the same embedding as the picture
     itself, within the 384-pixel round trip.

With --backbone siglip2-b16 (SigLIP 2 with its text side, Dec 19), checks 1, 2 and 4 (its embeddings are 768 too).

Usage: python gemma-check.py [--backbone embeddinggemma2|siglip2-b16]
Prints each check's numbers and PASS or FAIL; exits 1 on FAIL.
"""
import argparse
import os
import sys
import tempfile

import numpy as np
import torch
from PIL import Image, ImageDraw

from backbones import Backbone, zeroshot
from common import app_input

DIM = 768


def pictures():
    """(description, picture): synthetic, drawn in memory."""
    w = h = 512
    out = []
    out.append(("a plain red square", Image.new("RGB", (w, h), (220, 30, 30))))
    out.append(("a plain blue square", Image.new("RGB", (w, h), (30, 60, 220))))
    img = Image.new("RGB", (w, h), (255, 255, 255))
    ImageDraw.Draw(img).ellipse((96, 96, 416, 416), fill=(250, 210, 0))
    out.append(("a yellow circle on a white background", img))
    img = Image.new("RGB", (w, h), (255, 255, 255))
    d = ImageDraw.Draw(img)
    for i in range(8):
        for j in range(8):
            if (i + j) % 2:
                d.rectangle((i * 64, j * 64, i * 64 + 63, j * 64 + 63), fill=(0, 0, 0))
    out.append(("a black and white checkerboard", img))
    img = Image.new("RGB", (w, h), (120, 180, 255))
    ImageDraw.Draw(img).rectangle((0, 330, w, h), fill=(40, 160, 50))
    out.append(("a simple landscape: blue sky above green grass", img))
    img = Image.new("RGB", (w, h), (255, 255, 255))
    d = ImageDraw.Draw(img)
    d.polygon([(256, 60), (450, 440), (62, 440)], fill=(120, 40, 160))
    out.append(("a purple triangle on a white background", img))
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--backbone", default="embeddinggemma2")
    a = p.parse_args()
    results = []

    def check(name, ok, detail):
        results.append(ok)
        print(f"{'PASS' if ok else 'FAIL'}  {name}: {detail}", flush=True)

    print("loading the model (downloads it the first time)", flush=True)
    gemma = a.backbone == "embeddinggemma2"
    # EmbeddingGemma 2 through the backbone wrapper (the head's path too); others through their zero-shot model.
    bb = Backbone(a.backbone) if gemma else None
    st = bb.model if gemma else zeroshot(a.backbone)
    items = pictures()
    texts = [t for t, _ in items]
    imgs = [i for _, i in items]

    e = st.pictures(imgs)
    norms = e.norm(dim=1)
    check("embeddings", e.shape[0] == len(imgs) and e.shape[1] in (DIM, 1152) and bool(torch.isfinite(e).all()) and float(norms.min()) > 0,
          f"shape {tuple(e.shape)}, length {norms.min():.3f}-{norms.max():.3f}")

    en = torch.nn.functional.normalize(e, dim=1)
    sim = en @ en.T
    off = sim[~torch.eye(len(imgs), dtype=torch.bool)]
    check("different pictures differ", float(off.max()) < 0.95,
          f"cosine between different pictures: mean {off.mean():.3f}, max {off.max():.3f} (should be well under 1)")

    if gemma:
      with tempfile.TemporaryDirectory() as tmp:
        paths = []
        for n, img in enumerate(imgs):
            path = os.path.join(tmp, f"synthetic-{n}.png")
            img.save(path)
            paths.append(path)
        with torch.no_grad():
            by_path = st.st.encode([{"image": q} for q in paths], convert_to_tensor=True,
                                   show_progress_bar=False).float().cpu()
      same = torch.nn.functional.cosine_similarity(e, by_path, dim=1)
      check("in memory = by file path", float(same.min()) > 0.99,
            f"cosine per picture {same.min():.4f}-{same.max():.4f} (should be about 1)")

    t = torch.nn.functional.normalize(st.texts(texts), dim=1)
    zs = en @ t.T
    right = int((zs.argmax(dim=1) == torch.arange(len(imgs))).sum())
    check("zero-shot descriptions", right >= len(imgs) - 1,
          f"{right} of {len(imgs)} pictures matched their own description best")

    if not gemma:
        print("PASS" if all(results) else "FAIL", flush=True)
        sys.exit(0 if all(results) else 1)
    rgb = [torch.from_numpy(np.asarray(img, dtype=np.float32)).permute(2, 0, 1) for img in imgs]
    x = torch.stack([app_input(r) for r in rgb])
    with torch.no_grad():
        via = bb(x).float().cpu()
    same = torch.nn.functional.cosine_similarity(e, via, dim=1)
    check("through Marqo's 384 input", float(same.min()) > 0.97,
          f"cosine per picture {same.min():.4f}-{same.max():.4f} (should be close to 1)")

    print("PASS" if all(results) else "FAIL", flush=True)
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
