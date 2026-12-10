# Sunshine for Android

Beta. A Kotlin shell around a Rust library, held to the same parity rule as every client (`../CLAUDE.md`). Design and
phases: `../docs/superpowers/specs/2026-12-09-android-client-design.md`.

## Layout

| Path | What |
|---|---|
| `rust/` | The native library, `libsunshine.so`. `src/lib.rs` compiles the Windows client's `windows/src/core` (and its ONNX runner, `core/onnx.rs`) by path, so both clients sync, confirm, group and score with the same code; `monitor.rs` (the shared scanner, `core::scan`, on a screenshot and the window's text), `agent.rs` (state, token, sync thread, model downloads), `local_api.rs` (the settings page's `/local/*` commands and `/v1/*` proxy, as `windows/src/win/local_api.rs`), `http.rs` (ureq, rustls on ring, Mozilla roots), `jni_api.rs` (the calls Kotlin makes). |
| `app/` | The Android app. `SunshineApp` starts the library; `MainActivity` shows `windows/ui` (copied into the assets at build time) in a WebView, with `assets/android.js` first: it routes the page's `fetch("/api/…")` to the library and sets the device's words (`window.SunshineDevice`). Sign-in opens in a Custom Tab and comes back on `sunshine://auth`. `MonitorService` is the accessibility service: a screenshot every interval, the windows' text and the browser's address bar to `Native.scan`, and the warning overlay. |

Shared with Windows, so a change there is a change here: `windows/src/core/` (run `cargo test` in `windows/`) and
`windows/ui/` (check both shells). The keyword lists come from `Core/Detection/*.txt` through that core.

State, the queue, the token and the downloaded models live in the app's `noBackupFilesDir`; backups and device
transfers exclude everything (`res/xml/data_extraction_rules.xml`).

## Monitoring

`MonitorService` takes a screenshot every `sampleIntervalSeconds` (5 s, doubled with Battery Saver on) while the
screen is on and unlocked, reads the visible text of every app window and the address bar of the browsers in its
table (by view id), and hands them to `Native.scan`. That runs one tick of the Windows scanner (`core::scan`):
`monitor.rs` makes the mip levels Windows gets from the GPU by halving the screenshot, and gives the node text in
place of OCR. The models are the Windows files from the server's `win-marqo` and `win-freepik` slots, downloaded on
an unmetered connection; the APK carries ONNX Runtime 1.31 (`onnxruntime-android`), loaded by the Rust library. A
secure window (`FLAG_SECURE`) can't be screenshotted: three such ticks in a row make the heartbeat say not sharing.
Turning the service off reports screen off to partners, as Quit does on Windows; turning it on again reports on.

## Build

Needs JDK 17 or later, the Android SDK (platform 36, NDK 28.2.13676358), Rust stable with the Android targets, and
cargo-ndk:

```bash
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk
cd android
./gradlew -Psunshine.abis=arm64-v8a assembleRelease   # app/build/outputs/apk/release/app-release.apk
```

`sunshine.abis` picks the ABIs (default `arm64-v8a,x86_64`, for the emulator too); phones are arm64, and ONNX
Runtime adds 34 MB per ABI.

Gradle builds the Rust library first (`cargoBuild`). Without `SUNSHINE_KEYSTORE` (and `SUNSHINE_KEYSTORE_PASSWORD`,
`SUNSHINE_KEY_ALIAS`, `SUNSHINE_KEY_PASSWORD`) the APK is signed with the debug key; a phone only takes an update
signed with the same key as the copy it has, so every APK handed out is signed with the release key.

CI: Actions → Android → Run workflow (`.github/workflows/android.yml`). It runs the shared core's tests and clippy,
builds the APK and uploads it as an artifact. It signs with the release key when the `SUNSHINE_ANDROID_KEYSTORE_B64`,
`SUNSHINE_ANDROID_KEYSTORE_PASSWORD`, `SUNSHINE_ANDROID_KEY_ALIAS` and `SUNSHINE_ANDROID_KEY_PASSWORD` secrets are set.

Install on a phone with `adb install -r app/build/outputs/apk/release/app-release.apk`, or open the APK on the phone
and allow installing from that app.

On a Mac or Linux machine with the phone on USB, `scripts/run-on-device.sh` does it in one go: builds the arm64 APK
signed with the release key (read from a file outside the repository, see the script's header), installs it with
`adb install -r`, starts it and follows the app's logcat. `--no-build`, `--log` and `--no-log` skip steps.

## Status

- 0.1.0-beta.1 (Dec 9, phase 2): sign-in (Sunshine or a self-hosted server), partners, reports, settings,
  sensitivity, devices, test mode, sign-out and account deletion, the sync queue, the server's Android tuning, the
  Developer page. No monitoring yet: Home says "Paused while monitoring isn't set up yet", and no heartbeat is sent,
  so the phone opens no coverage gap for partners.
- 0.1.0-beta.2 (Dec 9, phase 3): monitoring. The accessibility service with its disclosure page in onboarding (and
  Home's "Turn on" while it's off), the Windows scanner on screenshots and node text, the models, the warning overlay
  and the review notice, test mode, heartbeats, and screen off/on reports. Checked here: the library end to end on a
  test screenshot with the live models (Marqo ran, test text flagged, a secure window stops sharing after three ticks)
  and the pages in a browser; not yet on a phone.
