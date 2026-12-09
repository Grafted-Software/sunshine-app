# Suggestive head: handoff for a local session (Oct 25)

For a Claude Code session on the user's Windows PC (i9-12900K, 32 GB, RTX 5080), which can run the training, the
evals and the Windows app itself. Read the plan first: `2026-10-25-windows-suggestive-head.md`. This note says where
the work stands and what's next.

## Ground rules (keep these)
- **The user never handles explicit content, and neither does Claude.**
  - The eval fetches UnsafeBench's images into memory only. The training photos (Open Images: people, swimwear, underwear; no explicit content) sit in a hidden folder.
  - **Never open, read or display an image file**: no Read on a `.jpg`/`.png`/`.webp`, no image viewers, no thumbnails. Work only with scripts, logs and the numbers files (`.jsonl`, `.npz`, `.json`, `.tsv`).
  - A permission rule can enforce this. The user may add a Claude Code deny rule for reading `%LOCALAPPDATA%\Soulair\train\images\**` and image files (`*.jpg`, `*.jpeg`, `*.png`, `*.webp`).
- Commit by explicit path. Scratch work goes in `.superpowers/sdd/`. No model identifiers in commits.
- Open a PR or merge only when the user asks.
- CLAUDE.md's rules apply, the parity rule especially: a detection change on Windows goes to iOS too, or is recorded as a gap in ROADMAP.

## Branches
| Repo | Branch | State |
|---|---|---|
| app | `claude/soulair-model` | **Current work**, Windows beta.7. Includes everything from `claude/windows-blind-eval` (blind eval, iOS 1.6.5 and Windows beta.6 tuning, the smooth-photo finder). Not merged. |
| app | `claude/windows-blind-eval` | Superseded by the branch above. Not merged. |
| app | `claude/windows-staging-leak` | Windows beta.5, the D3D staging memory-leak fix. **Not merged and not in beta.6 or beta.7**: the user hasn't said whether to merge it. |
| server | `claude/blind-eval-tuning` | Tuning examples with the new defaults, and the `stage1.suggestiveHead` field. Not merged. |

**Live in R2 (`soulair-models`):** `config/tuning-ios.json`, `tuning.json` and `tuning-windows.json`, version `2026-10-25.2`: iOS suggestive weight 0; suggestive cut-offs Medium 0.20 / 0.35 and High 0.10 / 0.25 on both clients. The `win-marqo` slot holds Marqo with the soulair-vision add-on since Oct 25 (`marqo-soulair-384-dc32fdc8b9.onnx`).

## How to run things (from `windows\`)
- **Check Hugging Face first** (seconds): `powershell -File scripts\check-hf.ps1 -HfToken <token>`. The last eval failed here; the cause isn't known yet, so run this before anything else.
- **Training, end to end:** `powershell -File scripts\train-soulair.ps1 -HfToken <token>`.
  - It skips steps that are done; `-Fresh` redoes them.
  - The log goes to `%LOCALAPPDATA%\Soulair\train\train-soulair-<time>.log`.
- **Eval of the round-1 model** (minutes on the GPU):
  `powershell -File scripts\blind-eval.ps1 -List scripts\eval-sets\openimages-seed1.tsv -HfToken <token> -Gpu -Marqo models\marqo-soulair-384.onnx`
  - The tables are saved as `eval\*-summary.md`.
  - `target\release\examples\eval_summary.exe <jsonl> --no-head` gives the same results without the head.
- **Cross-validate head setups** (numbers only, GPU):
  `scripts\train-suggestive\.venv\Scripts\python scripts\train-suggestive\cv.py` (`--setups name:hidden:hard-weight,...`).
- Data and the venv: `%LOCALAPPDATA%\Soulair\train` (features, head, report, picks); `scripts\train-suggestive\.venv` (Python 3.12, made with uv).

## Round 1 (Oct 25)
Data: 19,486 photos (about 800 to 1,000 per suggestive class, nearly all Open Images has downloadable), 4 looks per training photo. Head: the two-layer one (192 → 64 → 3). Exported as `models\marqo-soulair-384.onnx` (22.5 MB, sha256 `dc32fdc8b9…`, version `dc32fdc8b9`). Output 0 matches the shipped Marqo within 1.2e-07.

Validation (1,932 photos, page and thumbnail layouts):

| Medium signal cut | Neutral flagged | People | Beach/pool, swimwear absent | Swimwear caught | Underwear caught |
|---|---|---|---|---|---|
| 0.35 | 0.49% | 0.8% | 31.5% | 83% | 76% |
| 0.50 | 0.30% | 0.4% | 21.8% | 78% | 71% |
| 0.70 | 0.09% | 0.2% | 8.9% | 70% | 68% |

| High signal cut | Neutral flagged | People | Beach/pool | Swimwear | Underwear | Revealing |
|---|---|---|---|---|---|---|
| 0.50 | 0.91% | 2.0% | 25.0% | 79% | 76% | 64% |
| 0.70 | 0.43% | 1.0% | 10.5% | 70% | 72% | 43% |

For comparison, Windows Freepik flagged 37% of swimwear and 27% of lingerie on Medium in the Oct 25 blind eval.

