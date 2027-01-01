# Sunshine for Windows

A native Rust tray utility that watches the whole screen (every monitor, every app) on Windows 10 and 11, and reports label-only events to the same Sunshine server as the iOS app. Design: `../docs/superpowers/specs/2026-10-22-windows-client-design.md`.

## Layout

| Path | What |
|---|---|
| `src/core/` | Platform-independent logic: the API client, sync queue, episodes, keyword and domain matching, dHash, mip levels, the photo-region finder and model input (`vision.rs`), the score mapping (`score.rs`), PKCE, state. Tested on any host. |
| `src/win/agent.rs` | The always-running agent: tray, lock/display/sleep events, the scan and sync threads. |
| `src/win/capture.rs` | DXGI Desktop Duplication, with GPU mip downscaling. |
| `src/core/scan.rs` | One scan tick: change gate → dHash → photo regions → Marqo → (gated) Freepik → title/OCR keywords → episodes. Shared with Android, generic over `core::screen::Platform`. |
| `src/win/scan.rs` | Windows' `Platform`: DXGI capture, OCR, the foreground window and the models next to the exe. |
| `src/core/kind.rs`, `onnx.rs`, `src/win/ocr.rs` | The image models and their runner on ONNX Runtime (shared with Android), and `Windows.Media.Ocr` (built into Windows). |
| `src/win/http.rs`, `secret.rs`, `ipc.rs`, `local_api.rs` | WinHTTP, the DPAPI token, the agent's named pipe, and the agent's local API. |
| `src/win/settings.rs`, `ui/` | The settings window: WebView2 via wry, in its own short-lived process. Laid out like the iOS app: Home, Settings, Diagnostics, Console log and Developer pages, the iOS cards, chips, alerts and onboarding (`ui/app.js`). |
| `models/` | `marqo-nsfw-384.onnx` and `freepik-nsfw-448-int8.onnx`, built by `scripts/export-models.py` from pinned revisions (not committed). The installer ships them as the fallback; the agent fetches the server's copies (`core::modelsync`, server README "Windows models"). Licenses: `models/NOTICE.md`. |
| `scripts/` | `export-models.py` (build and verify the models), `export-mobilenet-onnx.py` (the optional MobileNet closer look, served from the server's `win-mobilenet` slot), `eval-models.py` (private calibration), `fetch-runtime.ps1` (ONNX Runtime 1.31, hash-checked). |
| `examples/regions.rs` | Dev tool: runs the photo-region finder on PNG screenshots. |

Keywords come from `../Core/Detection/keywords.txt` and `keywords-context.txt`, the same files iOS uses (`include_str!`, so a change there needs `cargo test` here too).

## Parity with iOS

Every client must report the same content at the same sensitivity, with the same behaviour around it (repo rule in `../CLAUDE.md`). What's shared with iOS, and where:

| | Windows | iOS |
|---|---|---|
| Sensitivity levels and copy | `core::score::SensitivityLevel`, `ui/app.js` | `SensitivityLevel`, `SettingsView.Preset` |
| Swimwear / scant clothing on Medium and High | Freepik's "low" class on the level's suggestive cut-offs, and the soulair-vision add-on on Marqo on its own (0.60 / 0.80; `Cuts::score_with`) | Vision's swimsuit label or stage 2's suggestive class, on the suggestive cut-offs, and the same add-on on its own cut-offs (1.6.6, `CaptureDefaults.visionScore`); Vision's label is iOS's extra |
| Freepik's neutral overrules the suggestive signals: with Freepik's P(neutral) at or above 0.95 on the same picture the add-on (and on iOS Vision's swimsuit label) counts for nothing; Freepik's own scores count as before; a suggestive flag asks Freepik to look (on Windows within the per-minute budget, and not where a stand-in is live); no verdict (no model, closer look off, MobileNet) counts as before (`stage2.neutralOverrules`, `stage2.neutralOverrulesFrom`) | beta.11: `Cuts::scored` (P(neutral) widened to f64, then `>=`, as iOS); the add-on's cue `Pipeline::flag_cue`, never held by the neutral back-off; a look where the add-on flagged and Freepik overruled it makes that spot's verdict stand in for 30 s (`Slots::stands_in`, `core::seen`): no add-on look is asked there, and a region there without its own verdict (new, dropped from a full queue, or a cache hit, which asks the spot the region is at now) counts the add-on 0; a cached region with no verdict whose add-on flags (scored under a stand-in, dropped from a full queue, settled for want of a model once the model is back, or whose copy couldn't be read) is asked about once when it's seen again where no stand-in is live, and reports nothing until a look can start (`seen::on_hit`); Developer → Detection pipeline | 1.7.6: Safari (`safari.neutralOverrules`, `safari.neutralOverrulesFrom`) and screen share (`stage2.*`, Freepik's verdict on the crop the signal peaked on) |
| Keywords: whole words, `word*`; from beta.12 (iOS 1.7.7) a listed word in text needs support: the address bar's domain (explicit words anywhere, ambiguous ones at a label's start), an explicit word in a search, or, for a pair of words only (Jan 2027), an image score ≥ 0.30 (the tuning's `keywords.needSupport`, true). The address and the search are tried for every word before the text | `core::text::keyword_match_in`, `title_match`, `deciding` | `KeywordSupport.match`, `KeywordMatch.support` |
| The closer look's explicit part (P(medium + high)) needs Marqo at `stage2.explicitMarqoFloor` (0.15) on the same region; its P(low) and neutral don't (beta.13; iOS 1.7.9 screen share, on the crop stage 2 judged; Safari's closer-look gate since 1.7.0) | `core::score::Cuts::scored` | `Stage2Rules.explicit`, `CaptureDefaults.stage2Counted` |
| The closer look's P(low) counts as swimwear through the suggestive pair. **Differs on purpose:** iOS (Safari, and screen share from 1.7.9) only logs Freepik's low class and counts swimwear through Vision's swimsuit label and the add-on; Windows has no swimsuit label | `Cuts::scored` | `CaptureDefaults.developerStage2LowCounts` (off) |
| From `stage2.lowNeedsSupport` (off by default; Dec 18 eval) the closer look's P(low) counts only when the add-on's highest output or Marqo on the same region reaches it | `core::score::Cuts::scored` | none: iOS and Mac don't count P(low) |
| A search: Windows reads a search page's window title (Google, Bing, DuckDuckGo, Yahoo, Brave, Ecosia, Startpage: `search_in_title`), so an engine that doesn't name itself in the title isn't covered (YouTube's results read like a video's title). iOS Safari reads the address's query, any site's; iOS screen share has none. No Developer switch for the rule on Windows (the tuning only) | `core::text::search_in_title` | `content.js` `searchOf` |
| Warning on every urgent scan ("Get this content off your screen") | tray notification (`agent::content_warning`) | time-sensitive notification |
| A still screen keeps counting (the warning repeats while content stays) | the last changed scan's image score carries (`still=1`) | scored again every 10 s (`stillRecheckSeconds`) |
| Layout: Home, Settings cards in the iOS order, Sensitivity's "What is this?" and lowering alert, Diagnostics, Developer (overrides, tuning, models, tools), onboarding | `ui/app.js`, `ui/style.css` | SwiftUI views |
| Episode window groups partner emails only | `core::episodes`, `episodeWindowSeconds` | `EpisodeTracker` |
| A report needs two captures: a lone flagged capture isn't reported at any level, so something gone within 3 s stays off the report (`urgentNeedsTwoCaptures`, `reviewNeedsTwoCaptures`). From beta.14 (iOS 1.7.11, field testing) only the next look confirms: a clean scan between drops the hold (`nextCaptureConfirms`); a scan that lost the capture or still has a closer look queued doesn't count as clean | `core::confirm`; a held scan is looked at again 5 s later, and only a scan 5 s after the first confirms it (Dec 18; 4 s from Dec 6) (iOS and the Mac: the next capture, 5 s after the hold) | `CaptureConfirm`, used by `ScreenCaptureManager.detect`; the next capture is analysed even on a still screen |
| Server tuning, one file per client (`GET /v1/config?client=`): levels, keywords, episode window, sample interval | `core::tuning`, `tuning-windows.json`, on the first sync after a start and daily | `RemoteTuning`, `tuning-ios.json`, once per app open and at sign-in |
| Models from the server, during onboarding, checked by SHA-256, not on a metered connection / Wi-Fi only | `core::modelsync`, slots `win-marqo` and `win-freepik`, installer copies as the fallback | `Stage2ModelStore`, slots `stage2` and `mobilenet` |

Known limit of the stand-in (beta.11): for up to 30 s after a closer look overrules an add-on flag at a place on the screen, a different picture that lands in that place (50% overlap counts as the same place) gets no add-on look and its add-on flag counts 0; when it's seen again after the window it is asked about. Marqo's cue, the skin cue and Freepik's own scores are not held back. After a page of such pictures, the one-time re-asks (at most three a tick, looked at after Marqo's cue and dropped first) can use the per-minute budget for a few minutes, and a re-asked copy dropped from a full queue counts the add-on as before beta.11.

Not the same yet (see `../docs/ROADMAP.md`, "Windows client"): the image models (Marqo with the soulair-vision add-on, + Freepik here; lovoo, Vision and Freepik or MobileNet on iOS), and test mode's dog photos (OCR text only here). The scan interval is tunable (`sampleIntervalSeconds`, 5 s by default; every client samples every 5 s from Dec 7). From beta.15 every monitor's text is read by OCR on its own 30 s cadence when its frame changed (before, only the foreground window's monitor), and the closer-look model stays loaded 150 s after its last use (`keepLoadedSeconds`, was 60 s).

## Develop


```bash
cargo test                                          # core logic
rustup target add x86_64-pc-windows-msvc            # once
cargo check  --target x86_64-pc-windows-msvc        # type-checks the Windows code; no linker needed
cargo clippy --target x86_64-pc-windows-msvc
```

## Build the installer (Windows 10/11 x64)

**Once:** install the tools (in PowerShell; open a new terminal afterwards so PATH updates):

```powershell
winget install --id Git.Git -e
winget install --id Rustlang.Rustup -e
winget install --id Python.Python.3.12 -e
winget install --id JRSoftware.InnoSetup -e
winget install --id Microsoft.VisualStudio.2022.BuildTools -e --override "--quiet --wait --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

The Build Tools give Rust its linker and the Visual C++ runtime DLLs that ship with Sunshine.

**Each build:**

```powershell
git clone https://github.com/Grafted-Software/sunshine-app.git
cd sunshine-app
git checkout windows-client
cd windows
powershell -ExecutionPolicy Bypass -File scripts\build-installer.ps1
```

What it does:
1. Checks the tools.
2. Exports the two image models into `models\` (the first run downloads ~1 GB of PyTorch into `.venv-models\`; later runs skip this unless you pass `-RebuildModels`).
3. Fetches ONNX Runtime.
4. Runs `cargo test` and `cargo build --release`.
5. Stages `dist\Sunshine\` and compiles `dist\SunshineSetup-<version>.exe` with Inno Setup.

GitHub Actions → **Windows** → Run workflow runs the same script and uploads both outputs.

**The installer:**
- **Install:** per user, into `%LOCALAPPDATA%\Programs\Sunshine` (installs from before 0.1.0-beta.16 stay in `Programs\Soulair`), with no admin prompt. It starts Sunshine when it finishes, and Sunshine opens its sign-in the first time.
- **Automatic updates** (0.3.1): the agent checks `freesunshine.app/updates/windows.json` every 6 hours and runs a newer signed installer silently (`docs/UPDATES.md`).
- **Update:** running a newer installer asks the running agent to send what's queued and exit (`Sunshine.exe --stop-for-update`, or `Soulair.exe` for an install from before 0.1.0-beta.16), replaces the files, and starts it again.
- **Uninstall** (Settings → Apps): runs `Sunshine.exe --uninstall`, which is reported like Quit, so partners are emailed. It also removes autostart and the `sunshine:` URL scheme.
  - The data folder `%LOCALAPPDATA%\Sunshine` stays, so a reinstall keeps the sign-in.
- **SmartScreen:** the installer isn't code-signed yet, so a download from the website shows "Windows protected your PC" → **More info** → **Run anyway**. Automatic updates aren't downloaded by a browser, so they don't ask. Signing is a roadmap item; `sunshine.iss` accepts a `SignTool` define when there's a certificate.

**Files in `dist\Sunshine\`:**
- `Sunshine.exe` (its C runtime is linked statically);
- `onnxruntime.dll` and the four Visual C++ runtime DLLs it needs;
- `models\`, `licenses\` and `sunshine.ico`.

The folder also runs as is, without installing. Without the DLL or `models\`, text detection still runs, and Diagnostics says why the image models are off.

## Calibrating
`python scripts/eval-models.py <folder>` runs on a private, labeled folder of images (one subfolder per label, e.g. `benign/`, `suggestive/`, `explicit/`). It uses the same models, runtime, preprocessing and gates as the app and prints per-label score spreads, what each sensitivity preset would report, and suggested thresholds. Nothing leaves the PC.

### Blind evaluation
`scripts\blind-eval.ps1` scores labeled sets with nobody seeing an image. Each image is fetched into memory, scored as the scan would (on its own, large on a page, small beside other content), with Marqo, the skin cue, Freepik and MobileNet, and dropped. Nothing is written, shown or logged but numbers keyed by a hash. It prints, per class and level, the share reported as nothing / review / urgent and the share that got what the level should do. `scripts\eval-sets\README.md` covers the sets and the format:
- **Neutral and suggestive.** `-List scripts\eval-sets\openimages-seed1.tsv` (3,000 Open Images photos: swimwear, lingerie, revealing, and six neutral strata including food and skin).
- **Quiet by default.** The models run on 4 threads in the agent's background mode (EcoQoS, below-normal priority), so the PC stays cool. `-Threads 0` runs at full speed: faster, and loud.
- **Explicit.** With `-HfToken` (UnsafeBench is gated: accept its agreement on Hugging Face), UnsafeBench's AI images (`unsafebench-sexual-lexica.json`) are added by default; `-NoExplicit` leaves them out.

The scores land in `eval\*.jsonl`. `cargo run --example eval_summary -- eval\<file>.jsonl --marqo-gate 0.10` re-scores them with other gates on any PC, without the images. With a Marqo that has the soulair-vision add-on (`-Marqo`), `--no-vision` scores the same results without it and `--vision-cuts 0.70,0.85` tries another pair of its cut-offs. Freepik's neutral overrules the add-on as in the scan (beta.11); `--neutral-overrules-from 0.90` tries another cut-off and `--no-neutral-overrules` scores without the rule. From beta.11 `blind_eval` also takes the closer looks where an add-on output reaches 0.30 (`LOOK_FLOOR_VISION`); in older results those regions have no verdict, so their add-on counts as it did. `--vision-cuts` with a review cut-off under 0.30 is refused, since the scan would look where `blind_eval` didn't. `--tuning tuning-windows.json` scores with a server tuning file as the scan reads it (each level's cut-offs, the gates, the add-on switch, Freepik's neutral rule), so the live file and a candidate can be compared on the same results; `--tiers <out.jsonl>` also writes each image's tier and score per level, to compare two configs image by image.

## Run

`Sunshine.exe` with no arguments starts the agent. It:
- registers itself under `HKCU\…\Run` as `Sunshine` (and deletes the `Soulair` value older versions wrote);
- moves `%LOCALAPPDATA%\Soulair` to `%LOCALAPPDATA%\Sunshine` the first time after an update from before 0.1.0-beta.16 (one rename, so the sign-in, queue and models come along; if something still holds a file in it, the old folder stays in use and the next start tries again);
- registers the `sunshine:` URL scheme (the WorkOS sign-in callback);
- opens the settings window when nobody is signed in.

`Sunshine.exe --settings` opens the settings window. Data lives in `%LOCALAPPDATA%\Sunshine`:
- `state.json` (including the server's tuning and the checked models);
- `models\` (models downloaded from the server);
- `queue.json`;
- `token.bin` (DPAPI);
- `sunshine.log`;
- `WebView2\`.

## Logs (`sunshine.log`)
Scores and model outputs only, never content. Once a minute while scanning, a `stats` line (CPU share of one core and of the PC, scans, frames, Marqo, closer looks with their cues, OCR, window checks, power; CHANGELOG beta.3 spells out each field); `pipeline …` when the scan settings change; `model-loaded <model> ms=`. Per flag: `flag category= tier= score= image marqo= soulair-vision=s/u/r freepik=n/l/m/h` (or `mobilenet=`; `soulair-vision=` only with a Marqo model that has the add-on). With Developer → Log every region on, also `region marqo= soulair-vision=s/u/r freepik=n/l/m/h skin= cue=marqo|skin|window|always|soulair-vision|none score=` for each newly scored photo region once its score is final (`closer-look=skipped` when its closer look didn't run; `stand-in=1` when the spot's live overruling verdict removed the add-on's flag from a region without a verdict of its own); a region the scan has already seen isn't logged again. From beta.11, `overruled=0.84` follows the closer look's numbers on a flag or region line when Freepik's neutral removed the add-on's flag (the add-on's score on the level's scale), and the `stats` line has `cues=m/s/w/a/v` (`v`: sent by the add-on alone), `overruled=` (looks whose neutral removed the add-on's flag), `stand-ins=` (new regions without a look of their own whose add-on flag a spot's live verdict removed) and `nv=0.95` (Freepik's neutral rule's cut-off, `nv=off` when it's off or the closer look is MobileNet); Developer → Now's "Last scored" shows the same `nv=` after the cut-offs on levels with add-on cut-offs (Medium and High). From beta.11 a region seen again counts as its closer look said, not on Marqo alone. A report needs two captures (`core::confirm`, as on iOS): `held category=sexual review=held raw=` or `urgent=held raw=` for a lone flagged scan that isn't reported, and the flag line ends `urgent=confirmed` or `review=confirmed`; the `pipeline` line shows `confirm=1/1`. Or `title keyword kw=porn` (an ambiguous word that didn't count shows as `kw=~sex`), `content-warning test= score=` and `content-warning-posted ok=` on every urgent scan, `tuning updated|unchanged|none|failed version=`, `model-installed|current|none|deferred|failed slot=`, `models-path <files>` when the scanner switches to a download, `keywords explicit= context=` when the server's lists change.

## Rules carried over from iOS
- **Privacy.** Pixels, OCR text and window titles are scored and dropped. They're never stored, logged or sent.
- **Brand (Nov 16).** Strings say "Sunshine" (it was "Soulair" up to 0.1.0-beta.9). From 0.1.0-beta.16 the program is `Sunshine.exe` too (Task Manager, the Startup apps list), with `sunshine.ico`, `sunshine.log`, `%LOCALAPPDATA%\Sunshine`, the Run-key value `Sunshine` and `dist\Sunshine\`; an update removes or moves the old names. Identifiers nobody sees stay: the crate name `soulair` (the program is the `sunshine` bin), the mutex, pipe and window-class names (an old and a new agent must find each other during an update), the DPAPI entropy and key derivation (the saved token must still open), and the installer's AppId. The installer is `SunshineSetup-<version>.exe` and removes the old "Soulair" Start menu entry.
- **No static prose** in the UI beyond what a setting does, plus the user's own copy.
