# Capture UX and pipeline (iOS 27)

> **1.4.0:** the Live Activity / Dynamic Island, the "Not sharing" reminders and the "Resume" island surface described below were removed. A shield notification (Start monitoring) and a swipe-back hint replace them; one-tap re-entry now comes from the block screen, Control Center and Siri. The sections below are history.

Roundup from 2026-09-09. Restore point commit: `4184f22` on `main` (this document only). 1.1.0 implements the product decisions below.

Sunshine (formerly Tech Support, then Soulair) already has the best third-party path Apple allows: ScreenCaptureKit + `UIBackgroundModes: screen-capture`. While the phone is unlocked, capture survives leaving the app. The remaining clumsiness is almost all platform policy, not missing app code.

## What Apple will not allow

| Hope | Reality |
|---|---|
| Capture the lock screen | Impossible. Policy, not a bug. |
| Keep the `SCStream` alive while locked | Effectively impossible. Lock yields `SCStreamError.systemStoppedStream` (`-3821`). |
| Skip, pre-answer, or automate `SCContentSharingPicker` | Impossible. Full-display selection is a user action. |
| `com.apple.developer.persistent-content-capture` on iPhone | macOS 14.4+ VNC only, request-only. Not an iOS lock-screen fix. |
| ReplayKit Broadcast Upload Extension surviving lock | Lock and incoming calls still finish the broadcast. BUE only helps if the host is force-quit while unlocked. Not worth a second App ID and a 50 MB extension. |
| Serialize `SCContentFilter` across process death | If iOS kills the host, the picker is required again. |
| Detect “another app opened” from inside Sunshine | Only a user-created Shortcuts automation can do that. Automations cannot be created from code. |
| Silently reclaim share after another app took it (`userStopped`, `-3817`) | Must be a user tap. |
| Silent-audio / fake VoIP keep-alive | App Review rejection. |
| Start ScreenCaptureKit from a widget or Live Activity process | Those surfaces can only open the app and hand off. |
| `SCScreenshotManager` as the iOS sampler | Documented for macOS / Mac Catalyst, not iOS. |
| Cycle `stopCapture` / `startCapture` to fake a low frame rate | Risks `-3805` and system UI churn. |

`BGContinuedProcessingTask` (iOS 26) is for a user-started finite job with progress UI. Forum reports say it pauses or fails when the device locks. Do not plan the product around it.

## What already works

- Full-display `SCStream` via `SCContentSharingPicker.present()`.
- Background capture while unlocked (`screen-capture` mode). Force-quit still ends capture.
- After lock, the host keeps `lastFilter` and tries `startStream(with:)` without the picker when the stream dies with `-3821`, `-3805`, or `-3804`.
- Resume only works if the process is still running. After the stream dies, iOS often suspends or jetsams the host, so the user sees “paused on lock” and must reopen the app. If `lastFilter` is gone, the picker is required again.
- `-3817` (`userStopped`) is Control Center / red pill / another share taking over. Do not auto-restart.

The fixable product problem is narrower than “persist through lock”: the user has to remember to come back and find the app.

## UX options

| Option | What the user still does | After lock | After other-app steal | Effort | Call |
|---|---|---|---|---|---|
| Status quo (open app, maybe tap On) | Remember, find the app. Picker again if the process died. | Resume on unlock+open only | Manual | 0 | Keep as baseline |
| Sticky On (persist intent; picker immediately if `lastFilter` is gone) | Open app, tap Share Entire Screen if needed | One fewer tap | Yes | Tiny | Do |
| Live Activity “tap to share” (Lock Screen + Dynamic Island) | One tap on unlock | Yes — visible when they need it | Same surface | Medium (widget extension) | Do — smallest island compact |
| Control Center / Lock Screen control / Action Button | Swipe or press, then picker if needed | Yes | Yes | Low once the extension exists | Do |
| Siri / App Shortcut phrase | Speak, then picker if needed | Yes | Yes | Low | Do, free with the intent |
| Shortcuts “When [App] Opens” | One-time Shortcuts setup; then Sunshine foregrounds and may show the picker | Indirect | Indirect | Low code, setup UX | Opt-in only, not default |
| ReplayKit BUE | Equivalent system picker | No | Same | High | Do not |
| Persistent-content-capture entitlement | — | Not on iOS | — | — | Do not |

Live Activities do not keep ScreenCaptureKit alive. They put a one-tap re-entry on the Lock Screen and Dynamic Island after the system recording pill goes away.

A Live Activity tap should open the share-consent picker. Silent resume from `lastFilter` can still run when the app becomes active after unlock and the process is alive.

## Pipeline (2026-09-09 client)

