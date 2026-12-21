# BlindEval: the iOS detector on labeled sets, blind

A macOS tool that scores labeled images with the app's own detection code (`Core/`, and stage 2 from
`App/Detection/Stage2Classifier.swift`) at the server's iOS tuning, then prints how each Settings → Sensitivity level
treats each class, for Freepik and MobileNet. Each image is fetched into memory, drawn into iPhone screen-share frames
(415 x 900: on a web page, and full screen) and dropped. Nothing is written, logged or shown but scores keyed by a
hash of the image's bytes.

It runs on Codemagic (workflow `ios-blind-eval`, started by hand; about 10 minutes of build time):
1. `scripts/blind-eval-ios.py fetch` reads `config/tuning-ios.json` and the `stage2` and `mobilenet` models from the
   R2 bucket.
2. `scripts/blind-eval-ios.py list` takes 30 Open Images photos per class (`PER_CLASS`) from
   `windows/scripts/eval-sets/openimages-seed1.tsv` and 30 UnsafeBench images per class (`sexual`, `borderline`): AI images only, by default (`SEXUAL_SPEC`).
   It writes URLs only.
3. With `SOULAIR_VISION_HEAD` set (plan Task 8), the soulair-vision add-on's weights come from the bucket, and
   `scripts/export-soulair-vision-coreml.py` converts Marqo with the add-on to `SoulairVision.mlpackage` (PyTorch and
   coremltools in a uv environment, about 5 minutes). It checks itself against the Windows model first.
4. The workflow builds this project and runs it. With `SoulairVision.mlpackage` in the models folder, each frame also
   records the add-on's three outputs (`sv`), the highest over the frame and its big tiles. They don't change the
   table; they're for the next step.
5. `scripts/blind-eval-ios-compare.py` scores iOS three ways from the results: as today, with the add-on instead of
   Vision's swimsuit label, and with both (`ios-vision-compare.md`).

**Safari** (variants `safari` and `safari-whole`, model `safari`): the image downsampled as the handler does, then,
whenever Freepik is loaded, Safari's closer look as the handler runs it (`safariScore`, since Dec 18, 2026): Freepik
decides the explicit image score from the gate (Marqo on the whole image, recorded as `mqw`), at Urgent only with
Marqo's support, and counts for nothing under it; a suggestive flag asks Freepik for its P(neutral), which overrules
the swimsuit label and the add-on from `safari.neutralOverrulesFrom`. Its verdict is recorded as `s2`, and the table
rows say "closer look". Before then Safari was scored with stage 1 only, which overstated Safari's reports of
ordinary images (Marqo alone reported them).

**Safari only** (workflow `ios-blind-eval-safari`, about 10 minutes): `BlindEval --safari-only` scores just the Safari layout, the image downsampled as the handler does, with stage 1 and the Marqo check and no stage 2. It fetches only the tuning and the built soulair-vision model (`fetch --slots soulair-vision`), so no stage 2 model and no PyTorch conversion; `ios-safari-compare.md` has Safari's numbers for each Marqo-check choice. Since Nov 9 each Safari image is also scored with tiles off (`variant: safari-whole`, table rows "safari, tiles off": the server's `safari.tiles: false`), and the compare script scores Safari by the app's rules since Nov 7, so one run shows what every tuning-file choice (tiles on or off, each Marqo check) reports on each class, the explicit tier included. The run takes 150 UnsafeBench images a class (`SEXUAL_LIMIT`).

The artifacts are `ios-results.jsonl` (a line per image, variant and model: the stage 1 and stage 2 scores, the
explicit score before the suggestive signal, the add-on's outputs, and each level's tier), `ios-table.md` and
`ios-vision-compare.md`. The sets, the classes and what each level should do are in
`windows/scripts/eval-sets/README.md`.

**Features (eval only).** With `FreepikFeatures.mlpackage` in the models folder (`scripts/export-freepik-features-coreml.py`:
the shipped Freepik model's weights, with its 768 pooled features as a second output) and `--features <file>`, BlindEval
writes those features as float16 rows to the file (numbers only, never an image) for every crop screen share's stage 2
scores (`fx` in the Freepik records: row numbers, in `stage2Crops` order), for the image Safari's closer look sees (`fx`
in the Safari records, whether or not it looked) and for the whole picture through a reference preprocessing (`pf`:
672 px, 2x2 averaging, a 384 squash, then 448; `referenceInput`). `--feature-check <png>` prints one picture's
reference-path features and exits. The features change no score.

**Resume.** `--resume` carries on a stopped run with the same list: `<out>.progress` records the list entries done and
the results' and features' lengths then; both files are cut back to that and scoring goes on from the next entry.

What it doesn't model:
- "Urgent needs two captures" and "review needs two captures": a still image is captured again, so they're met.
- Thermal backoff.
- Sensitive Content Analysis: it's off without the user's setting.
- Safari's "needs two looks" holds: a still image is there for the second look.

`main.swift` follows `ScreenCaptureManager.detect` and `runStage2`. Change it with them.
