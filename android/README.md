# Sunshine for Android

Beta. A Kotlin shell around a Rust library, held to the same parity rule as every client (`../CLAUDE.md`). Design and
phases: `../docs/superpowers/specs/2026-12-09-android-client-design.md`.

## Layout

| Path | What |
|---|---|
| `rust/` | The native library, `libsunshine.so`. `src/lib.rs` compiles the Windows client's `windows/src/core` by path, so both clients sync, confirm, group and score with the same code; `agent.rs` (state, token, sync thread), `local_api.rs` (the settings page's `/local/*` commands and `/v1/*` proxy, as `windows/src/win/local_api.rs`), `http.rs` (ureq, rustls on ring, Mozilla roots), `jni_api.rs` (the three calls Kotlin makes). |
| `app/` | The Android app. `SunshineApp` starts the library; `MainActivity` shows `windows/ui` (copied into the assets at build time) in a WebView, with `assets/android.js` first: it routes the page's `fetch("/api/…")` to the library and sets the device's words (`window.SunshineDevice`). Sign-in opens in a Custom Tab and comes back on `sunshine://auth`. |

Shared with Windows, so a change there is a change here: `windows/src/core/` (run `cargo test` in `windows/`) and
`windows/ui/` (check both shells). The keyword lists come from `Core/Detection/*.txt` through that core.

State, the queue and the token live in the app's `noBackupFilesDir`; backups and device transfers exclude everything
(`res/xml/data_extraction_rules.xml`).

## Build

Needs JDK 17 or later, the Android SDK (platform 36, NDK 28.2.13676358), Rust stable with the Android targets, and
cargo-ndk:

```bash
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk
cd android
./gradlew assembleRelease     # app/build/outputs/apk/release/app-release.apk
```

Gradle builds the Rust library first (`cargoBuild`). Without `SUNSHINE_KEYSTORE` (and `SUNSHINE_KEYSTORE_PASSWORD`,
`SUNSHINE_KEY_ALIAS`, `SUNSHINE_KEY_PASSWORD`) the APK is signed with the debug key; a phone only takes an update
signed with the same key as the copy it has, so every APK handed out is signed with the release key.

CI: Actions → Android → Run workflow (`.github/workflows/android.yml`). It runs the shared core's tests and clippy,
builds the APK and uploads it as an artifact. It signs with the release key when the `SUNSHINE_ANDROID_KEYSTORE_B64`,
`SUNSHINE_ANDROID_KEYSTORE_PASSWORD`, `SUNSHINE_ANDROID_KEY_ALIAS` and `SUNSHINE_ANDROID_KEY_PASSWORD` secrets are set.

Install on a phone with `adb install -r app/build/outputs/apk/release/app-release.apk`, or open the APK on the phone
and allow installing from that app.

## Status

- 0.1.0-beta.1 (Dec 9, phase 2): sign-in (Sunshine or a self-hosted server), partners, reports, settings,
  sensitivity, devices, test mode, sign-out and account deletion, the sync queue, the server's Android tuning, the
  Developer page. No monitoring yet: Home says "Paused while monitoring isn't set up yet", and no heartbeat is sent,
  so the phone opens no coverage gap for partners.
