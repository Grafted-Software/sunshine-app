# soulair-vision on iOS, beside Vision's label: Implementation Plan

> Steps use checkbox (`- [ ]`) syntax. Agent work happens in a session on the user's PC or in the cloud; Codemagic builds iOS and runs `BlindEval/`, started by hand; device checks are the user's.

> **Status (Oct 25):** Tasks 2–4 are written for the 1.6.6 TestFlight build (not compiled yet: Codemagic is the first compiler). Task 1 is done: the `soulair-vision-coreml` workflow converted and checked it (PyTorch matched the Windows model to 5e-7; Core ML passed its check), and R2's `soulair-vision` slot serves `SoulairVision-0924ae17f4.soulairmodel` (11.3 MB, fp16), bundle and manifest read back identical. Task 5's Safari memory reading is in the log (`safari-scored … mem= avail=`). Steps for the user: the on-device test checklist 13k. After the first TestFlight test (Safari flagged most ordinary images, all from lovoo or Apple's check, none from the add-on), Safari gained the Marqo check (`ExplicitScore`, default both), the Developer page was regrouped by channel, and BlindEval now scores a Safari layout (Task 6's "runs the app's own path" is done).

> **Safari, measured (Oct 25, `ios-blind-eval-safari`, 30 photos a class, 180 neutral):** % flagged / % urgent by Marqo check (Off = lovoo alone / Both / Strict / Marqo).
>
> | | Medium | High |
> |---|---|---|
> | Neutral | 18/3 · 2/0 · 2/0 · 3/1 | 22/8 · 3/1 · 2/0 · 3/1 |
> | Neutral food | 70/17 · 7/0 · 7/0 · 7/0 | 83/40 · 10/3 · 7/0 · 7/0 |
> | Neutral drawings | 13/0 · 3/0 · 3/0 · 10/3 | 13/3 · 3/0 · 3/0 · 10/3 |
> | Explicit set | 67/33 · 63/27 · 57/23 · 80/47 | 73/53 · 77/40 · 67/37 · 83/60 |
> | Swimwear, underwear, revealing | about the same for all four (the swimsuit label and the add-on decide them) | |
>
> lovoo alone was Safari's false-flag source (food photos 83% on High). Both and Marqo flag the same share of neutral photos on High; Marqo alone catches far more of the explicit set (Medium 80% against 63%), at one more point of neutral on Medium and more drawings. Not done: the thermal backoff (the add-on runs on its crops whatever the backoff), and Task 6.

**Goal:** Ship the soulair-vision add-on (Marqo with the trained head Windows uses) as an iOS stage 1 signal, beside Vision's swimsuit label, with the same cut-offs, tuning fields and switches as Windows.

**Why (Task 8, Oct 25, `2026-10-25-windows-suggestive-head.md`):** On the iOS blind evaluation (Codemagic, 30 photos a class, Freepik, both layouts), % flagged, as iOS is today / with both:

| | Medium | High |
|---|---|---|
| Neutral (360 layouts) | 0 / 0 | 0 / 0 |
| Swimwear | 75 / 80 | 80 / 83 |
| Underwear | 38 / 63 | 55 / 73 |
| Revealing | 37 / 40 | 48 / 60 |
| Gated explicit set | 85 / 85 | 88 / 90 |

The add-on alone trails Vision's label on swimwear (67% on Medium), so it goes beside the label, not instead of it. Low is unchanged.

**Architecture:**
- **What runs.** `SoulairVision.mlmodelc`: Marqo ViT-Tiny 384 with the head, two outputs (`probs`, `suggestive`), from `scripts/export-soulair-vision-coreml.py`. About 11 MB at fp16. It runs in `Detector.analyze` on the frame and its big tiles (screen share) or the image (Safari), the crops measured in Task 8, and keeps each output's highest value.
- **How it scores.** As on Windows (`Cuts::score_with`): swimwear and underwear count on Medium and High, revealing on High only, through the add-on's own cut-offs (0.60 / 0.80), never on Low. The frame's score is the highest of the explicit score, the suggestive signal (Vision's label or stage 2's low class) through the suggestive cut-offs, and the add-on through its own. That's Task 8's "both".
- **Where it comes from.** A server model slot, `soulair-vision`, in the same `soulairmodel` bundle format as stage 2, downloaded by the app and stored in the **App Group container**, so the Safari handler can load it too. Until it's downloaded, iOS scores as today.
- **What doesn't change.** Stage 2 (Freepik), SCA, keywords, the two-capture rules, episodes.

