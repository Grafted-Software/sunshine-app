# Sunshine for Android: design

Dec 9, 2026. The owner asked for an Android client with feature and monitoring parity with iOS, Windows and Mac,
launched as a beta first and tuned from there. Plan, research and the decisions below:
https://claude.ai/artifact/Y4pKuUMH87CJ3PxCBgFAZq

## Approach

A Kotlin app in `android/` that behaves like the Windows client and scores with its code:

- **Like Windows and Mac:** always on once set up, with no share to start. Monitoring runs in an
  `AccessibilityService`; turning the service off, signing out or Home Off is deliberate and reported to partners
  (server: Android's screen off emails, as a computer's does, sunshine-server PR 3).
- **Windows' detection, unchanged:** the platform-independent Rust in `windows/src/core/` (API client, sync queue,
  episodes, two-capture confirmation, keyword and domain matching, dHash, score mapping, tuning, model sync, PKCE)
  is compiled by path into `android/rust` (no copy, no move), built for Android with `cargo-ndk` (`arm64-v8a`, `x86_64`), and called from Kotlin through three plain JNI functions that pass strings and JSON (`jni_api.rs`; simpler than UniFFI for so small a surface). Keywords keep
  coming from `Core/Detection/*.txt` by `include_str!`, so a keyword change reaches every client in one edit and
  needs `cargo test` here as it does for Windows.
- **Windows' models:** `marqo-nsfw-384.onnx` (with the soulair-vision add-on) and `freepik-nsfw-448-int8.onnx` on
  ONNX Runtime Mobile, CPU (XNNPACK) first. An NPU execution provider only after a blind eval shows the same scores.
  Downloaded from the server's `win-marqo` and `win-freepik` slots (SHA-256 checked, unmetered networks only). The APK
  carries no copies (they would add 124 MB): until the first download on Wi-Fi only text is checked, and Diagnostics
  says so.