The stream was likely running at display refresh (~60 fps) so the app could keep one JPEG every 30 s. Software throttling in `stream(_:didOutputSampleBuffer:)` does not stop iOS from producing frames.

SHA-256 “unchanged screen” barely helps on full-display capture: the status-bar clock changes every minute, so most samples look new.

The sidecar wrote the JPEG to disk and embedded `imageBase64` of the same bytes.

| Change | Impact | Risk | Notes |
|---|---|---|---|
| Skip Vision POST when unchanged | High (radio) | None | Conflicts with a hard “send every N seconds” requirement. Do not use if every sample must reach the API. |
| Ignore the status bar / cheap perceptual diff | High (CPU) | Low | Same conflict if every sample must be sent. |
| Drop sidecar `imageBase64` | High (flash) | None | Keep the `.jpg` + hash. |
| Single JPEG encode (avoid the >1 MB re-encode path) | Medium | None | 1280 @ q0.75 is usually well under 1 MB. |
| Adaptive interval (30 → 60 → 120 s) | Medium-high | Low | Conflicts with a fixed send cadence. |
| `minimumFrameInterval` | — | Confirmed unavailable on iOS 27 SDK (`API_UNAVAILABLE(ios)`) | Do not set. Software throttle only. |
| `queueDepth = 3` | Medium | Medium | Same spike / retry. |
| Reuse one `CIContext`; do not retain sample buffers across the throttle window | Medium | None | Encoder already reuses a context. |
| `SCScreenshotManager` instead of a live stream | — | Not documented on iOS | No |

Apple's narrative docs mention `minimumFrameInterval` on `SCStreamConfiguration`, but the iOS 27 SDK still marks it `API_UNAVAILABLE(ios)` (confirmed on the 2026-09-09 Codemagic Xcode 27 archive). Software throttle only.

## Product decisions for 1.1.0

- Sample and POST every **5 seconds**. Hard requirement. Do not skip POSTs on an unchanged hash. Disk write may still skip an unchanged hash. (Replaced in 1.2.0, see below.)
- Do not back off the interval for thermal / Low Power in this build. Measure first.
- Persistent Dynamic Island Live Activity: smallest compact circle, trailing side. Tap opens the share-consent picker.
- Sticky On + Control Center / Action Button / Siri resume intent in the same TestFlight, because pipeline builds are not free.

## 1.1.1 follow-up

The Live Activity is the lock-screen status that survives lock. Compact / Lock Screen / expanded island show a white circle while sharing and ⚠️ plus **Resume** when it is not. **Stop** on that surface ends capture in-process (`LiveActivityIntent`, `openAppWhenRun = false`). **Resume** still cannot present `SCContentSharingPicker` from the widget — Apple runs the intent in the app process and the host comes forward only far enough to show the system picker (Home On/Off is hidden).

A second local notification on “sharing disabled” was rejected: tap still opens the app, it is not a persistent status, and every lock would spam. The Live Activity content change is that signal.

API JPEGs are always recompressed to 720 long-edge at q0.4 (1 MB hard cap). Disk captures stay 1280 / q0.75.

## 1.2.0: on-device detection replaces "POST every 5 s"

The 1.1.0 decision "Sample and POST every 5 seconds" is replaced. Frames are still sampled every 5 seconds, but they are classified on the phone and no longer sent to an analyze API.

- Each sample is encoded as a `CGImage` (long edge up to 1280 px) and hashed with a dHash, with the top 6% cropped. If the hash is within Hamming distance 4 of the last analyzed frame, the screen is unchanged and inference is skipped.
- Changed frames run the NSFW model, the Vision classifier, OCR keywords and, when the user has Sensitive Content Warning on, SensitiveContentAnalysis. This runs on a serial detection queue. A frame that arrives while detection is in flight is dropped, so the capture queue never waits on inference.
- Flagged frames of one category within 120 s form one episode. A long session produces one digest event, plus at most one urgent event if the episode escalates.
- Only label events leave the phone: `{id, at, source, category, score, tier}`. A heartbeat `{at, sharing, os, app_version}` goes every 15 minutes. Urgent events are sent immediately.
- Screenshots and OCR text are not stored, logged or sent.

The 1.1 rule "do not skip POSTs on an unchanged hash" no longer applies, because nothing is POSTed per frame. The partner receives labels and a heartbeat, not frames. The trade-off is that the server can no longer audit the frames themselves.

## Will not do in 1.1.0

- ReplayKit Broadcast Upload Extension
- Private picker automation
- Silent-audio keep-alive
- macOS VNC entitlement
- Default-on Shortcuts “when this app opens” automation
- Planning around `BGContinuedProcessingTask`
