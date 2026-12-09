# Sunshine for Mac: design

Dec 7, 2026. The owner asked for macOS as a supported platform, with as close to full parity with iOS and Windows
as possible, tested on his MacBook Neo (A18 Pro, 8 GB). Plan and decisions:
https://claude.ai/artifact/BVAXPMEC2StPnoUjwL28Tz

## Approach

A native Swift app in `mac/` (its own XcodeGen spec, `mac/project.yml`, so the iOS project and its Codemagic builds
never see it). It behaves like the Windows client and scores like iOS:

- **Like Windows:** a menu bar app (`LSUIElement`) that watches every display all the time from login, with no share
  to start. Quit asks first and is reported to partners; shutdown and logout aren't.
- **Like iOS:** it compiles the iOS code that has no UIKit: all of `Core/` (detection, tuning, sync, keychain,
  log), `App/Sync/` (sign-in, sync queue, tuning sync), `Shared/CaptureLaunch.swift`, `App/Theme/ErrorCopy.swift`
  and the intro's `SunriseScene`/`IntroTimeline` plus Home's `VerseText`. BlindEval has compiled `Core/` for macOS
  since Oct 25, so the detector is the iOS one. Shared files carry `#if os(macOS)` where the Mac differs:
  - `DeviceInfo.platform` is `macos`, and tuning is asked with `client=macos` (server `tuning-macos.json`).
  - `CaptureIDs.appGroup` is `75JK4JUR43.com.graftedsoftware.sunshine` (a Developer ID app gets a team-prefixed
    group without a profile); `Keychain` uses the data protection keychain, where that group is an access group.
  - `AuthSession`: the window as the web sign-in's anchor, the Mac's name as the device name, no Screen Time reset.
  - `SyncQueue`: the heartbeat says `macOS x.y.z`; `BackgroundTask` is a `ProcessInfo` activity (App Nap).
- **Views** are the Mac's own SwiftUI (`mac/Sources/Views`), laid out like iOS with iOS's copy, as Windows'
  `ui/app.js` is. The iOS views lean on UIKit size classes and iOS-only modifiers, so sharing them would put guards
  through every view file while the first iOS release is in review. Keep the copy in step by hand.
- The Mac's monitor class is named `ScreenCaptureManager` (`mac/Sources/Capture/`) so shared code that takes the iOS
  class (`TuningSync`) compiles unchanged.

Bundle ID `com.graftedsoftware.sunshine`, the same as iOS, so a Mac App Store version can later join the existing
app record as a universal purchase.

## Parity

| | iOS | Windows | Mac |
|---|---|---|---|
| Screen | ScreenCaptureKit share, while on | DXGI, always, every monitor, every 5 s | ScreenCaptureKit snapshots (`SCScreenshotManager`), always, every display, every 5 s (Dec 7: no stream, so no running screen share); paused while locked or asleep |
| Models | Marqo + soulair-vision, Freepik, Vision swimsuit label | Marqo + soulair-vision, Freepik (ONNX) | iOS's (Core ML, `Core/`) |
| Text | Vision OCR | Windows OCR + window titles | Vision OCR + window titles (ScreenCaptureKit's `SCWindow.title`) |
| Safari | Web Extension | none | the same extension, macOS target |
| Tuning | `tuning-ios.json` | `tuning-windows.json` | `tuning-macos.json` (a copy of iOS's to start) |
| Blocked apps | Screen Time shields | none | none: ManagedSettings doesn't shield apps on macOS |
| Deliberate off | Home Off, sign-out, apps, Screen Time | Quit, uninstall, sign-out | Quit, sign-out, Screen Recording permission turned off |

macOS since 15 asks again, about monthly, whether an app may keep recording the screen without Apple's picker, and
shows a recording indicator. Sunshine can't hide either; a declined prompt is reported as monitoring off.

## Phases

1. Server: `platform: "macos"`, "Mac — <app>" in emails, `?client=macos` tuning (soulair-server PR 36, Dec 7).
2. App shell: menu bar, window, intro, sign-in, partners, permissions (notifications), Home, Settings (partners,
   reports, sensitivity, open at login, devices, account), Quit and sign-out reported, open at login
   (`SMAppService`). Codemagic workflow `mac-check` compiles it unsigned.
3. Screen monitoring: `SCStream` on every display into the shared detector, episodes and the two-capture rules,
   the content warning, test mode, Screen Recording permission and its loss. Done Dec 7: scoring moved out of the
   iOS manager into `App/Capture/FrameScorer.swift`, which both clients call; the Mac's
   `mac/Sources/Capture/ScreenCaptureManager.swift` feeds it a 1280 px frame per display at the sample interval.
   Window titles aren't read yet (a later step; Windows reads them).
4. The Safari extension for macOS, with the onboarding check page. Done Dec 7: `mac/project.yml`'s `SafariExtension`
   target builds `Safari/` and `Core/` for macOS (sandboxed, network client, the team-prefixed App Group) inside
   Sunshine.app. Setup gains a Safari page (`mac/Sources/Views/SafariViews.swift`): Safari says whether the extension
   is on (`SFSafariExtensionManager`), Open Safari Settings opens its pane, and the proof is iOS's (a page in a regular
   and a private window). The server's `/safari-check?on=mac` gives the Mac's steps. Home and Settings show the card.
5. Developer ID signing, notarization, a DMG, updates, and the website's `/download/mac`. Codemagic `mac-release`
   makes the Developer ID certificate and profiles (`fetch-signing-files --type MAC_APP_DIRECT --create`), archives,
   notarizes the app and the DMG with the integration's API key, and keeps `Sunshine.dmg` as its artifact; a session
   puts it in R2 `soulair-models/downloads/Sunshine.dmg`, which `/download/mac` serves. Updates aren't automatic yet.

## Open

- Distribution (decided Dec 7): a notarized download first, the Mac App Store later.
- A computer's `screen` off is emailed from Dec 7 (server CHANGELOG), so the Quit dialogs on Windows and the Mac are
  true.
- "How it works" and "It's time for a change" (the owner's own copy) aren't in the Mac's setup yet; the iOS pages
  speak of shields and screen sharing.
