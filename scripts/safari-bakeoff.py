#!/usr/bin/env python3
"""Safari second-opinion bake-off: what each way of deciding would report, on labeled lists. Blind, numbers only.

Safari is the one path where Marqo (ViT-Tiny) has the last word on "explicit": Windows and screen share both ask
Freepik. This scores each image of a list the way the Safari handler shows it to Marqo (at most 512 px, squashed to
384 x 384, plus three square tiles when the long edge is 1.25 times the short one or more: `Detector.tileRects`),
and the whole image with candidate second opinions. `table` then prints, per class and Sensitivity level, what each
decision rule would report, so a rule's saving on neutral images can be read beside its cost on the explicit set.

  safari-bakeoff.py score <results.jsonl> <list.tsv>... [--per-class N] [--models freepik,viddexa-nano,...]
      Lists are "<class folder><tab><url>" lines (windows/scripts/eval-sets/README.md): openimages-seed1.tsv,
      pixabay-list.py's output, unsafebench-serve.py's 127.0.0.1 list (the explicit tier, with HF_TOKEN). Each image
      is fetched into memory, scored and dropped; nothing is written but a line of numbers per image, keyed by a hash
      of its bytes. Running it again carries on where it stopped. --per-class takes the first N of each class per list.
  safari-bakeoff.py table <results.jsonl> [--level high] [--cuts 0.05,0.1,0.2,0.3,0.5] [--strata]
      Per class: what each rule reports, and for each second opinion and cut-off how many of today's reports it keeps:
      on neutral classes that is the saving, on the explicit tier (`sexual`) it is the cost. --strata shows each
      neutral stratum besides their total.

Second opinions (--models, all by default; each downloads from Hugging Face at a pinned revision on first use):
  freepik        Freepik/nsfw_image_detector, EVA02-Base 448, MIT: the closer look Windows and screen share use.
                 Counts as P(medium) + P(high). 87 MB as int8, too large for the Safari handler today.
  viddexa-nano   viddexa/nsfw-detection-2-nano, EfficientNet-B0 224, 4M parameters, Apache-2.0. Counts as
                 P(porn) + P(hentai). Its training data isn't stated on its card.
  viddexa-mini   viddexa/nsfw-detection-2-mini, EfficientNet-B4 380, 18M parameters, Apache-2.0. As above.
  owen-xs/-s     OwenElliott/image-safety-classifier-xs / -s, SwiftFormer 224, 3M / 6M parameters, MIT. Counts as
                 P(NSFW). By Marqo's author, with labels checked against Marqo: not an independent opinion.
  falconsai      Falconsai/nsfw_image_detection, ViT-Base 224, 86M parameters, Apache-2.0. Counts as P(nsfw).

Rules in the table (the explicit image score only; the add-on, Vision's swimsuit label, keywords and Apple's check
need the app itself, so BlindEval stays the check of the whole pipeline):
  today              best of the image and its tiles (Safari since Oct 25)
  whole              the image alone, no tiles (the server's `safari.tiles: false`)
  capped             a tile counts for at most the whole image's score + 0.30
  whole, both ways   the image alone, and its mirror image must score as high: a second look that isn't the same
                     picture scored twice
  <model> at t       "today", reported (or urgent) only when the second opinion's explicit probability reaches t

PyTorch isn't Core ML: scores differ a little from the phone's (fp16 weights, Vision's resampling). Read the rules
against each other, then confirm the chosen one in BlindEval.

Needs torch, timm, transformers, pillow, numpy, safetensors, huggingface_hub, for example:
  uv run --no-project --python 3.12 --with torch --with timm --with transformers --with pillow --with numpy \\
    --with safetensors --with huggingface_hub python scripts/safari-bakeoff.py score results.jsonl list.tsv
Known to work: torch 2.9 (CPU), timm 1.0.31, transformers 4.57. It runs on CUDA when torch has it (BAKEOFF_DEVICE=cpu
forces the CPU); PyPI's Windows torch is CPU-only, so add --index https://download.pytorch.org/whl/cu128 for a GPU
(cu128 or later for an RTX 50-series).
"""
import hashlib
import io
import json
import math
import os
import sys
import urllib.request

