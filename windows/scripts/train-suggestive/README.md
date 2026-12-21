# Training the soulair-vision add-on (Windows PC with an NVIDIA GPU)

The plan is in `docs/superpowers/plans/2026-10-25-windows-suggestive-head.md`. These scripts teach Marqo, the
Windows stage 1 model, three more outputs: swimwear, underwear and revealing clothes. That trained head is the
soulair-vision add-on (the scripts and files still call it the head: `head.pt`, `head-report.json`). They train on Open Images photos
(people, clothing, everyday scenes; no explicit content). Images with a child or nudity label are left out, and so
are the blind eval's images. The scripts print counts and metrics only; nobody needs to open an image.

Everything goes in `%LOCALAPPDATA%\Soulair\train` (set `SOULAIR_TRAIN_DIR` to use another drive): about 5 GB of
label files, about 10 GB of photos in a hidden `images` folder, and small feature and head files.

## One command
From the `windows` folder:
```
powershell -File scripts\train-soulair.ps1 -HfToken <token>
```
It runs every step below, then the blind eval of the new model on the GPU, with and without the head. It shows each step as it starts and how long it took. Re-running it skips what's done (`-Fresh` redoes everything; `-SkipEval` stops after the export; `-DataDir D:\soulair-train` puts the data on another drive). The first run takes about 1 to 1.5 hours, mostly downloading. The steps can also run one by one:

