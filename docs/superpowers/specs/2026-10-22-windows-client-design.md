# Soulair for Windows: design (Oct 22, 2026)

## Goal
A Windows 10/11 client that watches the **whole screen** (every monitor, every app), not one app at a time. It's built for **minimal RAM and low power draw** while it runs, and it exposes the same account settings as the iOS app minus the iOS-only ones. It talks to the existing server through the existing contract (`contract/sync.schema.json`), using `platform: "windows"`, which the server already accepts.

## Shape

One native Rust executable, `soulair.exe`, in `windows/` of this repo. It runs in three modes:

| Invocation | Process | Lifetime | Job |
|---|---|---|---|
| `soulair.exe` | **Agent** | Always (HKCU `Run` at sign-in) | Tray icon, capture, detection, sync queue, token. Owns all state. |
| `soulair.exe --settings` | **Settings** | Only while the window is open | WebView2 window (wry/tao) hosting `ui/`. It holds no state; every action is a request to the agent. |
| `soulair.exe sunshine://auth?...` | **Hand-off** | Milliseconds | Forwards the WorkOS callback to the agent, then exits. |

Why this split: the agent is a few MB of native code with no UI framework. The WebView2 settings UI costs ~80–150 MB, but only while it's open; when the window closes the process exits and the memory goes back to the system.

**Agent ↔ settings IPC:** a per-session named pipe `\\.\pipe\soulair-agent-<session id>`.
- **Access:** an explicit protected DACL admits only this user and SYSTEM, and remote clients are refused.
- **Server check:** a client confirms the process serving the pipe runs as the same user before it sends anything, because passwords and sign-in codes go over it. Each connection carries one JSON request `{method, path, body}` and gets one response `{status, body}`.
- `/local/*`: agent commands (status, server choice, sign-in, sign-out, delete account).
- `/v1/*`: an allowlisted proxy to the server, with the bearer token added by the agent. The token never reaches JavaScript.

## Capture (global, low power)
- **DXGI Desktop Duplication**, one duplication per output on every adapter (hybrid-GPU laptops included). No yellow border, no picker, and every app and monitor is covered.
- **Free change detection:** `AcquireNextFrame(0)` times out when nothing has been presented since the last tick, so a still screen costs almost nothing. A pointer-only update (`LastPresentTime == 0`) also counts as unchanged.
- **GPU downscale:** the frame is copied into a mip-chained texture and `GenerateMips` runs on the GPU. Only what's needed is read back:
  - ≤1024 px for the dHash gate and the photo-region finder;
  - each new photo region, box-copied from the level that leaves it 1–2× the model's input size;
  - ~1500–2600 px for OCR, read only when OCR is due.
- **dHash gates:**
  - **Whole frame:** a 64-bit dHash within 4 bits of the last one (the iOS constant) skips **OCR only**. It must not gate image scoring: one photo appearing or changing on a static page moves a whole-screen hash by just 2–4 bits.
  - **Per region:** each photo region's own dHash keys the 10-minute score cache.
- **Cadence:** a 5 s coalescable waitable timer (1 s tolerance), or 10 s with Battery Saver on.
  - **No ticks at all** while the session is locked, the display is off, or the session is remote-disconnected. The worker waits only on its wake event.
- **Process QoS:** EcoQoS (`PROCESS_POWER_THROTTLING_EXECUTION_SPEED`, so it can run on efficiency cores), `BELOW_NORMAL` priority, low memory priority.
  - The working set is trimmed on pause.
  - The stage-1 model unloads after 3 minutes without a new region; the stage-2 model 60 s after its last use.

## Detection (on device; frames and text never leave the PC)

