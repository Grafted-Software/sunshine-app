"""Private calibration for Sunshine for Windows' image scoring. Runs locally; nothing is uploaded.

Point it at a folder of labeled images, one subfolder per label, for example:

    my-eval/
      benign/       everyday photos that must NOT be reported (people, beach, sport, art, babies…)
      suggestive/   swimwear, lingerie, suggestive poses: reported on Medium and High, not on Low
      explicit/     nudity and sexual content: urgent on every level

Each image is treated as one photo region, the way the app sees a photo on screen: Marqo first, then Freepik when
Marqo or the skin check says so, combined exactly as `src/core/score.rs` does (the gates and weights are read from
that file). The same ONNX files and runtime as the app are used, and the same resampling, so the numbers carry over.

    pip install -r scripts/requirements-models.txt
    python scripts/export-models.py            # once, builds models/
    python scripts/eval-models.py my-eval/

It prints, per label, how Freepik's "low" (suggestive) class spreads and how many images each sensitivity level
(Low / Medium / High, each with its suggestive cut-offs) would report as digest or urgent, then suggests explicit
thresholds and suggestive cut-offs from the benign set's false-alarm rate.
"""

import argparse
import os
import re
import sys

import numpy as np
import onnxruntime as ort
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PRESETS = {"Low": (0.75, 0.95), "Medium": (0.60, 0.90), "High": (0.45, 0.80)}  # (digest, urgent), as on iOS
# Each level's suggestive (Freepik "low") cut-offs: SensitivityLevel::suggestive in src/core/score.rs (and iOS).
SUGGESTIVE = {"Low": None, "Medium": (0.20, 0.35), "High": (0.10, 0.25)}
EXTS = (".jpg", ".jpeg", ".png", ".webp", ".bmp", ".gif")


def rust_constants():
    """STAGE2_MARQO, STAGE2_SKIN, MARQO_ALONE_WEIGHT from src/core/score.rs."""
    text = open(os.path.join(ROOT, "src", "core", "score.rs"), encoding="utf-8").read()
    found = dict(re.findall(r"pub const (\w+): f32 = ([0-9.]+);", text))
    return {k: float(v) for k, v in found.items()}