- **Windows' UI:** `windows/ui/` (Home, Settings in the iOS order, Sensitivity's "What is this?" and lowering alert,
  Diagnostics, Console log, Developer, onboarding) in an Android `WebView`. Its `fetch("/api/…")` calls are routed by `assets/android.js`
  through a JavaScript bridge to the same local API the Windows agent serves (ported in `android/rust/src/local_api.rs`;
  `shouldInterceptRequest` can't see POST bodies), so the copy and layout stay one file. The page's device words
  ("PC" or "phone") come from `window.SunshineDevice`. Android-only pages (accessibility, restricted settings, battery) are added there behind a platform check.

Package `com.graftedsoftware.sunshine`. Minimum Android 11 (API 30), the first with
`AccessibilityService.takeScreenshot`. Target the API level Play requires (36 now). Version `0.1.0-beta.1`.

## Monitoring

| | Android | Windows (for comparison) |
|---|---|---|
| Screen | `takeScreenshot(Display.DEFAULT_DISPLAY)` every `sampleIntervalSeconds` (5), paused while the screen is off or locked | DXGI, every monitor, every 5 s |
| Change gate, still recheck, two captures, episodes | the shared core | the same |
| On-screen text | the accessibility node tree of the window in front (exact text, no OCR) | Windows OCR + window titles |
| Browser address and search | the address bar node of Chrome, Samsung Internet, Firefox, Edge, Brave and Opera (one resource id per browser, in one table); the query parsed from the address, as iOS Safari does | the window title |
| `found` sent | `screen`, `screen_text`, `address`, `search` | `screen`, `screen_text`, `window_title`, `search` |
| Warning | a `TYPE_ACCESSIBILITY_OVERLAY` card with "Get this content off your screen" over the screen, on every urgent capture, for 10 s or until OK | tray notification |
| Blocked apps | none: monitoring is always on, so there's nothing to gate (iOS shields apps while its share is off) | none |

Events go to `POST /v1/sync` with `channel: "screen"`, as Windows' do. Alerts read "Android — <app>".

**Secure screens.** A window with `FLAG_SECURE` (banking apps, some video apps, Chrome Incognito) screenshots black.
Its text is still read. A capture that comes back secure is logged (`secure=1`) and, while it lasts, the heartbeat
says `sharing: false`, so partners see the time as a coverage gap in the digest. No email for it (decision A5).

**Off and on.** `onServiceConnected` reports screen on; `onUnbind` (the user turned the service off) reports screen
off when it can. An uninstall, a force stop or an OEM kill sends nothing: the server's heartbeat gap covers them, as
on Windows. Advanced Protection (Android 17) restricts the API to accessibility tools; the app detects it and
reports monitoring off rather than asking the user to change it.

## Play policy constraints (binding on every change)

- Never set `isAccessibilityTool`: Sunshine isn't one.
- The service only reads the screen and draws the warning. It never taps, scrolls, types, navigates, changes a
  setting, or blocks the Settings or uninstall screens.
- Onboarding shows the accessibility disclosure on its own page, before the system toggle, with affirmative
  consent and a decline path. The same page is the one recorded for Play's declaration video.
- No `QUERY_ALL_PACKAGES` (a `<queries>` launcher intent if an app list is ever needed), no
  `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (deep-link to the battery settings page), no VpnService, no device admin.
- No analytics, crash reporting or third-party SDK that phones home (the ONNX Runtime AAR doesn't).

## Onboarding additions

Sign-in (WorkOS in a Custom Tab, PKCE from the core, back through `sunshine://`) → the iOS pages, then:

1. **Accessibility:** the disclosure and consent, then the system page. On a direct-download install with
   Android 13+, first "Allow restricted settings" (App info → ⋮), shown with a screenshot.
2. **Battery:** per-brand steps to keep Sunshine running (Samsung, Xiaomi, Oppo/OnePlus, Huawei, Pixel), checked
   with `isIgnoringBatteryOptimizations` where it applies.

No notification permission is asked for: the warning is an accessibility overlay, not a notification.

## Server

Done in phase 1 (sunshine-server PR 3, deployed Dec 9): Android screen off emails partners and lists in the digest;
alerts say Android; `GET /v1/config?client=android` serves R2 `config/tuning-android.json` (a copy of the live
Windows tuning without `ocr.*` and `windowCheckSeconds`; defaults in `config/tuning-android.example.json`).
`android` was already in the device platform enum. No new endpoint.

## Builds and distribution

- GitHub Actions `android.yml`: Rust core with `cargo-ndk`, `./gradlew assembleRelease`, the signed APK as a run
  artifact; the upload keystore in Actions secrets. Debug builds install with `adb` from the owner's desktop
  (JDK 21 and the Android SDK from Grafted Bible, plus the NDK).
- Beta: the APK at `sunshine.graftedsoftware.com/download/android` (R2 `downloads/Sunshine.apk`), as Windows and Mac.
  The package is registered for Android developer verification under a Grafted Software organization account.
- Google Play after the beta: accessibility declaration and video, data safety form, closed test if the account
  needs one, production only on the owner's word. If Play refuses the accessibility design, the fallback is a Play
  build that captures through MediaProjection (consent each session) and blocks picked apps while it's off, as iOS.
- `NOTICE`, `Core/Licenses/ThirdPartyNotices.txt` and `windows/models/NOTICE.md` gain ONNX Runtime Mobile and any
  new dependency that asks for a notice.

## Phases

1. Spec and server prep. Done Dec 9 (this file; sunshine-server PR 3).
2. Skeleton (0.1.0-beta.1, Dec 9): `android/` Gradle project, the core shared with Windows over JNI, sign-in, device registration as
   `android`, partners and settings, sync and heartbeats, the WebView UI, CI. Gate: the owner signs in on a phone,
   adds a partner, and the server lists the Android device.
3. Monitoring (0.1.0-beta.2, Dec 9): the accessibility service, screenshots, models, node text and address-bar
   keywords, the two-capture rules, episodes, the warning, test mode, off reporting, console log and Developer page.
   Gate: test mode's dog photos and `example.com` flag end to end, and an urgent test reaches a partner.
   Built as one scanner for both clients: `windows/src/win/scan.rs` moved to `windows/src/core/scan.rs`, generic
   over a `Platform` (`core/screen.rs`: screen, text reader, foreground, models, log); Windows implements it with DXGI
   and OCR (`win/scan.rs`), Android with the screenshot, halved into mip levels in Rust, and the node text
   (`android/rust/src/monitor.rs`). The ONNX runner moved to `core/onnx.rs` (ONNX Runtime 1.31 on both). Left for
   phase 4: the battery page and OEM steps, Advanced Protection, the search query from the address bar (the bar's
   text and the page's text are read; only its domain is the event's source), and `secure=1` in the log.
4. Parity and accuracy: the blind eval sets (`windows/scripts/eval-sets`) scored on Android against Windows,
   battery and memory on a mid-range phone, a Samsung, secure screens, OEM steps, restricted settings, the parity
   tables (`windows/README.md`, `docs/ROADMAP.md`). Gate: eval within Windows' numbers and the owner's field test.
5. Direct-download beta. Gate: the owner's word.
6. Google Play.

## Open questions for later phases

- Whether OCR is needed for text inside images (node text covers UI text; the blind eval decides).
- Battery budget on a mid-range phone, and whether the closer look needs its own per-minute budget on Android.
- Multi-display (Samsung DeX, foldables' outer screens): default display only until a field test says otherwise.