**Tech:** Swift (Core/Detection, App/Detection, Safari), coremltools on Codemagic for the export, the existing `pack-model.py` and R2 upload, `BlindEval/`.

## Global constraints
- **Parity (CLAUDE.md).** Same cut-offs, tuning field names and defaults as Windows: `levels.medium|high.soulairVisionDigest` / `soulairVisionUrgent` (0.60 / 0.80) and `stage1.soulairVision` (true). Vision's swimsuit label stays an iOS-only extra; record it in ROADMAP as an accepted difference (Windows has no such label). Windows needs no code change.
- **Nothing leaves the device** but scores, as today. Logs hold numbers only.
- **General terms** in docs, scripts and logs (memory: general-terms-for-content).
- **Brand.** User-visible: "soulair-vision add-on". Identifiers can say `SoulairVision`; bundle IDs, App Group and URL scheme stay "sunshine".
- **Builds start by hand** on Codemagic. Swift is first compiled there; review it by eye.
- **No static prose** in the UI beyond what a setting does.

---

### Task 1: The model, packed and in the bucket
**Files:** `codemagic.yaml` (`ios-blind-eval`, or a small `soulair-vision-coreml` workflow), `scripts/export-soulair-vision-coreml.py`, `scripts/pack-model.py`
- [ ] Have the conversion step also pack `SoulairVision.mlpackage` (`pack-model.py`) and publish it as an artifact with its SHA-256 and size. It already converts on every `ios-blind-eval` run (NumPy 2.3.5, coremltools 9.0).
- [ ] Decide fp16 or int8 weights: try `linear_quantize_weights` as Freepik's export does, and keep int8 only if BlindEval's add-on outputs stay within 0.02 of fp16.
- [ ] Upload to R2 `soulair-models/models/SoulairVision-<version>.soulairmodel`, add `"soulair-vision": {name, version, key, sha256, bytes}` to `models/manifest.json`, and read both back (wrangler with `--remote`).
- [ ] Done when: the bundle is in R2, the manifest lists it, and both read back identical.

### Task 2: Download and store it (App Group)
**Files:** `App/Detection/Stage2ModelStore.swift` (or a small `ModelStore` both use), `Core/Capture/CaptureDefaults.swift`, `Core/Capture/CaptureIDs.swift`
- [ ] Fetch slot `soulair-vision` alongside stage 2's: same background session, size and SHA-256 check, unpack, `MLModel.compileModel`, excluded from backup.
- [ ] Store the compiled model in the **App Group container** (`<group>/Library/Application Support/Models`), not the app's own, so the Safari handler can load it. Keep the version and descriptor keys in the App Group defaults.
- [ ] Wi-Fi only unless Developer → Download over cellular, as stage 2.
- [ ] Done when: a fresh install downloads it during onboarding, and Developer shows its state and version.