def mip_down(a, size):
    """Halve with 2x2 averaging (GPU GenerateMips) while the long edge stays at least `size`, as region_level picks."""
    while max(a.shape[:2]) // 2 >= size and min(a.shape[:2]) >= 2:
        h, w = (a.shape[0] // 2) * 2, (a.shape[1] // 2) * 2
        a = a[:h, :w].reshape(h // 2, 2, w // 2, 2, 3).mean(axis=(1, 3))
    return a


def model_input(rgb, size, mean, std):
    """core::vision::model_input: squash to size x size, bilinear with edge clamping, normalize, NCHW."""
    def axis(n_in):
        s = np.clip((np.arange(size) + 0.5) * n_in / size - 0.5, 0, n_in - 1)
        i0 = np.floor(s).astype(int)
        return i0, np.minimum(i0 + 1, n_in - 1), (s - i0).astype(np.float32)

    y0, y1, fy = axis(rgb.shape[0])
    x0, x1, fx = axis(rgb.shape[1])
    fx, fy = fx[None, :, None], fy[:, None, None]
    top = rgb[y0][:, x0] * (1 - fx) + rgb[y0][:, x1] * fx
    bottom = rgb[y1][:, x0] * (1 - fx) + rgb[y1][:, x1] * fx
    out = ((top * (1 - fy) + bottom * fy) / 255.0 - np.array(mean, np.float32)) / np.array(std, np.float32)
    return out.transpose(2, 0, 1)[None].astype(np.float32)


def skin_fraction(rgb):
    """core::vision::skin_fraction (every 2nd pixel, YCbCr Chai & Ngan)."""
    p = rgb[::2, ::2].reshape(-1, 3).astype(np.float32)
    r, g, b = p[:, 0], p[:, 1], p[:, 2]
    cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
    cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
    return float(np.mean((cr >= 133) & (cr <= 173) & (cb >= 77) & (cb <= 127))) if len(p) else 0.0


class Scorer:
    def __init__(self):
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 1
        models = os.path.join(ROOT, "models")
        self.marqo = ort.InferenceSession(os.path.join(models, "marqo-nsfw-384.onnx"), opts)
        self.freepik = ort.InferenceSession(os.path.join(models, "freepik-nsfw-448-int8.onnx"), opts)
        self.c = rust_constants()

    def level_score(self, level, p, q):
        """core::score::Cuts::score at a preset: the explicit score, or the suggestive signal on the level's scale."""
        digest, urgent = PRESETS[level]
        alone = self.c["MARQO_ALONE_WEIGHT"] * p
        if q is None:
            return min(max(alone, 0.0), 1.0)
        # The closer look replaces Marqo when it ran (as stage 2 on iOS).
        explicit = float(q[2] + q[3])
        cuts, low, s = SUGGESTIVE[level], float(q[1]), 0.0
        if cuts and low >= cuts[0]:
            d, u = cuts
            s = digest + (low - d) / (u - d) * (urgent - digest) if low < u else min(1.0, urgent + (low - u) / (1 - u) * (1 - urgent))
        return min(max(explicit, s, 0.0), 1.0)

    def score(self, rgb):
        a = mip_down(rgb.astype(np.float32), 384)
        p = float(self.marqo.run(None, {"image": model_input(a, 384, [0.5] * 3, [0.5] * 3)})[0][0][0])
        # The app measures skin on the region in its ≤1024 px screen readback, so roughly this scale.
        skin = skin_fraction(mip_down(rgb.astype(np.float32), 256))
        q = None
        if p >= self.c["STAGE2_MARQO"] or skin >= self.c["STAGE2_SKIN"]:
            a = mip_down(rgb.astype(np.float32), 448)
            q = self.freepik.run(None, {"image": model_input(
                a, 448, [0.48145466, 0.4578275, 0.40821073], [0.26862954, 0.26130258, 0.27577711])})[0][0]
        return {level: self.level_score(level, p, q) for level in PRESETS}, p, skin, q


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder")
    ap.add_argument("--benign", default="benign", help="label of the images that must not be reported")
    ap.add_argument("--details", action="store_true", help="print every image's scores")
    args = ap.parse_args()

    scorer = Scorer()
    results, lows = {}, {}
    for label in sorted(os.listdir(args.folder)):
        d = os.path.join(args.folder, label)
        if not os.path.isdir(d):
            continue
        for name in sorted(os.listdir(d)):
            if not name.lower().endswith(EXTS):
                continue
            try:
                rgb = np.asarray(Image.open(os.path.join(d, name)).convert("RGB"))
            except OSError:
                continue
            s, p, skin, q = scorer.score(rgb)
            results.setdefault(label, []).append(s)
            lows.setdefault(label, []).append(0.0 if q is None else float(q[1]))
            if args.details:
                stage2 = "-" if q is None else "low %.2f med+ %.2f high %.2f" % (q[1], q[2:].sum(), q[3])
                levels = " ".join(f"{k[0]}{v:4.2f}" for k, v in s.items())
                print(f"{label:12} {levels}  marqo {p:4.2f} skin {skin:4.2f}  {stage2}  {name}")
    if not results:
        sys.exit("No images found: expected one subfolder per label.")

    # Each level reports at its own score (Medium and High add the suggestive signal).
    print(f"\n{'label':12} {'n':>5} {'low med':>8} {'p90':>6} {'max':>6}   " + "   ".join(f"{k} dig/urg" for k in PRESETS))
    for label, scores in results.items():
        cells = []
        for level, (digest, urgent) in PRESETS.items():
            a = np.array([s[level] for s in scores])
            cells.append(f"{np.mean(a >= digest):6.0%}/{np.mean(a >= urgent):<4.0%}")
        low = np.array(lows[label])
        print(f"{label:12} {len(scores):5} {np.median(low):8.2f} {np.percentile(low, 90):6.2f} {low.max():6.2f}   "
              + "  ".join(cells))

    benign = results.get(args.benign, [])
    if len(benign) >= 20:
        # One false alarm per 100 / 1000 benign photos on screen.
        explicit = np.array([s["Low"] for s in benign])
        low = np.array(lows[args.benign])
        print(f"\nFrom '{args.benign}' ({len(benign)} images): explicit digest threshold for ~1% false alarms "
              f"{np.percentile(explicit, 99):.2f}, urgent for ~0.1% {np.percentile(explicit, 99.9):.2f}; "
              f"suggestive (Freepik low) digest cut-off for ~1% {np.percentile(low, 99):.2f}, "
              f"urgent for ~0.1% {np.percentile(low, 99.9):.2f}.")
    else:
        print(f"\nAdd at least 20 images under '{args.benign}/' for threshold suggestions.")


if __name__ == "__main__":
    main()
