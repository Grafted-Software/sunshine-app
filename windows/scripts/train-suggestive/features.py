"""Marqo's features for every picked image, prepared the way the Windows scan prepares a photo region
(common.app_input), on the GPU. Training images are used --augment times each, each time looking like something
else on a screen: a crop of it, re-saved as JPEG, a little brighter or darker, and shown anywhere from a thumbnail
to a large photo (150 to 1,200 px on the long edge). Validation images are shown twice, unaltered: large (760 px,
the blind eval's page) and small (300 px, its thumbnail).

First checks Python's preprocessing against the app's (common.selftest) and, when the shipped Marqo model is in
..\\..\\models, PyTorch's Marqo against it. Prints counts and timings only.

With --tiles K (Dec 18), each training image also gets K looks as iOS screen share crops it: the image across a
phone's screen (1170 x 2532), then one of iOS's tiles that is at least half picture (Detector.tileRects: three squares
of the screen's width, and a grid of half-size ones). iOS's add-on false alarms came from those zoomed crops. Validation
images then get two more looks: the screen-width square and the half-size square at the picture's centre.

With --backbone <name> (Dec 18, the backbone bake-off: backbones.py), another backbone's pooled features instead of
Marqo's, from the same looks; nsfw is then 0 (only Marqo has that output).

With --limit N (Dec 18, the bake-off's smoke test), only N of the picked images, a seeded random sample (the same
one for every backbone).

Usage: python features.py [--augment 4] [--tiles 0] [--backbone marqo] [--limit N] [--out <file>] [--workers 12] [--batch 256]
Writes features.npz (features, nsfw, labels, bucket, split, image, variant, backbone) to the data folder.
"""
import argparse
import io
import os
import random
import time

import numpy as np
import torch
from PIL import Image, ImageEnhance

from common import CLASSES, MARQO_ARCH, MARQO_REPO, MARQO_REVISION, SIZE, app_input, data_dir, selftest

VAL_SIZES = {"page": 760, "thumb": 300}
PHONE = (1170, 2532)