What it shows:
- **The head works** (average precision: swimwear 0.84, underwear 0.70, revealing 0.70).
- **Its scale isn't Freepik's.** At the app's current suggestive cut-offs (0.20 / 0.35 Medium, 0.10 / 0.25 High), High would flag about 9% of photos of people. It needs its own cut-offs: about 0.50 for review and 0.70 for urgent.
- **Beach and pool scenes are the weak spot.** The swimwear output fires on about 19% of them at 0.50, though Open Images confirms there's no swimwear. Training had only 547 such photos against a target of 8,000.

## Done in the local session (Oct 25)
- **Renamed:** the head is the **soulair-vision add-on** in everything a person reads (Developer page, logs, docs, tuning fields). Code identifiers and result files still say `head`.
- **Step 1, eval of round 1:** done, gated tier included, after Hugging Face's dataset viewer failed on its side for hours (LEARNINGS); `check-hf.ps1` and `blind-eval.ps1` now retry through it. The gated explicit set doesn't move with the add-on (Medium 80% → 81%). Results: `windows\eval\openimages-seed1+unsafebench-sexual-lexica-20261025-105218*`.
- **Step 2, beach scenes:** the user accepted them as a known gap (ROADMAP item 9), so no retrain is needed before shipping.
- **Step 3, its own cut-offs:** built as `levels.medium|high.soulairVisionDigest/Urgent`, 0.60 / 0.80 by default. `stage1.soulairVision` is the switch (`suggestiveHead` still reads). `eval_summary --vision-cuts` tries other pairs. With 0.60 / 0.80 it meets the plan's targets: Medium swimwear 68%, underwear 55%; High revealing 65%; neutral 0.3% Medium and 1.7% High, none urgent.
- **Step 4, ship:** done. R2's `win-marqo` slot serves `marqo-soulair-384-dc32fdc8b9.onnx` (read back identical), and `models/manifest.json` reads back as uploaded. The previous entry, `marqo-nsfw-384-1b0f54e418.onnx`, is still in R2 for a rollback. The live tuning needs no change: the built-in cut-offs are the chosen ones.
- PRs: an earlier pull request and an earlier pull request.
- Left: steps 5 to 7 below.

## Next, in order (as written before the local session)
1. **Eval round 1.** Run `check-hf.ps1` until it passes, then the eval command above. Compare with and without the head (`--no-head`), and against the Oct 25 Freepik-only run. The plan's acceptance table (Task 6) sets the targets.
2. **Fix beach scenes.** Run `cv.py`; its default setups weight the beach and pool hard negatives 5 to 10 times and try bigger heads. Then go further:
   - More hard negatives: beach, pool, swim, gym, dress and shorts scenes with no suggestive label. They're noisier, because Open Images labels are sparse. Pick them in `pick.py`, perhaps as a second "soft" bucket.
   - Weight them in `train.py` (it has no weights today; add a `--hard-weight` like `cv.py`'s).
3. **The head's own cut-offs** (plan Task 5, `stage1.headCuts`, not built):
   - Per level: Medium, review about 0.50, urgent about 0.70; High the same, or a little lower.
   - The head's signal goes through those instead of the Freepik-scale suggestive cut-offs, in `Cuts::score_with` (`windows/src/core/score.rs`).
   - The server README field and `tuning-windows.example.json` need the new field.
   - Choose the values from the eval (step 1), keeping neutral at or below 1% on High and 0.5% on Medium.
4. **Ship.** Upload `marqo-soulair-384-<version>.onnx` to R2 `soulair-models/models/`, then point the `win-marqo` slot in `models/manifest.json` at it (`export.py` prints the entry). Read both back. The R2 S3 API needs a token with object write (server LEARNINGS).
   - Set `stage1.headCuts` in `tuning-windows.json`.
   - Agents on beta.7 or later pick the model up on their next model check; older ones ignore the head.
5. **Build and check Windows beta.7 on the PC.** Developer → Detection pipeline shows the Suggestive head toggle; flag lines show `head=s/u/r`; the `pipeline` line shows `head=1`.
6. **iOS (plan Task 8).** Export Marqo with the head to Core ML, compare it with Vision's swimsuit label in `BlindEval/` (Codemagic), then decide. The longer-term aim is one Soulair model on every client.
7. **More training data** (for the full Soulair model): Open Images has only about 800 to 1,000 downloadable photos per suggestive class. A strong image-text model could label more, run over the about 680,000 downloadable photos of people.

## Gotchas found on the way (also in `docs/LEARNINGS.md`)
- **Python 3.12, not 3.11** (numpy 2.5.2). uv needs `--index-strategy unsafe-best-match` with PyTorch's extra index.
- **PowerShell:** a function named like a program shadows it (`Py` vs `py`). `Start-Process -PassThru` can report a null exit code.
- **Open Images:** the public copy holds the box-annotated train images and all of validation and test; other train images answer 404.
- **Class weights skew the scale.** Weighting rare classes up pushed every output up, so `train.py` doesn't weight classes. Hard-negative weighting changes the scale too, so re-read the cut-offs after it.
- **Step 5 looks like CPU work:** JPEG decoding and resizing dominate, and Marqo is tiny on the GPU. Task Manager shows CUDA only under the "Cuda" or "Compute" graph.