| Signal | Windows source | iOS equivalent |
|---|---|---|
| Where | **Photo regions** (`core::vision`): 8 px cells that aren't flat and have many colours or brightness levels, closed and grouped into boxes. UI, text and gradients have none, so a work screen costs no inference. ~2 ms per frame. With no regions, the foreground window is scored at most every 30 s, because drawings have flat fills. | Whole screen, scaleFill |
| Stage 1 | **Marqo nsfw-image-detection-384** (Apache-2.0, ViT-Tiny, 22 MB): every new region, up to 3 per tick, skipped for regions seen in the last 10 minutes (crop dHash). ~110 ms each on one core. | lovoo NSFW Core ML (built on Apple's sceneprint, so it can't be ported) |
| Stage 2 | **Freepik nsfw_image_detector** (MIT, EVA02-Base, int8, 102 MB): graded neutral / low / medium / high. Runs when Marqo ≥ 0.15 or skin ≥ 35%; up to 2 per tick and 6 per minute; ~2 s each (measured, i7-13620H on battery). An urgent score needs its agreement, and "low" (suggestive) lands in the digest tier like iOS's swimwear signal. Checks the budget can't cover right away are owed, and worked through on later ticks while that screen is unchanged. **Moving content** (video, games) is a new region every tick, so spots (`core::slots`, rectangles matched by IoU ≥ 50% per output) wait between closer looks in two cases: 10 → 20 → 40 → 60 s while only the skin cue keeps sending it and Freepik keeps calling it neutral (score < 0.30; a Marqo cue doesn't wait here, not even on a look still owed to a benign frame, and any non-neutral result resets the wait), and a flat 60 s once its last look was at or above the urgent threshold (episodes report nothing more for 120 s, so re-confirming is wasted; the wait stays under the episode window). A benign video that turns explicit is therefore looked at on the first frame Marqo flags, within the tick. Either way a video costs one Marqo run per tick instead of the whole stage-2 budget. | Vision swimwear classes, SensitiveContentAnalysis |
| Runtime | **ONNX Runtime 1.31** (`onnxruntime.dll`, 17 MB, MIT), one thread, no spinning. The same runtime and files are used to verify the export and to calibrate. | Core ML, Vision |
| Keywords | The same `keywords.txt` with the same word-start match. Matched against the foreground **window title** every tick (nearly free), and against **OCR** text when the frame changed and either 30 s have passed or the title has settled on something new (the same as last tick, different from the title at the last OCR), the latter no sooner than 10 s after the last OCR. Terminals and players that rewrite their title every second never settle and get the 30 s cadence. Each OCR is ~0.6 s of CPU on a 1080p video frame and ~2 s on a text-dense page. | OCR every changed frame |
| OCR | `Windows.Media.Ocr`, built in, using the user's language packs | Vision OCR |
| Source label | For browsers only: a domain read by OCR from the top 20% of the foreground window (the address bar). Elsewhere the same pattern matches file names and email addresses. Otherwise the foreground exe stem (`chrome`, `discord`). Otherwise `unknown`. | Domain from the top/bottom 20% of the screen |

- Scores go through the same `EpisodeTracker` as iOS: 120 s episodes, with a digest→urgent upgrade.
- **Test mode:** the text "dog" or "example.com" in the window title or OCR scores 0.95. Windows has no built-in dog classifier, so dog pictures don't count.
- **Never stored or logged:** titles, OCR text and pixels.
- **Score mapping** (`core::score`): `max(P(medium+high), 0.85·P(low+), 0.85·Marqo)`, or `0.85·Marqo` without stage 2. These are starting values for calibration.
- **Calibration:** `scripts/eval-models.py` runs locally on a private labeled folder (benign / suggestive / explicit). It uses the app's own preprocessing (a Rust test pins it to the script) and gates, and suggests thresholds from the benign false-alarm rate.
- **Why not open_nsfw** (the first version): on benign desktop screenshots it scored shirtless men 0.76, a newborn 0.41 and a 1920s bathing suit 0.57, yet a bikini photo 0.03. Marqo + Freepik scored every benign crop ≤ 0.21.

## Sync
- The same semantics as iOS `SyncQueue`, persisted to `%LOCALAPPDATA%\Soulair\queue.json`:
  - one flush at a time;
  - an urgent event flushes immediately;
  - a 15-minute timer, plus flushes at start and sign-in;
  - a 400 drops the batch; a 401 signs out;
  - the queue is capped at 500 events, dropping digest-tier events first.
- **Heartbeat:** `os: "Windows 11 10.0.26100"`, `sharing: true` while capture is healthy.
- **Shutdown, logoff, lock:** no heartbeat is sent, so overnight power-off doesn't count as a gap.
- **Deliberate off:** Quit from the tray confirms, then sends `POST /v1/monitoring {source:"screen", state:"off"}` (partners are emailed, same 30-minute limit), then a `sharing:false` heartbeat.
  - Both calls run on a worker thread with a 20 s deadline, so the tray and shutdown stay responsive.
  - The next start sends `screen/on`, but only if the "off" actually reached the server.
  - Syncs are serialized, so a late `sharing:true` can't land after the off.
- **Sign-out:** a final flush, then `account/off`, as on iOS.

## Accounts
- **Install ID:** `sha256("soulair:" + MachineGuid + user SID)`, truncated to 32 hex characters. It's stable across reinstalls and separate for each Windows user, like the iOS keychain install ID.
- **Token:** DPAPI-encrypted (`CryptProtectData`, current user) in `%LOCALAPPDATA%\Soulair\token.bin`.
- **Managed (WorkOS):** PKCE in the agent. The default browser opens `/v1/auth/workos/start?platform=windows&…`, and the server redirects to `sunshine://auth?code=…`.
  - The agent registers the `sunshine:` protocol in `HKCU\Software\Classes`, so Windows starts the hand-off process, which forwards the URL over the pipe. **No server change needed.**
- **Self-hosted:** username/password login and register, same endpoints.

## Settings parity

| iOS setting | Windows |
|---|---|
| Partners (add, remove, Pending/Stopped badges) | Yes |
| Reports (daily/weekly, send-at hour) | Yes |
| Sensitivity (Low / Medium / High / Custom) | Yes, same pairs |
| Test mode (60 min) | Yes (text only, see above) |
| Devices (list, remove) | Yes |
| Account (sign out, delete) | Yes |
| Diagnostics | Yes: capture outputs, model/OCR status, last scan, queue, last sync, memory |
| Developer → Send report now, Reset | Pre-release builds only (version has a `-` suffix), like TestFlight |
| Server choice (Soulair / my own server) | Yes |
| Safari monitoring, App Monitoring (Screen Time), Sensitive Content Warning, Control Center | iOS only; not applicable |

Onboarding, compressed:
1. Intro ("soulair / let the light in", Begin).
2. Server, then Sign in.
3. How it works (Windows wording of the user's copy).
4. Accountability partners (the same gate: one or more).
5. It's time for a change (verbatim), then Begin, then Home.

## Tamper resistance (start)
- The HKCU `Run` entry is re-asserted on every start, and there's no toggle for it.
- Quitting from the tray tells partners.

## Known gaps / next
- **Browser extension** (stretch goal): spec in `2026-10-22-windows-browser-extension-design.md`.
- **Server-side staleness.** A killed process or an uninstall sends nothing. Add a digest issue: "<device> hasn't reported in N hours", for Windows devices with no heartbeat in >24 h while the account has other activity. This needs a server change.
- **Installer.** A per-user install (`%LOCALAPPDATA%\Programs\Soulair`, no admin) using Inno Setup or MSIX, plus code signing (SmartScreen).
- **Tuning on hardware.** Thresholds via `scripts/eval-models.py` on a real labeled set, and RAM/power on real machines. Stage-2 latency depends on the CPU's int8 support.
- **Rotated monitors.** Portrait monitors are turned upright on the CPU after readback (`DXGI_OUTDUPL_DESC.Rotation`). The rotation direction follows OBS's duplicator and still needs a check on hardware.
- **Capture health.** A lost duplication is recreated within the same tick. "Not capturing" (the heartbeat's `sharing:false`) needs 3 failing ticks in a row, and failing setups are rebuilt at most once a minute.
- **Edge cases.** DRM/protected video is black to Desktop Duplication (expected). The secure desktop (UAC, Ctrl+Alt+Del) causes `ACCESS_LOST`; the duplication is recreated on the next tick.