def phone_tiles():
    """iOS's Detector.tileRects(1170, 2532, fineGrid: true): (x, y, side)."""
    w, h = PHONE
    big = [(0, o, w) for o in (0, (h - w) // 2, h - w)]
    fine = w // 2
    def offsets(length):
        count = max(2, -(-length // fine))
        return [round((length - fine) * i / (count - 1)) for i in range(count)]
    return big + [(x, y, fine) for x in offsets(w) for y in offsets(h)]


def on_phone(img, rng=None):
    """The image across a phone's screen, then one of iOS's tiles that's at least half picture: a random one, or with
    no rng the screen-width square and the half-size square at the picture's centre (validation)."""
    w, h = PHONE
    k = min(w / img.width, h / img.height)
    pw, ph = max(1, round(img.width * k)), max(1, round(img.height * k))
    px, py = (w - pw) // 2, (h - ph) // 2
    screen = Image.new("RGB", PHONE, (16, 16, 16))
    screen.paste(img.resize((pw, ph), Image.BICUBIC), (px, py))
    def picture_share(t):
        x, y, side = t
        ix = max(0, min(x + side, px + pw) - max(x, px))
        iy = max(0, min(y + side, py + ph) - max(y, py))
        return ix * iy / (side * side)
    tiles = [t for t in phone_tiles() if picture_share(t) >= 0.5]
    if rng is None:
        cy = py + ph // 2
        big = min((t for t in tiles if t[2] == w), key=lambda t: abs(t[1] + t[2] // 2 - cy), default=None)
        fine = min((t for t in tiles if t[2] < w), key=lambda t: abs(t[0] + t[2] // 2 - w // 2) + abs(t[1] + t[2] // 2 - cy),
                   default=None)
        return [screen.crop((x, y, x + s, y + s)) if s else None for x, y, s in [big or (0, 0, 0), fine or (0, 0, 0)]]
    x, y, side = rng.choice(tiles) if tiles else (0, (h - w) // 2, w)
    return screen.crop((x, y, x + side, y + side))


def load_marqo():
    import timm
    from huggingface_hub import hf_hub_download
    from safetensors.torch import load_file

    weights = hf_hub_download(MARQO_REPO, "model.safetensors", revision=MARQO_REVISION)
    model = timm.create_model(MARQO_ARCH, pretrained=False, num_classes=2)
    model.load_state_dict(load_file(weights), strict=True)
    return model.eval()


def check_against_shipped(model):
    """PyTorch's Marqo against the app's ONNX file on export-models.py's fixed inputs, when it's there."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "models", "marqo-nsfw-384.onnx")
    if not os.path.exists(path):
        print("shipped Marqo not found in models\\ (run scripts\\build-installer.ps1 once to compare); skipped")
        return
    import onnxruntime as ort

    g = torch.linspace(-1.5, 1.5, SIZE)
    gradient = torch.stack([g[None, :].expand(SIZE, SIZE), g[:, None].expand(SIZE, SIZE), -g[None, :].expand(SIZE, SIZE)])
    noise = torch.from_numpy(np.random.default_rng(7).standard_normal((3, SIZE, SIZE)).astype(np.float32))
    session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])
    worst = 0.0
    with torch.no_grad():
        for x in (gradient, noise):
            want = torch.softmax(model(x[None]), -1).numpy()[0]
            got = session.run(None, {"image": x[None].numpy()})[0][0]
            worst = max(worst, float(np.abs(want - got).max()))
    assert worst < 1e-4, f"PyTorch's Marqo doesn't match the shipped model ({worst})"
    print(f"PyTorch's Marqo matches the shipped model (max difference {worst:.2e})")


class Images(torch.utils.data.Dataset):
    """(app input, labels, bucket, split, image, variant) for each image and variant."""

    def __init__(self, folder, rows, augment, seed, tiles=0):
        self.folder, self.items, self.seed = folder, [], seed
        for index, row in enumerate(rows):
            if row["split"] == "train":
                self.items += [(index, row, "aug", k) for k in range(augment)]
                self.items += [(index, row, "tile", augment + k) for k in range(tiles)]
            else:
                self.items += [(index, row, name, 0) for name in VAL_SIZES]
                if tiles:
                    self.items += [(index, row, name, 0) for name in ("tile-wide", "tile-fine")]

    def __len__(self):
        return len(self.items)

    def __getitem__(self, i):
        index, row, variant, k = self.items[i]
        rng = random.Random(f"{self.seed}:{row['id']}:{k}")
        try:
            img = Image.open(os.path.join(self.folder, row["id"] + ".jpg")).convert("RGB")
        except OSError:
            return None
        if variant == "tile" or variant.startswith("tile-"):
            # iOS hands the add-on its crop at the screen's own pixels; the scan prepares it the same way.
            img = on_phone(img, rng) if variant == "tile" else on_phone(img)[variant == "tile-fine"]
            if img is None:
                return None
            long = max(img.size)
        elif variant == "aug":
            if rng.random() < 0.5:
                share = rng.uniform(0.7, 1.0)
                w, h = img.size
                cw, ch = max(1, int(w * share ** 0.5)), max(1, int(h * share ** 0.5))
                x, y = rng.randint(0, w - cw), rng.randint(0, h - ch)
                img = img.crop((x, y, x + cw, y + ch))
            if rng.random() < 0.5:
                buf = io.BytesIO()
                img.save(buf, "JPEG", quality=rng.randint(50, 90))
                img = Image.open(io.BytesIO(buf.getvalue())).convert("RGB")
            if rng.random() < 0.5:
                img = ImageEnhance.Brightness(img).enhance(rng.uniform(0.92, 1.08))
            long = int(round(np.exp(rng.uniform(np.log(150), np.log(1200)))))
        else:
            long = VAL_SIZES[variant]
        # Shown on screen at `long` px on its long edge (a browser's resampling), then prepared as the scan does.
        w, h = img.size
        scale = long / max(w, h)
        img = img.resize((max(1, round(w * scale)), max(1, round(h * scale))), Image.BICUBIC)
        x = torch.from_numpy(np.asarray(img, dtype=np.float32).copy()).permute(2, 0, 1)
        labels = torch.tensor([int(row[c]) for c in CLASSES], dtype=torch.uint8)
        return app_input(x).half(), labels, row["bucket"], row["split"], index, variant


def collate(batch):
    batch = [b for b in batch if b is not None]
    if not batch:
        return None
    x, y, bucket, split, index, variant = zip(*batch)
    return torch.stack(x), torch.stack(y), bucket, split, index, variant


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--augment", type=int, default=4)
    p.add_argument("--tiles", type=int, default=0)
    p.add_argument("--out", help="where to write, instead of the data folder's features.npz")
    p.add_argument("--backbone", default="marqo", help="backbones.py's name for the backbone (default marqo)")
    p.add_argument("--workers", type=int, default=max(1, min(12, (os.cpu_count() or 4) - 2)))
    p.add_argument("--batch", type=int, default=256)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--limit", type=int, default=0, help="only this many images, a seeded random sample")
    a = p.parse_args()
    selftest()
    root = data_dir()
    header, *lines = open(os.path.join(root, "picks.tsv"), encoding="utf-8").read().splitlines()
    names = header.split("\t")
    rows = [dict(zip(names, line.split("\t"))) for line in lines]
    if 0 < a.limit < len(rows):
        rows = random.Random(a.seed).sample(rows, a.limit)
    if a.backbone == "marqo":
        model = load_marqo()
        check_against_shipped(model)
        def pool(x):
            pooled = model.forward_head(model.forward_features(x), pre_logits=True)
            return pooled, torch.softmax(model.head(pooled).float(), -1)[:, 0]
    else:
        from backbones import Backbone, names
        chosen = names(a.backbone)
        if len(chosen) != 1:
            raise SystemExit("--backbone takes one name")
        model = Backbone(chosen[0])
        def pool(x):
            pooled = model(x)
            return pooled, torch.zeros(len(x), device=x.device)
        print(f"backbone {a.backbone}: {model.features} features")
    device = "cuda" if torch.cuda.is_available() else "cpu"
    model = model.to(device)
    if device == "cuda":
        model = model.half()
    val_looks = 2 + (2 if a.tiles else 0)
    print(f"{len(rows)} images on {device}; {a.augment + a.tiles} looks at each training image, {val_looks} at each "
          "validation image")

    data = Images(os.path.join(root, "images"), rows, a.augment, a.seed, a.tiles)
    loader = torch.utils.data.DataLoader(data, batch_size=a.batch, num_workers=a.workers, collate_fn=collate,
                                         persistent_workers=a.workers > 0)
    out = {k: [] for k in ("features", "nsfw", "labels", "bucket", "split", "image", "variant")}
    start, done = time.time(), 0
    with torch.no_grad():
        for batch in loader:
            if batch is None:
                continue
            x, y, bucket, split, index, variant = batch
            x = x.to(device) if device == "cuda" else x.float()
            pooled, nsfw = pool(x)
            out["features"].append(pooled.float().cpu().numpy().astype(np.float16))
            out["nsfw"].append(nsfw.cpu().numpy().astype(np.float16))
            out["labels"].append(y.numpy())
            out["bucket"] += bucket
            out["split"] += split
            out["image"] += index
            out["variant"] += variant
            done += len(x)
            if done // a.batch % 20 == 0:
                print(f"{done} of {len(data)} ({time.time() - start:.0f} s)", flush=True)
    path = a.out or os.path.join(root, "features.npz")
    np.savez(path, features=np.concatenate(out["features"]), nsfw=np.concatenate(out["nsfw"]),
             labels=np.concatenate(out["labels"]), bucket=np.array(out["bucket"]), split=np.array(out["split"]),
             image=np.array(out["image"]), variant=np.array(out["variant"]), backbone=np.array(a.backbone))
    print(f"{done} looks in {time.time() - start:.0f} s; wrote {path}")


if __name__ == "__main__":
    main()