SIZE = 384
MARQO = ("Marqo/nsfw-image-detection-384", "0c26ec22111b83f106d72a55f611ec35962bcb65")  # train-suggestive/common.py
SECOND = {
    # name: (kind, repo, revision)
    "freepik": ("timm", "Freepik/nsfw_image_detector", "15b85477e4fd2000db76ae9aae0f89a72f95e2e3"),
    "viddexa-nano": ("transformers", "viddexa/nsfw-detection-2-nano", "12e57200346246b37382f746e4d94d10b014f6a1"),
    "viddexa-mini": ("transformers", "viddexa/nsfw-detection-2-mini", "15f61cddc0a1a2a9176f018fb6838ef92c8163cc"),
    "owen-xs": ("timm", "OwenElliott/image-safety-classifier-xs", "54f4560bd9c5ee92d45dc30418a8f8680e80de6d"),
    "owen-s": ("timm", "OwenElliott/image-safety-classifier-s", "015042b0eab17f1b17f2986527386346fb0d94be"),
    "falconsai": ("transformers", "Falconsai/nsfw_image_detection", "96cb0d0342c7afb80cab76ecc58b265fa44da256"),
}
# What counts as "explicit" in each second opinion's output, by class name (lowercased).
EXPLICIT = {
    "freepik": ("medium", "high"), "viddexa-nano": ("porn", "hentai"), "viddexa-mini": ("porn", "hentai"),
    "owen-xs": ("nsfw",), "owen-s": ("nsfw",), "falconsai": ("nsfw",),
}
# SensitivityLevel.scoring (Core/Detection/Episodes.swift): concerning from, urgent from.
LEVELS = {"low": (0.75, 0.95), "medium": (0.60, 0.90), "high": (0.60, 0.80)}
TILE_ASPECT = 1.25  # Detector.tileAspectMinimum
CAP = 0.30


# MARK: - Scoring