## Once
1. A current NVIDIA driver, and [uv](https://docs.astral.sh/uv/) (it fetches Python 3.12 itself) or Python 3.12 from python.org. The pinned numpy needs Python 3.12 or later.
2. In this folder:
   ```
   uv venv --python 3.12 .venv
   uv pip install --python .venv\Scripts\python.exe --index-strategy unsafe-best-match -r requirements.txt
   .venv\Scripts\python check-gpu.py
   ```
   `check-gpu.py` should name the GPU (an RTX 5080 is `sm_120`) and run ViT-Tiny at thousands of images a second.

## Each training run
| Step | Command | Time on an RTX 5080 PC |
|---|---|---|
| Pick | `.venv\Scripts\python pick.py` | a few minutes (downloads the label files once) |
| Fetch | `.venv\Scripts\python fetch.py` | 10–30 minutes, depending on the connection |
| Features | `.venv\Scripts\python features.py` | a few minutes |
| Train | `.venv\Scripts\python train.py` | seconds |
| Export | `.venv\Scripts\python export.py` | under a minute |

- **Pick** chooses candidates. Each class takes nearly every usable photo Open Images has, about 800 to 1,000 per class.
- **Fetch** downloads them, replacing any that are missing.
- **Features** runs Marqo on the GPU over every photo several times, each time with the photo altered like screen content. Its preprocessing is checked against the app's first.
- **Train** prints how the head does on photos it didn't train on, at the app's cut-offs.
- **Export** writes `..\..\models\marqo-soulair-384.onnx`, Marqo with the head as a second output. The first output still matches the shipped Marqo.

**Round 2 (Nov 6).** Real use flagged men in swim shorts and cooking reels, and the Pixabay eval sets showed both. So
`pick.py` now treats a man in swimwear, bare-chested or in board shorts, with no woman in the photo, as neutral (bucket
`menswim`), adds a `cooking` bucket (meat, dough, kitchens, chefs, baking, grilling), and `train.py` weights those and
the beach and pool look-alikes 3 times (`--neg-weight`). The labels say who's in a photo, not who wears what, so a
few mixed photos are mislabelled. The previous model is kept as `models\marqo-soulair-384.previous.onnx`.

**Round 3 (Dec 12).** A giant Ganesha statue on X, bare-chested with cloth at the waist, was reported as swimwear
(the add-on's swimwear output 0.65 on Medium). `pick.py` now adds an `art` bucket (sculpture, statues, carvings,
paintings, murals, temples, shrines, religion) where Open Images' Barechested label doesn't count, and `train.py`
weights it 3 times. An art image with a swimwear, underwear or other revealing label still counts as positive. The
shipped round 3 head was trained with `train.py --neg-weight art=3` (the other look-alikes at 1, as round 2 was
trained, whatever the default says): weighting them all 3 times cost 6 to 9 points of real swimwear and lingerie in
the blind eval. It is `marqo-soulair-384-82f2915c51.onnx` on Windows and Android and `SoulairVision-c1baedd926` on iOS
and Mac (head weights `train/soulair-vision-head-c1baedd926.safetensors` in R2).

**Candidates for the eval program (Dec 18).** `train.py --out <folder>` writes a candidate's `head.pt` and
`head-report.json` there instead of the data folder, and `export.py --head <folder>\head.pt --out <file>` exports it,
so several candidates can sit side by side without replacing the current model. `train.py --mine 3` mines hard
negatives from the training photos: after a first fit, every neutral look the head still scores at 0.35 or more
(`--mine-cut`) counts 3 times more, and the head is fitted again. The private eval repo's `retrain-pc.ps1` trains,
exports and scores candidates this way against its baseline.

**Feature cache (Dec 18).** `export.py --features-only --out <file>` exports Marqo's backbone up to the pooled
192 features the add-on head reads. `blind-eval.ps1 -FeaturesModel <file> -AlwaysLook` (or `blind_eval --always-look
--features-model <file> --features <out.ndjson>`) scores every region with the closer look and saves those features
next to the results. `rescore.py --results <jsonl> --features <ndjson> --head <head.pt> --out <jsonl>` then swaps in a
new head's scores in seconds, and `--check <real.jsonl>` first compares it with a real run of that head on a sample.
Only numbers are cached, never images.

**iOS crops (Dec 18).** iOS hands the add-on the frame's square tiles (`Detector.tileRects`), and its false alarms came
from those zoomed crops, which the Windows-style looks don't show. `features.py --tiles 2 --out features-tiles.npz`
adds two looks a training image as iOS would crop it (the image across a 1170 x 2532 phone screen, then one of iOS's
tiles that is at least half picture) and two validation looks (`tile-wide`, `tile-fine`); `train.py --features
features-tiles.npz` trains on them, and `head-report.json`'s `by_layout` splits the validation results by look.
`blind_eval --variants page,thumb,phone` scores the eval the same way (`evalset::Layout::IosTiles`).

`cv.py` compares head setups by cross-validation over all the photos, on the features alone (minutes on the GPU).

**Other backbones (Dec 18, an experiment).** `backbones.py` wraps other image models to take Marqo's input and return
their pooled features: `siglip2-b16` (SigLIP 2 ViT-B/16 at 384, Apache-2.0), `dinov2-s14` (DINOv2 ViT-S/14 with
registers at 224, Apache-2.0), `dinov3-s16` and `dinov3-b16` (DINOv3 ViT-S/16 and ViT-B/16 at 256, Meta's DINOv3
License), `freepik` (the closer look's EVA02-Base, MIT) and `embeddinggemma2` (Google's EmbeddingGemma 2 image
embedding through sentence-transformers, Apache-2.0; training features only, it doesn't export to ONNX). `features.py --backbone <name> --out
<file>` makes their features from the same looks; `cv.py` and `train.py` take `--features <file>` and size the head
from it (`head.pt` records the backbone); `export.py --features-only --backbone a,b,c` exports them side by side for
the eval's feature cache, with a `.json` giving each one's columns, and `rescore.py --columns START:END` reads one.
`features.py --limit N` takes a seeded random sample of N picked images, the same for every backbone, for a quick
smoke test.
Nothing ships from this: a head on another backbone doesn't export as the add-on.

**EmbeddingGemma 2 outside the stack (Dec 19).** It can't run in the apps yet, so it's compared with them on the
same pictures from Python. `gemma-check.py` is a quick check (minutes) that the model really sees pictures, on six
synthetic ones: distinct embeddings, the in-memory form equal to the model card's file form, zero-shot descriptions
matching, and Marqo's 384 input giving the same embedding. Its embeddings are of unit length, so `backbones.py`
scales them by sqrt(768) for the head's training (they barely trained at their native scale). `score-lists.py` scores
blind_eval's lists with it (each picture whole, fetched into memory and hashed as blind_eval does) with a trained head
and/or zero-shot descriptions (`--prompts`), keeping the pictures a stack run scored (`--want` its tiers), for a
side-by-side comparison. `--variants bf16,w8,w4,t140` (`quant.py`) scores each picture
with smaller versions of the model too (8-, 6- or 4-bit weights, fewer picture tokens), to see whether it holds up at a
size a phone can carry; `--embeddings` keeps each picture's embedding so prompt changes replay without the pictures.

Send the agent the output of `train.py`. Instead of the model file, you can send `head.pt` from the data folder: a few kilobytes of numbers. The agent can export from it and upload to the server's `win-marqo` slot.

A stopped `fetch.py` carries on where it left off. Deleting the `images` folder after training is fine; only a later fine-tune needs the photos again.