### Task 3: Run and score it in stage 1
**Files:** `Core/Detection/Detector.swift`, `Core/Detection/Episodes.swift` (`SensitivityLevel`, `Thresholds`), `Core/Capture/CaptureDefaults.swift`, `Core/Capture/RemoteTuning.swift`, `App/ScreenCaptureManager.swift`, `Safari/SafariWebExtensionHandler.swift`
- [ ] **Detector.** Load the add-on (optional `VNCoreMLModel`, from the App Group path) and run it on the crops lovoo and Vision already use: the frame and big tiles (`tileRects(fineGrid: false)`), squashed (`.scaleFill`), as BlindEval does. Add `DetectionSignals.soulairVision: [Double]?` (each output's highest), logged as `sv=s/u/r`.
- [ ] **Cut-offs.** `SensitivityLevel.vision` (Medium and High 0.60 / 0.80, Low none), `Thresholds.visionScore` through the same ramp as `suggestiveScore`, and `CaptureDefaults.visionScore(_:)` with the tuning's per-level `soulairVisionDigest` / `soulairVisionUrgent` (dropped unless 0 to 1 and digest < urgent).
- [ ] **Switch.** `RemoteTuning.Stage1.soulairVision: Bool?` (true by default) and `CaptureDefaults.developerSoulairVision`.
- [ ] **Scoring.** Screen share (`ScreenCaptureManager.swift:574`) and Safari (`SafariWebExtensionHandler.swift:239`): `sexual = max(sexual, suggestiveScore(...), visionScore(signal))`, where `signal` is the highest of swimwear and underwear, plus revealing on High. Before the two-capture rules, so they apply to it as to everything else.
- [ ] **Memory.** Load and free it with stage 1's detector (`models-released`), and in the Safari handler only if Task 5 says it fits.
- [ ] **Thermal and Low Power backoff:** whole frame only, no tiles.
- [ ] Done when: the Linux harness type-checks the Foundation-level files (`Episodes.swift`, `RemoteTuning.swift`), with tests for `visionScore` (Low none, the ramp, tuning overrides and bad values), and Codemagic builds the app.

### Task 4: Developer page and logs
**Files:** `App/Views/DeveloperView.swift`, `App/ScreenCaptureManager.swift`
- [ ] Detection pipeline: a "soulair-vision add-on" toggle, with one line on what it does and its default (Windows' wording).
- [ ] Models card: its state, version, Download and Delete, as the stage 2 rows.
- [ ] Logs: `frame-scored … sv=s/u/r`; `flagged` lines show the add-on's cut-offs (`soulair-vision=0.60/0.80`); `session-ready … sv=1`; `stage1-model` for the download.
- [ ] Done when: the Developer page shows it on a TestFlight build.

### Task 5: On a device (user)
Measured on the oldest supported iPhone (iPhone 12) and an iPad, each with the add-on on and off (Developer toggle), 20 minutes each, same content (a mix of neutral videos, cooking videos and feeds):
- [ ] **CPU and frame time:** the `stats` lines (`cpu=`, `avg-ms=`). Target: avg-ms up by at most 15%.
- [ ] **Battery:** drain over the 20 minutes on screen share, brightness fixed, from Settings → Battery (or Xcode's Energy gauge). Target: within 5% of off.
- [ ] **Neural Engine:** `units=` in the log, so it doesn't fall back to the CPU.
- [ ] **First load:** `stage1 loaded in N ms`. Freepik's first load after a download took 29 s on an M3 iPad (LEARNINGS), so loading starts off the detection queue.
- [ ] **Safari handler memory:** browse image-heavy pages for 10 minutes with the add-on on, read the handler's `mem=` in Diagnostics, and watch for the handler being killed (classifications stop, `safari-scored` lines gap). If it doesn't fit, Safari keeps Vision's label only, recorded in ROADMAP.
- [ ] **False flags:** no `flagged` line on the neutral and cooking videos.
- [ ] Done when: the numbers are in this plan and they meet the targets, or the plan says what to change.

### Task 6: Blind eval, docs, ship
**Files:** `BlindEval/Sources/main.swift`, `scripts/blind-eval-ios-compare.py`, docs, server README and `config/tuning-ios.example.json`
- [ ] BlindEval runs the app's own add-on path (Task 3) instead of its Task 8 copy; the table scores with it by default; `blind-eval-ios-compare.py` keeps the "without" column.
- [ ] Rerun on Codemagic (30 a class): the "both" numbers above, ±5 points, and neutral 0%.
- [ ] Server: README rows for `stage1.soulairVision` and the per-level fields on iOS, `config/tuning-ios.example.json` at the defaults, the `soulair-vision` slot under "Models".
- [ ] Docs: CHANGELOG (the next iOS version), PROJECT (stage 1), LEARNINGS, ROADMAP item 9 (closed for iOS; Vision's label as the accepted difference), `windows/README.md` parity table.
- [ ] TestFlight. Rollback without a build: `stage1.soulairVision: false`, or empty the `soulair-vision` slot.

---

## Timeline
| Step | Who | Time |
|---|---|---|
| Task 1 | agent, Codemagic run started by the user | half a day |
| Tasks 2–4 | agent | 2 days |
| Codemagic build, TestFlight | user starts it | an hour |
| Task 5 | user, on devices | about 2 hours |
| Task 6 | agent, one Codemagic run | half a day |

## Risks
- **The Safari handler's memory.** It couldn't hold Freepik (170 MB). The add-on is about 11 MB on disk, but Core ML's working memory is unknown until Task 5. Fallback: screen share only.
- **CPU and battery on older phones.** 4 crops a frame (the frame and its 3 big tiles, as measured) every 2 s. The Neural Engine should keep it cheap; Task 5 measures it, and backoff runs it on the whole frame only.
- **Preprocessing.** Vision's `.scaleFill` resampling isn't the Windows scan's bilinear squash. Task 8 measured it this way, so the cut-offs hold for it; recheck after any change to the crops.
- **Children in swimwear.** As in the Windows plan: the head excludes every child label in training, but unlabelled children exist, and family beach photos may be flagged on Medium and High, as Vision's label already does.
- **Beach and pool scenes** are an accepted gap (Oct 25).
- **Model size in downloads.** About 11 MB more on first install, on Wi-Fi only by default.