def tile_rects(width, height):
    """Detector.tileRects for an image of at most 512 px (no fine grid): three squares along the long edge."""
    short, long = min(width, height), max(width, height)
    if short <= 0 or long < short * TILE_ASPECT:
        return []
    offsets = [0, (long - short) // 2, long - short]
    return [(o, 0, short, short) if width >= height else (0, o, short, short) for o in offsets]


def fetch(url):
    """The image's bytes, or None. https, or http on this machine (unsafebench-serve.py)."""
    if not (url.startswith("https://") or url.startswith("http://127.0.0.1:")):
        return None
    try:
        request = urllib.request.Request(url, headers={"User-Agent": "soulair-blind-eval"})
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.read(16 * 1024 * 1024)
    except Exception:
        return None


def decode(data):
    """RGB, at most 512 px on the long edge, as `SafariWebExtensionHandler.downsample` hands it to the detector."""
    from PIL import Image, ImageOps
    try:
        image = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert("RGB")
    except Exception:
        return None
    image.thumbnail((512, 512), Image.LANCZOS)
    return image


def device():
    """CUDA when torch has it (BAKEOFF_DEVICE=cpu forces the CPU). Preprocessing stays on the CPU, so only the
    models' fp32 arithmetic moves: scores match the CPU's to float noise."""
    import torch
    wanted = os.environ.get("BAKEOFF_DEVICE", "")
    return torch.device(wanted or ("cuda" if torch.cuda.is_available() else "cpu"))


def squashed(array, size):
    """An RGB array squashed to size x size (Vision's scaleFill), float 0..255, [3, size, size]."""
    import torch
    import torch.nn.functional as F
    x = torch.from_numpy(array.copy()).permute(2, 0, 1).float()[None]
    return F.interpolate(x, size=(size, size), mode="bilinear", align_corners=False, antialias=True)[0]


class Marqo:
    def __init__(self):
        import timm
        from huggingface_hub import hf_hub_download
        from safetensors.torch import load_file
        self.model = timm.create_model("vit_tiny_patch16_384", pretrained=False, num_classes=2)
        self.model.load_state_dict(load_file(hf_hub_download(MARQO[0], "model.safetensors", revision=MARQO[1])), strict=True)
        self.device = device()
        self.model.to(self.device).eval()

    def scores(self, array):
        """P(explicit) on the whole image and then on each tile, and on the whole image mirrored."""
        import torch
        height, width = array.shape[:2]
        crops = [array] + [array[y:y + h, x:x + w] for x, y, w, h in tile_rects(width, height)]
        whole = squashed(array, SIZE)
        batch = torch.stack([whole] + [squashed(c, SIZE) for c in crops[1:]] + [torch.flip(whole, dims=[2])]) / 127.5 - 1.0
        with torch.no_grad():
            scores = torch.softmax(self.model(batch.to(self.device)), dim=-1)[:, 0].tolist()
        return scores[:-1], scores[-1]


class Second:
    """One second opinion on the whole image, with its own preprocessing (its timm transform or its Hugging Face
    processor): every class probability, by class name."""

    def __init__(self, name):
        import torch
        kind, repo, revision = SECOND[name]
        self.torch = torch
        if kind == "timm":
            import timm
            from huggingface_hub import hf_hub_download
            from safetensors.torch import load_file
            config = json.load(open(hf_hub_download(repo, "config.json", revision=revision), encoding="utf-8"))
            cfg = config.get("pretrained_cfg", {})
            self.model = timm.create_model(config["architecture"], pretrained=False, num_classes=config["num_classes"])
            self.model.load_state_dict(load_file(hf_hub_download(repo, "model.safetensors", revision=revision)), strict=True)
            transform = timm.data.create_transform(**timm.data.resolve_data_config({}, pretrained_cfg=cfg))
            self.prepare = lambda image: transform(image)[None]
            names = config.get("label_names") or cfg.get("label_names") or []
            self.labels = [n.lower() for n in names]
            self.forward = self.model
        else:
            from transformers import AutoImageProcessor, AutoModelForImageClassification
            processor = AutoImageProcessor.from_pretrained(repo, revision=revision)
            self.model = AutoModelForImageClassification.from_pretrained(repo, revision=revision, use_safetensors=True)
            self.prepare = lambda image: processor(images=image, return_tensors="pt")["pixel_values"]
            self.labels = [self.model.config.id2label[i].lower() for i in range(self.model.config.num_labels)]
            self.forward = lambda x: self.model(pixel_values=x).logits
        self.device = device()
        self.model.to(self.device).eval()
        missing = [c for c in EXPLICIT[name] if c not in self.labels]
        if missing:
            sys.exit(f"{name}: no class {missing} among {self.labels}")

    def scores(self, image):
        with self.torch.no_grad():
            return self.torch.softmax(self.forward(self.prepare(image).to(self.device)), dim=-1)[0].tolist()


def read_lists(paths, per_class):
    entries = []
    for path in paths:
        taken = {}
        for line in open(path, encoding="utf-8"):
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 2 or not parts[0]:
                continue
            label, url = parts
            if per_class and taken.get(label, 0) >= per_class:
                continue
            taken[label] = taken.get(label, 0) + 1
            entries.append((label, url))
    return entries


def score(args):
    import numpy as np
    per_class, names = 0, list(SECOND)
    if "--per-class" in args:
        i = args.index("--per-class")
        per_class = int(args[i + 1])
        del args[i:i + 2]
    if "--models" in args:
        i = args.index("--models")
        names = [n for n in args[i + 1].split(",") if n]
        del args[i:i + 2]
    unknown = [n for n in names if n not in SECOND]
    if len(args) < 2 or unknown:
        sys.exit(f"unknown model {unknown}" if unknown else __doc__)
    out, lists = args[0], args[1:]
    entries = read_lists(lists, per_class)
    done = set()
    if os.path.exists(out):
        done = {json.loads(line)["key"] for line in open(out, encoding="utf-8") if line.strip()}
    marqo = Marqo()
    seconds = {name: Second(name) for name in names}
    print(f"{len(entries)} images listed, {len(done)} already scored; second opinions: {', '.join(names) or 'none'}; on {marqo.device}", flush=True)
    scored = missing = 0
    with open(out, "a", encoding="utf-8") as results:
        for label, url in entries:
            # Keyed by the address's hash to carry on after a stop, and by the bytes' hash as the blind evals are.
            key = hashlib.sha256(url.encode()).hexdigest()[:16]
            if key in done:
                continue
            data = fetch(url)
            image = decode(data) if data else None
            if image is None:
                missing += 1
                continue
            array = np.asarray(image)
            crops, mirrored = marqo.scores(array)
            record = {"key": key, "id": hashlib.sha256(data).hexdigest()[:16], "label": label, "w": image.width,
                      "h": image.height, "mq": [round(v, 4) for v in crops], "mqm": round(mirrored, 4)}
            for name, model in seconds.items():
                record[name] = dict(zip(model.labels, (round(v, 4) for v in model.scores(image))))
            results.write(json.dumps(record) + "\n")
            results.flush()
            scored += 1
            if scored % 50 == 0:
                print(f"{scored} scored, {missing} couldn't be fetched or decoded", flush=True)
    print(f"done: {scored} scored, {missing} couldn't be fetched or decoded")


# MARK: - Table

def wilson(k, n, z=1.96):
    if n == 0:
        return 0.0, 0.0
    p = k / n
    denominator = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / denominator
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / denominator
    return max(0.0, centre - half), min(1.0, centre + half)


def explicit(record, name):
    return sum(record[name].get(c, 0.0) for c in EXPLICIT[name])


def today(r):
    return max(r["mq"])


SIMPLE = {
    "today": today,
    "whole": lambda r: r["mq"][0],
    "capped": lambda r: max(r["mq"][0], min(max(r["mq"]), r["mq"][0] + CAP)),
    "whole, both ways": lambda r: min(r["mq"][0], r.get("mqm", r["mq"][0])),
}


def group_of(label):
    base = label.split("-")[0]
    return "neutral (all)" if base in ("neutral", "drawings", "safe", "web") else None


def table(args):
    level, cuts, strata = "high", (0.05, 0.10, 0.20, 0.30, 0.50), "--strata" in args
    args = [a for a in args if a != "--strata"]
    if "--level" in args:
        i = args.index("--level")
        level = args[i + 1]
        del args[i:i + 2]
    if "--cuts" in args:
        i = args.index("--cuts")
        cuts = tuple(float(v) for v in args[i + 1].split(","))
        del args[i:i + 2]
    if len(args) != 1 or level not in LEVELS:
        sys.exit(__doc__)
    records = [json.loads(line) for line in open(args[0], encoding="utf-8") if line.strip()]
    concerning, urgent = LEVELS[level]
    groups = {}
    for r in records:
        pooled = group_of(r["label"])
        for g in {pooled, r["label"] if strata or pooled is None else None} - {None}:
            groups.setdefault(g, []).append(r)
    order = sorted(groups, key=lambda g: (g != "neutral (all)", not g.startswith(("neutral", "web")), g))
    head = "| " + " | ".join(f"{g} ({len(groups[g])})" for g in order) + " |\n|---|" + "---|" * len(order)
    print(f"{len(records)} images. Level {level}: concerning from {concerning:.2f}, urgent from {urgent:.2f}.")

    print("\nWithout a second opinion. Each cell: % reported / % urgent [95% range of % reported].\n")
    print("| Rule " + head)
    for name, rule in SIMPLE.items():
        cells = []
        for g in order:
            values = [rule(r) for r in groups[g]]
            reported, urgents, n = sum(v >= concerning for v in values), sum(v >= urgent for v in values), len(values)
            low, high = wilson(reported, n)
            cells.append(f"{100 * reported / n:.1f} / {100 * urgents / n:.1f} [{100 * low:.1f}-{100 * high:.1f}]")
        print(f"| {name} | " + " | ".join(cells) + " |")

    for name in [n for n in SECOND if all(n in r for r in records)]:
        for what, cut_off in (("reported", concerning), ("urgent", urgent)):
            print(f"\n{name}: \"today\", {what} only when {name} reaches the cut-off."
                  f" Each cell: % {what} (how many of today's {what} are kept).\n")
            print("| Cut-off " + head)
            for cut in cuts:
                cells = []
                for g in order:
                    now = [r for r in groups[g] if today(r) >= cut_off]
                    kept = sum(explicit(r, name) >= cut for r in now)
                    cells.append(f"{100 * kept / len(groups[g]):.1f} ({kept} of {len(now)})")
                print(f"| {cut:.2f} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[1] == "score":
        score(sys.argv[2:])
    elif len(sys.argv) > 2 and sys.argv[1] == "table":
        table(sys.argv[2:])
    else:
        sys.exit(__doc__)
