# Changelog: Sunshine apps

All dates are 2026. New entries go at the top.

## Android 0.1.0-beta.1 (Dec 9)
The Android client's skeleton (`android/`, spec `docs/superpowers/specs/2026-12-09-android-client-design.md`): a
Kotlin app that shows the Windows settings page in a WebView and runs the Windows core, compiled by path into a Rust
library (`android/rust`). Sign-in (Sunshine or self-hosted), partners, reports, settings, devices, test mode, sign-out,
account deletion, the sync queue and the server's `tuning-android.json`. No monitoring yet, and no heartbeat, so it
opens no coverage gap. Shared changes: `windows/src/core/api.rs` gains `tuning_for(client)`; `windows/ui/app.js`
takes its device words ("PC", "Windows") from `window.SunshineDevice`, unchanged on Windows. CI: Actions → Android.

## Open source (Dec 9)
Sunshine's apps are published under the Apache License 2.0. The versions current at release:

- **iOS 1.7.13:** screen monitoring with ScreenCaptureKit, the Safari extension, Screen Time blocking of chosen apps,
  partner reports through the Sunshine server, and Settings → Licenses.
- **Mac 0.1.1:** a snapshot of every display every 5 seconds, the Safari extension, and a notarized download.
- **Windows 0.1.0-beta.15:** a Rust tray utility that watches every monitor, with OCR of on-screen text.

Earlier history is not part of the public repository.
