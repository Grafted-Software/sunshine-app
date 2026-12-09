# Windows suggestive head: Implementation Plan

> Steps use checkbox (`- [ ]`) syntax for tracking. Agent work happens in the cloud session; the GPU work runs on the user's PC.

> **Status (Oct 25):** round 1 is trained (swimwear average precision 0.84) and measured on the full blind eval, gated tier included (unchanged by it). The head is now called the **soulair-vision add-on**, and it has its own cut-offs, 0.60 / 0.80 (Task 5's `stage1.headCuts`, built as `levels.<level>.soulairVisionDigest/Urgent`). With them it meets Task 6's targets the eval covers; ROADMAP item 9 has the numbers. Beach and pool scenes are an accepted gap. The model is live in R2's `win-marqo` slot (Oct 25). Next: check beta.7 on the PC (the on-device test checklist 13i), then Task 8. Handoff: `2026-10-25-suggestive-head-handoff.md`.

**Goal:** Give Windows its own suggestive signal (swimwear, underwear, revealing clothes), as iOS has Vision's `swimsuit` label. Measure it with the blind evaluation, and ship it without adding inference to the scan.

**Why:** The Oct 25 blind evaluation shows the gap (Freepik, Medium, page and thumb layouts combined):

| | iOS (Freepik + Vision) | iOS (Freepik alone) | Windows (Freepik) |
|---|---|---|---|
| Swimwear flagged | 65% | 40% | 37% |
| Lingerie flagged | 45% | 35% | 27% |

About 25 points of iOS's lead on swimwear is Vision's label (ROADMAP "Windows has no swimwear label"). Windows also only sees a suggestive signal when the gates send a photo to Freepik, which they did for about half of the swimwear photos.

**Architecture:**
- **What it is.** A small trained layer (the "head") on the 192-number features of Marqo ViT-Tiny. Marqo is the Windows stage 1 model, already run on every photo region (about 87 ms on one CPU thread).
- **One model file.** The head is baked into Marqo's ONNX file as a second output, so the scan runs one model, as it does now. That adds no inference and roughly no CPU, and the suggestive signal no longer depends on the closer-look gates.
- **Explicit content stays with Freepik.**
- **Training data.** Trained only on Open Images (no explicit content), on the user's RTX 5080.

**Tech stack:** Python 3.12 (numpy 2.5 needs it; made with uv) with PyTorch (CUDA 12.8 build: the RTX 5080 is Blackwell, `sm_120`, so it needs torch 2.7 or later), timm, polars, onnx and onnxruntime; Rust for the agent; the existing blind eval.

## Global constraints
- **No explicit content anywhere in training.** The data is Open Images photos of people, clothing and everyday scenes. Explicit content is only ever seen by the blind eval, as numbers.
- **The training photos are suggestive.** They include swimwear and underwear photos of adults, and they're stored on the PC for training (Task 2). Scripts print counts and metrics only; no one needs to open an image. User decision (Task 0): keep them in the hidden folder the scripts make, and delete them after training if wanted.
- **Minors.** Every image with a positive Girl, Boy, Baby, Toddler, Child or Adolescent label is excluded, as are images labelled Nipple. Labels aren't perfect; see Risks.
- **Evaluation stays honest.** Every image ID in `windows/scripts/eval-sets/openimages-seed1.tsv` is excluded from training and validation, so the blind eval measures images the head has never seen.
- **The app's preprocessing.** Crops reach Marqo the way the scan makes them: squashed to 384 × 384, bilinear, read from a mip level 1–2× the model size, normalized as `Kind::Marqo` does. A parity test (Task 3) pins Python's preprocessing to Rust's `model_input`, like `vision::tests::matches_eval_harness`.
- **Parity rule (CLAUDE.md).** iOS gets a decision in Task 8, carried over or recorded as a gap in ROADMAP.
- **Rollback without a build.** A server tuning field turns the head's signal off.

## What the head outputs
Three independent probabilities (sigmoid, multi-label: one photo can be swimwear and revealing):
- `swimwear`: Swimwear, Bikini, One-piece swimsuit.
- `underwear`: Brassiere, Lingerie, Undergarment, Underpants, Briefs, Nightwear, Thong.
- `revealing`: Barechested, Crop top, Miniskirt, Leotard, Bodysuit.

How the levels use them matches what `evalset::Class::wanted` expects:
- Medium's suggestive signal: `max(freepik.low, swimwear, underwear)`.
- High's: also `revealing`.
- Low: none, as now.

Each signal still goes through the level's suggestive cut-offs (Medium 0.20 / 0.35, High 0.10 / 0.25). Task 6 calibrates the head's own cut-offs if its scale differs.

---

### Task 0: Decisions before any download (user)
- [ ] OK to keep about 15 GB of Open Images photos (people, swimwear, underwear; adults by label) on the PC during training, in the hidden folder? Delete after Task 4, or keep for a later fine-tune (Task 7)?
- [ ] Which drive has about 25 GB free (labels 5 GB, images about 15 GB, features and checkpoints under 1 GB)?

### Task 1: Python environment on the PC
**Files:** `windows/scripts/train-suggestive/requirements.txt`, `windows/scripts/train-suggestive/README.md`
- [ ] Pin torch 2.7+ with CUDA 12.8 (`--index-url https://download.pytorch.org/whl/cu128`), torchvision, timm (the revision `export-models.py` uses), polars, onnx, onnxruntime, pillow, numpy.
- [ ] `check-gpu.py`: prints the GPU name, CUDA version and one timed ViT-Tiny forward pass. Expect thousands of 384 px images a second.
- [ ] Done when: it runs on the 5080 and reports `sm_120`.

### Task 2: Pick and fetch the training set
**Files:** `windows/scripts/train-suggestive/pick.py`, `fetch.py`, `spec.json`
- [ ] **`pick.py`** reads Open Images V7 human-verified labels (train, validation, test) and the train bounding boxes (`oidv6-train-annotations-bbox.csv`, 2.3 GB), with polars on 32 GB RAM.
- [ ] **Positives:**
  - A verified-positive label for one of the three groups.
  - For the labels that have boxes (Swimwear, Brassiere, Miniskirt), the largest box must cover at least 8% of the image and not be a drawing (`IsDepiction` = 0). That drops product shots and distant figures, the label noise the eval showed.
  - Bikini, Lingerie, Bare-chested and the rest have no boxes, so they're label-only.
- [ ] **Negatives (neutral):**
  - People, sport, beach, pool, food, skin close-ups (arms, legs, hands), drawings, screens, as the eval's strata.
  - Hard negatives: images where Swimwear, Brassiere and Underwear are **verified absent** (Confidence 0), with Beach, Swimming pool, Physical fitness, Dress or Shorts present. These teach the head that a beach or bare arms isn't swimwear.
- [ ] **Exclusions:** minors and Nipple labels, and every image ID in the eval list.
- [ ] **Targets:** about 8,000 swimwear, 6,000 underwear, 5,000 revealing and 30,000 neutral (a third of them hard negatives). Split 90 / 10 into train and validation by image ID, with a fixed seed.
  - **Measured Oct 25:** Open Images doesn't have that many. Across train, validation and test there are about 1,900 swimwear, 1,600 underwear and 1,800 revealing candidates without a child label. Only about 800 per class are in its public copy, the box-annotated subset; most other train images answer 404.
  - So the positive targets take nearly all of them, and neutral strata stay at 2,000–8,000 each.
  - That's enough for a head on Marqo's features, but not for training a whole model. Growing the positive set (for the later Soulair model): label more photos automatically with a strong image-text model run over the about 680,000 downloadable photos of people.
- [ ] **`fetch.py`** downloads from Open Images' public copy (`open-images-dataset.s3.amazonaws.com/<split>/<id>.jpg`, the box-annotated subset) with 16 parallel connections into the hidden folder. A 404 moves on to the next candidate, as `verify-list.py` does. It prints counts only.
- [ ] Done when: the counts per class and split are printed, and no eval ID is in either split (asserted).
- **PC time:** labels about 5 minutes, images about 30–60 minutes (about 50,000 images, roughly 15 GB).

### Task 3: Features, with the app's preprocessing
**Files:** `windows/scripts/train-suggestive/features.py`, `windows/src/core/vision.rs` (a parity test)
- [ ] Load Marqo from the same pinned revision as `export-models.py` and take its pooled features (192 numbers) for each image.
- [ ] Augment so training looks like a screen. Each image is used several times:
  - as a whole photo;
  - with a random crop of 70–100%;
  - downscaled to 120–360 px and back up (thumbnails);
  - re-saved as JPEG at quality 50–90;
  - with small brightness changes.
  - Then it's squashed to 384 × 384 with the app's sampling.
- [ ] **Parity test:** the same 3 test images through Python's preprocessing and Rust's `model_input` must match within 1/255, and Marqo's NSFW output must match the shipped ONNX file within 1e-4.
- [ ] Save the features (float16) and labels to one file. About 50,000 × 4 augmentations × 192 numbers is about 80 MB.
- [ ] Done when: the parity test passes on both sides.
- **PC time:** minutes on the 5080 (JPEG decoding is the limit).

### Task 4: Train the head
**Files:** `windows/scripts/train-suggestive/train.py`
- [ ] A linear layer, 192 → 3 sigmoid outputs, with class weights for the imbalance and weight decay, for 50 epochs. A small two-layer version (192 → 64 → 3) as the alternative. Both take seconds.
- [ ] Report on validation, numbers only:
  - each output's precision and recall at 0.35, 0.5 and 0.65;
  - the neutral false-positive rate per stratum (especially beach, sport and skin);
  - a calibration table.
- [ ] **Target on validation:** neutral flagged at most 1% at the chosen cut-offs; swimwear recall at least 80%, underwear at least 70%, revealing at least 50%.
- [ ] Done when: one head meets the targets, or the numbers say Task 7 (fine-tuning) is needed.

### Task 5: Export Marqo with the head
**Files:** `windows/scripts/export-models.py`, `windows/src/win/models.rs`, `windows/src/win/scan.rs`, `windows/src/core/score.rs`, `windows/src/core/evalset.rs`, `windows/ui/app.js`
- [ ] **Export:** one ONNX file. Output 0 is unchanged (`[P(nsfw), P(sfw)]`), so older agents keep working. Output 1 is the head's `[swimwear, underwear, revealing]`. Checked against PyTorch before it's written.
- [ ] **New model version:** the export makes a new version for slot `win-marqo` (server README "Windows models"). The installer's copy stays the old one, so the agent treats a missing output 1 as "no suggestive signal".
- [ ] **`Model`:** returns both outputs. The scan keeps the head's three values per region.
- [ ] **`Cuts::score`:** Medium's signal is `max(freepik.low, swimwear, underwear)`, and High's adds `revealing`, through the level's suggestive cut-offs, as on iOS. The scan uses it even when no closer look runs.
- [ ] **Log and Developer page:** the flag line gains `head=s/u/r`, and Developer → Now shows it.
- [ ] **Tuning** (`tuning-windows.json`, server README table):
  - `stage1.suggestiveHead`: true (default) or false, to switch it off without a build.
  - `stage1.headCuts`, only if Task 6 finds the head needs its own cut-offs.
- [ ] **Blind eval:** `Record` gains `head: Option<[f32; 3]>`, and `summarize` scores with it.
- [ ] **Tests:** scoring with and without the head; a missing output 1; the tuning switch; old records still read (no `head` field).
- [ ] Done when: `cargo test`, clippy for both targets and fmt are clean.

### Task 6: Measure with the blind eval and decide
- [ ] Rerun `blind-eval.ps1` (50 per class, with UnsafeBench) on the new Marqo.
- [ ] **Acceptance:** compare against the Oct 25 run (Windows Freepik, page and thumb):

| | Now | Target |
|---|---|---|
| Neutral flagged, High | 1% | ≤ 2% |
| Neutral flagged, Medium | 0% | ≤ 1% |
| Swimwear flagged, Medium | 37% | ≥ 65% |
| Lingerie flagged, Medium | 27% | ≥ 55% |
| Revealing flagged, High | 32% | ≥ 50% |
| Low | unchanged | unchanged (suggestive never counts on Low) |
| Sexual (UnsafeBench) | 66% Medium | not lower |
| CPU (`stats` line) | — | unchanged ±5% |

- [ ] If neutral beach or skin photos rise past the target, raise the head's cut-offs (`stage1.headCuts`) and rerun, without retraining.
- [ ] Upload the model to `win-marqo` and update `tuning-windows.json`. Docs: CHANGELOG, LEARNINGS, ROADMAP (close "Windows has no swimwear label"), windows/README parity table.

### Task 7 (only if Task 4 or 6 misses): fine-tune Marqo's last blocks
- [ ] Unfreeze Marqo's last 2 of 12 blocks and train them with the head on the images, with the same augmentation. Keep the NSFW output's behaviour: also train on Marqo's own NSFW outputs for the same images, so stage 1 doesn't drift.
- [ ] Recheck stage 1 on the blind eval: neutral and sexual rows must not get worse.
- **PC time:** about 10–20 minutes on the 5080.

### Task 8: iOS decision (parity)
- [x] **Set up (Oct 25):** `scripts/export-soulair-vision-coreml.py` converts Marqo with the add-on on Codemagic (from the weights in R2, `train/soulair-vision-head-0924ae17f4.safetensors`), checked against the Windows model. `BlindEval/` records its outputs on the frame and big tiles, and `scripts/blind-eval-ios-compare.py` scores iOS as today, with it instead of Vision's label, and with both. the on-device test checklist 13j starts the run.
- [x] **Measured (Oct 25, Codemagic, 30 photos a class, Freepik, both layouts, 660 records):** % flagged, as iOS is today / with the add-on instead of Vision's label / with both.

| | Medium | High |
|---|---|---|
| Neutral (360 layouts) | 0 / 0 / 0 | 0 / 0 / 0 |
| Swimwear | 75 / 67 / 80 | 80 / 68 / 83 |
| Underwear | 38 / 58 / 63 | 55 / 65 / 73 |
| Revealing | 37 / 40 / 40 | 48 / 58 / 60 |
| Gated explicit set | 85 / 85 / 85 | 88 / 90 / 90 |
| Gated borderline set | 12 / 10 / 12 | 18 / 20 / 23 |

  Vision's label beats the add-on on swimwear; the add-on beats it on underwear and revealing; both together are best on every class, with no neutral photo flagged. Low is unchanged.
- [x] Decided (Oct 25): ship the add-on on iOS beside Vision's label. Plan: `2026-10-25-ios-soulair-vision.md`.
- [ ] If it beats Vision: plan shipping it as an iOS model slot.
- [ ] If it doesn't: record in ROADMAP that both clients have a suggestive signal from different models, with the measured numbers.

---

## Timeline
| Step | Who | Time |
|---|---|---|
| Tasks 1–3 scripts | agent | about 1 day |
| Tasks 1–3 runs | user's PC | about 1–1.5 hours, mostly downloading |
| Task 4 | agent, run on the PC | minutes to run, half a day to read and iterate |
| Task 5 | agent | 1–2 days |
| Task 6 | user's PC, then agent | 15–30 minutes of eval, half a day |
| Task 7 | if needed | half a day, 20 minutes of GPU |
| Task 8 | agent and Codemagic | 1 day |

Most of the time is engineering, not training: the 5080 makes training itself minutes. The PC is only busy for downloads (network, not CPU) and the eval.

## Risks
- **Label noise.** "Swimwear" includes product shots and distant figures. The box-size filter handles the boxed labels; the rest relies on volume. The eval's noise is the same, so a number that looks low may be a labelling limit.
- **Beaches and gyms.** A head that learns "beach" instead of "swimwear" would flag holiday photos. The hard negatives target exactly this, and the eval's neutral-sport stratum measures it.
- **Children in swimwear.** Training excludes every child label, but unlabelled children exist. Like Vision's label on iOS today, the head may flag family beach photos on Medium and High. That's a product question, raised here before shipping; we won't build a test set of children for it.
- **Bias.** Open Images is Flickr and skews toward some groups. The blind eval can't break results down by skin tone. The skin stratum is the nearest check.
- **Licences.** Marqo is Apache-2.0. Open Images annotations are CC BY 4.0, and the images are listed as CC BY 2.0. Training on them is fine. The images aren't redistributed, and the model doesn't contain them.
- **Stage 1 drift (Task 7 only).** Fine-tuning Marqo could change its NSFW score. It's trained to keep its old outputs, and checked with the eval.
