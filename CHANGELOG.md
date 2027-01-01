# Changelog: Sunshine apps

Dates are 2026 unless a year is given. New entries go at the top.

## Every client (next build, Jan 1, 2027): only pairs of words count in page and screen text
- **A single listed word in a page's text, an image, a window title or on screen is never reported.** Only a pair
  ("free porn", "porn video", "sex video") is, and still only beside an image scoring 0.30 or more. An explicit word in a
  site's address or typed in a search counts on its own as before, and images are judged as before.
- Root cause (field testing): since 1.7.7 a single word counted beside any image at 0.30, and a busy feed nearly always has
  one, so "porn" in an ordinary post was reported.
- Fix: a single word in text has no support. Pairs of both lists are tried before single words, so one never hides a pair,
  and Safari no longer keeps a single word waiting for an image. `keywords.txt` gains 25 pairs, none with a recovery or news
  sense ("porn addiction", "quit porn"). `keywords.needSupport: false` still turns the whole rule off.
- Files: `Core/Detection/KeywordSupport.swift`, `Core/Detection/keywords*.txt`, `windows/src/core/text.rs` (Android compiles
  it), the two Developer notes, docs.

## Windows (next build, Dec 26): a flagged upload is of the flagged screen only
- **Developer → Upload flagged captures sends the monitor the flag came from, not every monitor.** Root cause: the scan
  kept each monitor's last frame and uploaded all of them, so one that hadn't changed for hours (a monitor that was off)
  went along with an old picture and the other monitor's scores. Now the score carries its monitor's index; a listed word
  in a window's title takes the monitor the window is on. Detection, reports and warnings don't change. The Mac scores and
  uploads each display on its own already; iOS and Android have one screen.
- Files: `windows/src/core/scan.rs`, `windows/src/win/agent.rs`, `android/rust/src/monitor.rs` (the shared type).

## Every client (next build, Dec 24): the age question
- **Sunshine asks for an age group before Sign in: under 13, 13 to 17, or 18 and older.** Under 13 stops there and nothing
  is sent. A teen's reports are the same as an adult's, and start once a parent or guardian confirms as the first partner;
  the partners card says so. In the EU, EEA and UK teens can't join yet. A device that's signed in already isn't asked.
- **iPhone and iPad:** at launch, where the App Store says a law requires it, the store's own age range replaces the
  answer (Declared Age Range). The Mac, Windows and Android apps don't come from a store, so they only ask.
- The sign-in page links the terms and privacy policy, and Settings the terms.
- **Change your age** on the sign-in page goes back to the question, unless the App Store gave the age.
- The server's side is in sunshine-server (`GET /v1/age-rules`, `PUT /v1/age`, `age` and `guardian` in the settings). An
  older self-hosted server takes everyone, as before.
- **Building iOS:** `com.apple.developer.declared-age-range` is a new entitlement, so the App ID needs the capability and
  the app's provisioning profile has to be made again.
- Files: `Core/Sync/AgeGroup.swift`, `App/Sync/StoreAge.swift`, `App/Sync/AgeView.swift`, `App/Sync/AuthSession.swift`,
  `Core/Sync/SunshineAPI.swift`, `App/ContentView.swift`, `mac/Sources/Views/RootView.swift`, `windows/ui/app.js` (Windows
  and Android), `windows/src/core/api.rs` and the two `local_api.rs`.

## iOS (next build, Dec 23): the share shortcut in onboarding, and ask first for everyone
- **App Monitoring is the only list of apps to keep: Sunshine learns which of them the shortcut asks for.** Root cause:
  Screen Time never says which apps were chosen, and the shortcut only knows the name of the app that was opened, so the
  shortcut's own list was a second one, and an answer for each app ("Do you monitor YouTube?", a test build of that day) a
  third. Now an app that was chosen opens on its block screen the first time. Start there hands Sunshine the app's token,
  and the shortcut gives its name (Is Screen Shared's new **App** field) before that and again as the user goes back to the
  app. From then on the shortcut asks as soon as the app opens, and the app is open between shares. For an app that wasn't
  chosen it does nothing. One that was chosen and isn't in the shortcut stays blocked until the user shares: before, all
  apps were open between shares, and only a minute of its use, asked by nobody, showed that it was missing. A name has to
  come twice, so an app opened just before or after isn't taken for the one behind the block screen. Settings →
  Quick-Start Sunshine has a ✓ next to each app that asks. An app chosen with its whole category is asked for as well, but
  stays blocked between shares: iOS only says which category it is. Files: `ScreenTime/CoveredApps.swift` (what it knows is in
  `CoveredAppsState.swift`), `ScreenTime/AskFirst.swift`, `ScreenTime/LockGrace.swift` (`applyShields`),
  `Shared/CaptureLaunch.swift` (`ShieldStart`), `ShieldAction/ShieldActionExtension.swift`,
  `App/AppIntents/SunshineShortcuts.swift`, `App/Onboarding/QuickStartPage.swift`.
- **The block screen says what a Start does for the shortcut** (Dec 24). Root cause: the shortcut runs behind the block
  screen too, but for an app that Sunshine hasn't learned yet it does nothing, so it looked broken (field
  testing). Now the block screen of an app that's in the ready-made shortcut goes
  on "From then on, Sunshine asks right away." until the app is learned, and before the shortcut's first run also what to
  answer when Shortcuts asks for permission. When the shortcut should have run and didn't, it says so and where its switch
  is: once the user has started from a block screen after setting it up, or once an app was used with nobody asked, which
  blocks all of them all day. Files: `ShieldConfig/ShieldConfigurationExtension.swift`, `ShieldConfig/ShortcutApps.txt`,
  `ScreenTime/CoveredAppsState.swift`, `ScreenTime/CoveredApps.swift` (`leftSunshine`), `project.yml`.
- **Settings' App Monitoring says to decide the apps with the accountability partner** (the owner's words). Onboarding's
  page says it in words of its own already. File: `App/Views/SettingsView.swift`.
- **The ready-made shortcut covers 113 popular apps, and adding it takes one tap in Shortcuts, its switch another.** Root
  cause: its setup asked which apps, but such a question takes a single app, and the automation arrived switched off with
  nothing to say so (tried on iOS 27.2). Now the apps are in it and one automation covers them all. The setup page can ask
  for the automation's switch as well, but **Add Shortcut** did nothing there in field testing: an iOS 27 bug that other
  apps' guides describe too (docs/LEARNINGS.md). So the shortcut asks nothing, and turning on its automation is a step of
  its own, which opens Shortcuts' list of automations. Any other app is added from the same list. It goes back to the app
  that was opened whatever the answer. A script writes it, for the next change. Files:
  `scripts/start-sunshine-shortcut.py` (the apps are in `ShieldConfig/ShortcutApps.txt`),
  `App/Onboarding/QuickStartPage.swift`.
- **Onboarding has a page for the shortcut after App Monitoring: Quick-Start Sunshine** (skipped when no apps are
  chosen). It was only in Settings → Share automation, where a new user doesn't look; that page has the new name too.
  Two steps like the Safari page's: add the shortcut, turn on its automation. In each a short film of what to tap plays,
  and the same steps float over Shortcuts, with an arrow from "Return to Sunshine" up to the window's own button in its
  corner (Dec 24, the owner's). Sunshine can't look into Shortcuts, so a step is done once the user is back from there.
  A third step, to open one of the chosen apps as proof, went again: it was confusing and could hold people up (field
  testing). If the shortcut hasn't run by the time the user has started from a block screen, that and the page say so.
  Onboarding counts as complete from this page on, so the shortcut can already ask there: before, Start Sharing did
  nothing until **Begin**. **Not now** leaves things as they are. In Settings the apps are chosen on the page as well,
  and a shortcut that gives no app's name (an older one, or the user's own) has to go before this one comes. Files:
  `App/Onboarding/QuickStartPage.swift`, `App/Onboarding/SetupGuide.swift` and the films beside it,
  `App/Onboarding/FloatingSteps.swift`, `App/ContentView.swift`, `App/Onboarding/StepRow.swift` (`StepCard`).
- **Ask first is on for everyone** (a Developer switch until now). Whoever has the shortcut keeps the monitored apps that
  it asks for open between shares, so they show in search and can notify: Sunshine asks as one opens and blocks them after
  a skipped or ended share. Until the shortcut has asked for the first time they're blocked all day, as before, and again
  once an app was used for a minute with nobody asked. Developer → Fewer steps to share still switches it off. File:
  `ScreenTime/AskFirst.swift`.
- **The last unlock check of a long lock is stopped with the others.** Root cause: it took itself off the list of checks
  first, which left the stop with nothing to do, and iOS counts a window that has ended until it's stopped. Two of them
  could stay, of the 20 an app may have, and then a new block had no room for its watch (only with Developer's lock setting
  that leaves some of the apps open). A test of random days found it. File: `ScreenTime/LockGrace.swift`
  (`unlockCheckFired`).
- **Apple's share card goes away by itself for everyone** once the share is on (16 of 16 times in field testing). File:
  `Core/Capture/CaptureDefaults.swift` (`developerClosePicker`).

## iOS and Mac (next build, Dec 23): a simpler onboarding
The owner's review: a bit cumbersome, unclear what was happening with the Safari setup, and checking both a normal and a
private window more than it needs.
- **The Safari step is two steps with a button each, and one page in Safari confirms it.** Root cause: Open Settings
  landed two pages away from the switches, nothing showed as done until all four steps were, and the proof was a page in a
  normal tab and one in a Private tab, which no app can open. Now **Open Settings** opens Safari's extensions in Settings
  (iOS 26.2's `SFSafariSettings.openExtensionsSettings`), and step 1 is done once Safari says the extension is on
  (`SFSafariExtensionManager.stateOfExtension`). Step 2 is grey until then. Its **Check in Safari** opens a page that
  says "Safari is monitored", or what's still off, and links back. What changed shows once the user is back, so nothing
  moves on the page as they leave it. The extension says itself whether it may run in Private tabs
  (`isAllowedIncognitoAccess`). The Mac has the same two steps, with Safari's Extensions settings. The rules are
  `Core/Capture/SafariSetup.swift`, with tests. The page needs the server's `/safari-check?v=2` (live Dec 23); on an older
  self-hosted server the old page shows, and the check in Sunshine works all the same. For Sunshine's own server it opens
  on freesunshine.app, the address the apps show (`ServerConfig.pagesURL`). Files: `App/Onboarding/SafariSetupPage.swift`,
  `mac/Sources/Views/SafariViews.swift`, `Safari/SafariWebExtensionHandler.swift`, `Safari/Resources/`.
- **A film shows the switches, and the steps float over Settings while the user follows them** (iPhone and iPad). The
  film (12 s, looping, no sound, light and dark) is the real Settings app, with every other extension's row left blank.
  Open Settings puts the steps in a Picture in Picture window, which goes away on the way back. The window follows along
  (Dec 24, the owner's): two steps, the next two as soon as Safari says that the extension is on, and 12 s later "Return to
  Sunshine", with an arrow to the window's own button at its top right, which does that. That one looks like the others:
  all in amber it was odd. With all five steps the window lay over the switches; now it's little more than half as high.
  October's floating guide never showed on an iPhone; this one is an ordinary player on the page (`docs/LEARNINGS.md`,
  "iOS platform"). Settings opens with or without the window, and the log says how it went (`floating-steps`). It needs the
  background mode `audio` (Audio, AirPlay, and Picture in Picture). With Reduce Motion the steps show in the film's place.
  Files: `App/Onboarding/FloatingSteps.swift`, `App/Onboarding/SetupGuide.swift` and the two films beside it.
- **Open Settings can stop on the list of extensions** instead of Sunshine's own page there (field testing; FB21458882),
  so the film and the steps start with "Tap Sunshine". It can also throw with Settings open, which no longer counts as
  Settings not opening.
- **iOS opens Safari's extensions for an app twice a minute and refuses the third** (field testing). Then Open Settings
  goes to Sunshine's own page in Settings, and the floating steps start from there. The next tap tries Safari's extensions
  again.
- **Permissions: one Continue asks for both** (Screen Time, then notifications) and goes on, whatever was chosen. Each had
  its own button above the page's.
- **Nothing asks for Sensitive Content Warning any more** (onboarding's third permission and a card in Settings). Root
  cause: it sent people to the Settings app for Apple's nudity check, which hasn't counted since 1.7.13
  (`Detector.sensitiveCounts`).
- **Home and Settings show Safari monitoring as Not Active as soon as the extension is off** in Safari. It took a day
  without a page before.
- **Developer → See onboarding again** shows the pages without signing out or telling anyone.

## iOS (next build, Dec 23): a ready-made shortcut
- **Settings → Share automation adds the shortcut that asks to share when a monitored app opens.** It was six steps by
  hand, once for each app, and Shortcuts on iOS 27 no longer looks as they said. Now that a shared shortcut brings its
  automation along (iOS 27), **Add to Shortcuts** opens a ready-made one for all the apps: choose them when Shortcuts asks,
  turn the automation on, tap Add Shortcut. Sunshine can't read the names of the monitored apps or hand them to
  Shortcuts, so the page draws them, to choose the same ones. Its steps are checked off once the shortcut has asked, with
  when it last did: `shortcutAskedAt`, or ask first's own record while that's on, which is forgotten when the automation
  goes missing. The page is Quick-Start Sunshine now (above). Files: `App/ScreenCaptureManager.swift`
  (`shortcutStartSharing`), `Core/Capture/CaptureDefaults.swift`.
- **After a cancelled prompt the shortcut goes back to the app and its block screen.** Root cause: Start Sharing has to
  bring Sunshine forward for Apple's prompt, and going back to the app is opening it, which runs the automation again: the
  prompt came back after 2 s, so the shortcut opened Sunshine instead. Fix: Is Screen Shared also says yes for 5 s after a
  skipped Start Sharing, so that run does nothing. Files: `Shared/CaptureLaunch.swift` (`shareJustSkipped`),
  `App/AppIntents/SunshineShortcuts.swift`, `App/ScreenCaptureManager.swift`.
- **Ask first watches the time on a block screen in a block all day too**, which only the automation ends. Without it a test
  of whether Screen Time counts that time said nothing (field testing). File: `ScreenTime/AskFirst.swift`.

## iOS (next build, Dec 22): fewer steps to share. Ask first, block if skipped (a Developer switch)
The owner's review of the start of a share: open a blocked app, open Sunshine, tap share, tap Share Entire Screen, tap
away Apple's card, go back. And blocking the apps all day hides them from Spotlight and silences their notifications.
- **Ask first** (Developer → Fewer steps to share, off by default; `ScreenTime/AskFirst.swift`). Root cause: the block
  itself has those side effects, not the Screen Time permission, and it's up whenever the share is off. With the switch
  on nothing is blocked at rest. The user's Shortcuts automation runs Start Sharing when a monitored app opens; the apps
  are blocked from there, before the prompt, until the share starts, and for 5 minutes if it's skipped. The same after
  a share ends. If the 5 minutes run out with the phone locked, the apps open while it stays locked (notifications,
  audio) and are blocked for 2 more minutes after the unlock, because an unlock into the app that was in front doesn't
  always run the automation. It fails closed: blocked all day until Start Sharing (or Check Monitoring) has run on the
  phone, and again once Screen Time counts 60 s of the apps' use at rest that nobody was asked about, as when the
  automation is switched off. Websites picked one by one stay blocked. Log lines `ask-first`.
- **How long a block lasts is a choice in Developer** (**Blocked for**: 1, 2, 5, 10 or 15 minutes; 5 by default, 15 in
  the first test build), from the next block on. The length is what sitting a block out costs: an app left in front
  behind its block screen opens with nobody asked when the block ends, for the minute Screen Time takes to count. Done
  over and over that's about 4 minutes an hour with 15 minute blocks, 10 with 5 and 20 with 2.
- **15 s of use nobody was asked about are enough, if iOS counts that finely** (3 minutes an hour instead of 10, with 5
  minute blocks). Beside the 60 s event, which comes, the watch at rest has one for 15 s, which nobody has seen yet. It
  can only be sooner: refused, never sent, sent too early or with Safari in front, the 60 s one decides as before
  (`use-reached after= event=15s|60s`).
- **A block lasts while somebody is on the block screen and ends 90 s after they leave, on an iPhone that can tell.**
  Every next opening asks, so only a block somebody may be sitting out has to last. The sign is Screen Time counting the
  time on a block screen as use of the app, which a developer reports and nobody here has seen yet. So nothing changes
  until this iPhone has done it once (`block-use … still-there`; Developer shows **Time on a block screen**), and until
  then a block has the chosen length. The block screen can't say that it's up: Apple's sandbox drops what its extension
  writes to the log and to the App Group's defaults (field testing). In case that time isn't counted, a minute of any
  app at all during a block is logged too (`block-any-use`): it could say that the user has left. Nothing acts on it.
- **A minute of use counted at once isn't use.** Root cause: the watch's events came 0.2 s after they were armed, as a
  block began with the app in front, so they had counted the day's earlier use although `includesPastActivity` is false
  (field testing, twice). In a block that used up the sign above; as a block ends, it would have blocked the apps all
  day. Fix: the use is counted again, up to 4 times in a row (`too-soon`), a second later each time: counted again right
  away it came at once all 5 times within 0.35 s (field testing).
- **The block screen's Start opens Sunshine** on the share prompt. Root cause: a shield extension couldn't open its app,
  so Start posted a notification to tap, which took about 3 s to show and needed notifications allowed. Fix: iOS 26.5's
  `ShieldActionResponse.openParentalControlsApp`; the press goes through the App Group (`ShieldStart.press`,
  `takePress`), since iOS tells the app nothing. Sunshine is open 0.1 s after the press and the share on about 2 s after
  it (field testing, twice). The Permissions page's line on notifications now says what they're for. On an iPad with
  Sunshine already on screen in Split View the press isn't noticed (ROADMAP).
- **Developer → Put Apple's share card away** (off by default): the picker is made inactive once the share is on, to
  save the tap that closes its card. iOS keeps the share going (field testing, 16 of 16).
- **Unlocked soon after a lock, the app that was in front is blocked at once** (every build, not only with ask first on).
  Root cause: iOS tells only a running app of an unlock, and froze Sunshine as soon as the lock was handled. The
  automation didn't run either: it does at an unlock after most longer locks, and rarely after a short one (field
  testing). So the first to notice was the check 30 s after the lock: blocked after 32 s. Fix: a background task keeps
  Sunshine awake for as long as iOS allows, about 30 s (`ScreenCaptureManager.pauseForLock`), and the checks after that
  are 10 s apart until a minute into the lock. Unlocked 5 s after a lock, Sunshine heard it at once (field testing); the
  automation ran too, and the apps were blocked after 1.6 s.
- **After a longer one it's blocked within about 45 s** (every build). Root cause: past the first 3 minutes the checks
  Sunshine arms at the lock are 1 to 5 minutes apart, and the extension chained more only after the last, at 15 minutes.
  What should catch the rest, the backstop on the apps' use, ran on a Screen Time schedule whose event never came (field
  testing, armed since Dec 11). Fix: the extension chains a check every 30 s from the first on, and the backstop runs on
  the share's backstop's schedule, whose event came 162 times. Reached while the phone is locked it never shields, which
  would stop the audio the grace is for (`lock-backstop threshold-locked`). The checks went on for a lock of over an
  hour, and the apps were blocked 17 to 48 s after the unlock (field testing).
- **A block that ran out just before an unlock counts as run out while locked** (ask first). Root cause: iOS can hold the
  end of a block back until the phone is unlocked. One came 62 s late, with the phone unlocked (field testing), and up to
  90 s late passed for an end with the phone in use, so the apps opened at the unlock: also one left in front behind its
  block screen, with nobody asked. Fix: with the phone in use the ends come at most 3 s late, so one more than 10 s late
  blocks for the 2 minutes after the unlock (`lateSeconds`).
- **A look at the lock screen doesn't stop the audio** (every build). Root cause: Face ID may unlock the phone with no
  swipe up, and the file that tells the extension so can still be read for about 10 s after a lock. A check in that time
  took a glance for an unlock, and with one every 30 s about every second glance would have. Fix: a check shields only if
  another, 15 s later, finds the phone unlocked too (`lock-unlock-check unlocked`; twice in the first evening the next
  one found it locked again), and Sunshine itself, in the first half minute, waits 10 s while other audio is on
  (`lock-wake … audio=1`). Whether iOS reports that audio with the phone locked is logged 20 s into a lock (`lock-wait
  audio=`). Files: `ScreenTime/LockGrace.swift`, `App/ScreenCaptureManager.swift`.
- The log's first line says which version and build wrote it (`log-start version= build=`; iOS and Mac), as on Windows and
  Android.
- **Checks:** the Linux harness now compiles the Screen Time extensions as Xcode does and runs the whole of the apps'
  blocking on a pretend phone (`scripts/linux-typecheck/tests/AskFirst`), whose timers come as late as field testing has
  seen: each case, then 60 phones doing anything in any order. The most use nobody was asked about was 178 s, over 660
  such phones. `lock-log-summary.py` reads the new lines.
- iOS only: no other client blocks apps. In use on a phone for a day and an evening (field testing, Dec 22 and
  23): one tap to share, on about 2 s after the app is opened, and a block after every lock and every stopped share.

## 0.3.5 (Dec 23: Mac build 16, Windows, and Android versionCode 10)
Built from 2dc2e32 and published on freesunshine.app. It has the entries below that name the Mac, Windows, Android or
every client, down to 0.3.4: the second look 5 s after the first, the head (logged only), Upload flagged captures, and
Freepik's suggestive part. Release notes: `docs/releases/0.3.5.md`.

## Every client (Dec 18): the second look
- **The second look is 5 s after the first, on every client (Dec 18).** Root cause: iOS reported a shirtless man on
  screen about 4 s (field testing): screen share held the first capture and confirmed it with a capture 4.1 s later,
  and any flagged capture inside the window could confirm, however soon. Fix: a held capture is confirmed only by a
  flagged capture at least 5 s after the first of its run (`CaptureConfirm.secondLookSeconds`, `confirm::RECHECK_MS`,
  0.25 s slack for clocks); a flagged capture sooner stays held and a clean one still drops the hold. The recheck
  after a hold moves from 4 s to 5 s on iOS, the Mac, Windows and Android, and Safari's second look (`HOLD_MS`,
  `SafariReport.holdLookSeconds`) from 4 s to 5 s. Files: `Core/Detection/CaptureConfirm.swift`,
  `Core/Capture/CaptureIDs.swift`, `Core/Capture/SafariReport.swift`, `Safari/Resources/content.js`,
  `windows/src/core/confirm.rs`, the Developer notes, the Linux and Safari harness tests.
- **A run that rises to Urgent reports at concerning while Urgent is checked (Dec 18).** Root cause: a capture at
  Urgent that confirmed a held concerning one was itself held for its own Urgent second look, and reported nothing;
  gone by that look, nothing was reported at all, though two looks 5 s apart had seen concerning content. Fix: it now
  reports at concerning (just under Urgent) at once and stays held for Urgent; Urgent again 5 s later raises the
  episode. Safari already reported the lower of its two looks. Files: `Core/Detection/CaptureConfirm.swift`,
  `windows/src/core/confirm.rs` and their tests.

## Every client (next builds, Dec 21): the head, a second opinion on every flag, logged first
A small network on Freepik's own 768 features (the head, `freepik-head` slot) says how likely a picture is to sit on each
rung of the content ladder. In evals on stills, dropping the flags it disagrees with removed most false alarms on
Windows and Android and few on iOS, so it goes out watching first.
- **Always, where it's installed:** its verdict is logged on every picture Freepik looked at (`head=` the six
  probabilities, `head-score=`, `head-cut=`, `head-says=keep|drop|bypass|quiet`) and goes with an uploaded flagged
  capture (`head_rungs`, `head_score`, `head_cut`, `head_says`, and Freepik's and Marqo's own scores). Detection is as before.
- **Developer → Head can drop flags** (off by default; the tuning's `stage2.headVeto`, `safari.headVeto`): a flag it
  would drop isn't reported (`dropped=`, `head-dropped`), but is still uploaded when uploads are on. Medium and High only. Never a listed word, never
  a picture both Freepik's score and Marqo put at Urgent, and never without a verdict (no head, no features, MobileNet,
  a picture Freepik didn't look at, custom cut-offs).
- **Developer → Head under Marqo's floor** (iOS and Mac, off by default): where `stage2.skipUnderFloor` skips Freepik,
  Freepik and the head look anyway from Marqo 0.15 and log what they'd say (`head-floor`; what they'd report is uploaded
  as channel `screen-floor`). Reports don't change. Windows and Android run Freepik from Marqo 0.15 already.
- **No app update for a new head:** the file (`scripts/pack-head.py`) carries its version and cuts. The cuts can be moved
  by the tuning (`stage2.headMedium`, `headHigh`, and the same under `safari`).
- **Freepik with its features:** the same weights with a second output (`scripts/export-freepik-features-coreml.py`,
  `windows/scripts/freepik-features-onnx.py`), asked for with `features=1`. The server offers it and the head to
  developer accounts only for now, so nobody else downloads Freepik again.
- Code: `Core/Detection/FreepikHead.swift`, `FreepikLook.swift`, `FrameScorer.judgeHead`, the Safari handler's
  `classify`; `windows/src/core/head.rs`, `Scanner::judge` (Windows and Android). The same test head and numbers on both sides.

## Every client (next builds, Dec 21): Developer → Upload flagged captures
The owner missed a false alarm's notification on iOS and had no screenshot to look at. New switch in Settings →
Developer → Tools, off by default, on iOS, the Mac, Windows and Android: each capture that reaches Concerning (before
the two-captures rule, so held ones too) is sent as a JPEG with its scores to `POST /v1/dev/captures`, at most one a
channel every 10 seconds. Screen share and the Mac send the frame as scored (`FrameScorer`), Safari the picture or video
frame it scored with its address (`SafariWebExtensionHandler.classify`), Windows and Android every screen of the
flagged scan (`core::flagged`, `Scanner::keep_frames`, JPEG via the jpeg-encoder crate). The server stores them only
for accounts in `DEVELOPER_EMAILS` and refuses everyone else's (403), so for users a screenshot still never leaves the
device. Log lines `flagged-upload-ok|failed|skipped`. Not tuning: Reset tuning keeps it.

## Windows and Android (next build, Dec 18): Freepik's suggestive part can need support
The eval loop (feature cache, Dec 18) found that Freepik's P(low), counted with neither stage-1 model's support, raised
30 of 32 neutral reports and all men-in-swimwear reports at Medium; retraining the add-on can't move them. New tuning
field `stage2.lowNeedsSupport` (0 to 1, off by default): P(low) counts only when the add-on's highest output or Marqo on
the same region reaches it (`Cuts::low_needs_support`, `Cuts::scored`). Replayed at 0.30 on the eval: neutral reports at
Medium 32 to 15, swimwear held. Off until the live tuning sets it. iOS and Mac don't count P(low) on screen share or in
Safari, so they need no change.

## iOS (next build, Dec 21): a share that goes silent shields the apps again
The owner's log: frames stopped at 15:27 with no stop (Sunshine frozen with the share still marked on, most likely at
a lock), and the apps stayed open for 48 minutes until Sunshine was opened; the share backstop's use event never came.
Fix: a time check (`ShareBackstop.pushCheck`/`checkFired`). While frames come, the app keeps a Screen Time window
ending 60 s out, pushed forward every 20 s. If Sunshine stops pushing, the window's end wakes the extension: a
heartbeat under 120 s or a locked phone (the protected-file probe) chains another check 30 s on under the other name;
otherwise the share is marked off and the shields go up. Log lines `share-backstop check`. iOS only.

## iOS (next build, Dec 20): unlocking into a blocked app shields it within 30 s
The owner's test of 1.7.15 (91): locked with YouTube playing (the audio went on, as it should), unlocked straight into
YouTube, and it played on unshielded for 2 minutes until Sunshine was opened. Root cause: Sunshine is frozen through a
lock, and nothing woke it at the unlock; the backstop counts use of the open apps, and Screen Time never delivered its
60 s event. Fix: a lock grace also arms an unlock check (`LockGrace.armUnlockCheck`), a Screen Time window that ends
30 s later (it starts in the past, since Screen Time wants 15 minutes). Its end wakes the monitor extension
(`unlockCheckFired`): still locked (the protected-file probe), it watches 30 s more; unlocked, it ends the grace and
shields. Log lines `lock-unlock-check`. iOS only (no lock grace elsewhere).
- **Longer locks (Dec 20, later).** The owner's log: the first check at 34 s found the phone locked and re-armed under
  the same name from the extension, and that window never ended; the apps stayed open for 2 h 24 m. The app now arms
  twelve checks at the grace's start (30 s to 15 min), and past the last the extension chains checks under two names
  in turn, never the one that just ended.

## iOS (next build, Dec 18): a stop from outside Sunshine shields the apps again
The owner's report and log (1.7.15): stopping the share from Control Center or the red pill left the blocked apps open,
once for 6 h 40 m. Root cause: iOS froze Sunshine about 40 ms after the stop, partway through its stop handling.
Since 1.7.13 a -3817 stop first opens the apps for a possible lock grace and then waits for the lock signal, so a
freeze at the wrong line left a grace on with no Screen Time backstop armed, and the share's backstop can't shield
while a grace is on. A lock whose signal came a moment before the stop was also reported as a deliberate stop.
- **Background time first** (`ScreenCaptureManager.stream(_:didStopWithError:)`): asked for on the delegate's queue,
  before the hop to main. `stream-stopped` logs `bg-task`, `bg-left` and `delay-ms`.
- **Backstop before the grace** (`LockGrace.begin`): the grace's backstop is armed before the apps open, and no
  backstop means no grace. The share backstop ends a grace that has none (`ShareBackstop.fired`), which covers Hold.
- **A lock signal up to 2 s before the stop counts** (`protected-data-first`), and the stop-or-lock wait is 5 s, not
  20 s: every lock in the field logs signalled within 0.3 s.
- iOS only: Mac, Windows and Android have no lock grace, so there is no parity change.

## 0.3.4 (Dec 18: Mac, Windows and Android)
- **Android 0.3.4 (versionCode 9).** Catches Android up with main: the dark dune icon, the Home layout it shares with
  Windows (Screen monitoring's card alone, no Shield), the lost sign-in prompt and the sync retries.
- **Mac: Sunshine Shield (Dec 18, parity with Windows).** `mac/Sources/Shield/`: a picture at urgent (before the
  second look, never words alone) covers every screen and Space with a window that takes focus and mutes every output
  device through Core Audio (unmuted at the next launch if Sunshine stopped with it up). Close Shield once two clean
  captures of a changing screen pass, Quit / Force Quit an app, Open Activity Monitor (in place of Task Manager),
  False Alarm. The cover is Sunshine's own window, which the capture already leaves out. `FrameScorer` gained optional
  `ShieldHooks` (nil on iOS); events seen under the cover go out at digest with `shielded`. Home has the Shield card
  (switch at the card's right edge), Settings its card, Developer a test button; the menu bar shows the small Shield
  (filled while monitoring). The Mac icon follows light and dark on macOS 26 (`mac/AppIcon.icon`); macOS 15 gets
  its light (cream) version, since Xcode builds the older icon from the `.icon` (the owner chose that).
- **Mac 0.3.3 lost its sign-in (Dec 18).** Root cause: the first Mac build signed on the owner's Mac was exported with
  no provisioning profile, so it lacked the app-ID entitlement that the data-protection keychain (App Group access
  group, `Core/Sync/Keychain.swift`) needs: it couldn't read the token 0.3.2 saved or store a new one ("Sign-in didn't
  complete"). Fix: two Developer ID profiles named in the export options, and the build script stops unless the app
  and the Safari extension each embed a profile and the app-ID entitlement. Files: the local build scripts; version
  0.3.4 (`mac/project.yml`).
- **Windows: the Shield switch lines up with the badges, and Sunshine.exe has the icon.** Home's Shield card stretched
  its text column with an inline style, which the settings page's Content-Security-Policy (`style-src 'self'`) blocks,
  so the switch sat where the description ended. It is a class now (`.hero .grow`); keep layout out of `style`
  attributes there. `build.rs` embeds `assets/app-icon.ico` in Sunshine.exe (Windows hosts only, `winresource`).
- **Windows: Sunshine Shield after the owner's Dec 18 test.** While the cover is up it has the foreground, so the
  scan read the cover's own title instead of the page under it: a test cover over a "dogs" search said the content had
  passed after two scans, then went straight back up when closed. The scan now reads the top window of another app
  under the cover (`system::foreground`), so the cover waits for that page to go. The buttons answer the mouse (a
  shade, a darker outline and the hand cursor), and "Closing…" sits where the app's Close button was. The card is centred, no longer a little above the middle.
  The heading breaks before "on your screen". Home shows Screen monitoring's card, then a Sunshine Shield card with
  the Shield mark (grey while off) and its switch, "Automatically block the screen when content is detected."
  Settings keeps its Sunshine Shield card; Android, which has no Shield, shows the monitoring card alone.
- **The dune Shield is Sunshine's icon (Dec 18, the owner's pick).** A sand-amber shield with a cream outline and a
  white sun. The app icons default to its dark version, on a dark grey with a warm glow (the owner, Dec 18): Android
  and Windows always (`windows/assets/app-icon.svg` is the source; Mac: see the Mac Shield entry above), and iOS follows the system, the cream
  version in light mode and the dark one in dark mode (`AppIcon-Dark.png`, a luminosity appearance). Also the
  Shield cover's mark, Home's mark (`windows/ui/shield.svg`), and on Windows a small Shield
  (`core::shield::small_icon_rgba`) for the tray and settings window, the shield's colour showing the tray's status:
  sand when on or paused, coral when Sunshine can't see the screen, grey when signed out.
- **Windows: Sunshine Shield redesign (Dec 17, after the owner's first test).** The cover now looks like the landing
  page: a rounded card on the cream page (the grey one in dark mode, following Windows' app mode and its changes), the
  owner's Shield mark (a green shield with an amber sun; `core::shield::mark`), amber pill buttons and outlined ones,
  and the open apps in rounded rows. Shapes are drawn antialiased with Direct2D into an offscreen bitmap (no flicker
  on the counter's repaint), text with GDI ClearType; square GDI boxes if Direct2D can't start
  (`shield-d2d-unavailable`). Test mode's dog never fired in the owner's test: Windows sees only the word "dog" or
  example.com (in a title or on screen), not dog photos (ROADMAP Windows item 5; the owner kept words only). The log
  now says `test-mode on|off`. In the owner's second test a dog hit came 11 s after he closed a Developer test cover, so
  `shieldWindowMinutes` held the shield down: a test cover no longer starts that window.
- **Windows: Sunshine Shield card, one size (Dec 17, the owner).** The open apps are always listed (no Close an App
  toggle; refreshed every 5 s unless one is closing), in a box at most 5 rows tall that scrolls (mouse wheel, arrow
  keys, Page Up/Down) with a thin scroll bar, so the card never changes size. False Alarm's question takes the
  counter's place while it asks.
- **Test mode reaches only the user (Dec 17, every client; server Dec 17).** The owner: "test email to the user only,
  not in flagged events". A test alert's urgent email goes to the user's own address, never to partners; test events
  are left out of the partners' report and the Reports list. The test-mode footnote on iOS, Mac and Windows (and
  Android, which shows `windows/ui`) says so.
- **Windows: Sunshine Shield (Dec 17, off by default; the owner's design and words).** Settings → Sunshine Shield.
  When a scan sees a picture or video at urgent (never words alone), before its second look, Sunshine covers every
  monitor with an always-on-top window that takes focus and mutes every output device (`win/shield.rs`). The cover shows the sun and a shield,
  "Sunshine is blocking the content on your screen", and a seconds counter "waiting for explicit content to pass,
  then you can close this shield". The scan looks every 2 s behind the cover (left out of capture,
  `WDA_EXCLUDEFROMCAPTURE`); after two clean scans of a changing screen (`core::shield::Watch`: a covered browser stops
  drawing and DRM video captures black, so a frozen frame proves nothing) it offers Close Shield. Close an App lists
  the open apps by program name (never a title): a polite close, then Force close after 3 s, an admin app says to use
  Task Manager (Open Task Manager, Ctrl+Shift+Esc); once one has closed, Close Shield is offered. False Alarm asks to
  confirm, closes the cover, and marks the alerts it covered as false alarms on the server after they sync
  (`POST /v1/reports/:id/false-alarm`). Alerts seen while it's up go out at digest level with `shielded: true`, and the
  report adds "Sunshine Shield automatically blocked all screens and audio during this event, but we still recommend
  you check in with [name]" (server Dec 17). Once closed, monitoring goes on as a new episode, so what's still on
  screen is a normal alert, and the cover doesn't go up again for the tuning's `shieldWindowMinutes` (5 by default).
  An exclusive full-screen game is minimised first (`QUNS_RUNNING_D3D_FULL_SCREEN`). Muted devices are kept in state
  and unmuted at the next start after a crash. Keys never act unless a button was chosen with Tab; Alt+F4 does
  nothing. Test mode's dog and Developer → Raise Sunshine Shield now put up a test cover that marks nothing. Log:
  `shield-asked`, `shield-up`, `shield-passed`, `shield-down reason=closed|false-alarm secs= alerts=`, `shield-close`,
  `shield-force-close`, `shield-task-manager` (counts only). Parity: Windows first, to test over a few days (the
  owner); Mac, Android and iOS are gaps in `docs/ROADMAP.md`.
- **iOS: the lock grace's backstop can't be switched off (Dec 16).** The owner's report: a lock ended the share
  (-3817), and afterwards the blocked apps stayed open while sharing was off until Sunshine was opened. The grace (All
  open) had begun with the backstop switched off in Developer, and the unlock didn't wake Sunshine, so nothing put the
  shields back. The backstop (`LockGrace.armBackstop`) is now always armed in All open and Picked; Developer keeps only
  its length. Parity: iOS only, the other clients have no app shields to lift at a lock.
- **Lost sign-ins (all clients, Dec 16):** a Mac keychain reset took Sunshine's token, and after signing back in the
  Mac stayed on Home with monitoring off until the next launch.
  - **Mac:** signing in from the window starts monitoring again when setup was done (`AppModel.signedIn`), not only at
    launch or the end of setup.
  - **Every client:** a refused token (a 401) is now a lost sign-in, not a sign-out: setup and the queued events stay,
    so signing back in goes straight back to monitoring. Settings → Sign out still clears both. A notification says
    "Sunshine is signed out · Sign in again to keep monitoring on" and the window opens on Sign in (iOS and Mac
    `SignInNotice`, Windows' tray notification, an Android toast). A launch that finds the token gone after setup says
    the same.
  - **Every client** also tells the server, by its install ID and without a token (`POST /v1/devices/lost-sign-in`,
    server Dec 16), so partners hear of a lost sign-in as they do of a sign-out from Settings. The notification never
    mentions how long that takes (the owner, Dec 16).
  - **Mac:** the install ID has a copy in the App Group's defaults, so a keychain reset keeps the Mac's row on the
    server instead of adding a second Mac. Not on iOS (defaults go into backups, so a restored new phone would take the
    old one's row); Windows and Android derive theirs from the machine.
- **Eval tooling (no app change):** `eval_summary --tuning <file>` scores blind-eval results with a server tuning file
  as the Windows scan reads it, and `--tiers <out.jsonl>` writes each image's tier per level. The summary now takes
  each level's tier at the cut-offs the scan scores at: High's 0.60 / 0.80, not its preset 0.45, so earlier summaries
  overstated what High reports between 0.45 and 0.60.
- **Settings → Automatic updates** on the Mac and Windows, on by default (`docs/UPDATES.md`). Turning it off keeps
  monitoring running and isn't reported to partners.
- **Mac:** the first update check waits 3 minutes after launch, as Windows does. 0.3.2's first field test missed its
  check: the Mac opened Sunshine at login before the network was up, and the failed check waited 6 hours.
- **Mac and Windows:** a failed update check or download is tried again after 10 minutes instead of 6 hours.
- **iOS and Mac:** a sync that fails (offline at launch, say) is tried again after 1, 2, 4 and 8 minutes before the
  15-minute timer takes over, and Home says "Not synced yet · retrying soon" meanwhile (Windows shows the same line).

## Mac, Windows and Android 0.3.2 (Dec 14): the website's address for Sunshine's server
- Where the apps show Sunshine's own server (sign-in, Settings → Account, Diagnostics), they show `freesunshine.app`
  instead of `sunshine.graftedsoftware.com` (`ServerConfig.displayAddress`, `shownAddress` in the Windows/Android UI).
  The API stays on `sunshine.graftedsoftware.com`; a self-hosted server still shows its own address. iOS has the same
  change for its next build.
- **Mac: Diagnostics and Developer pages** (Settings), as iOS and Windows have: Diagnostics with the console log
  (refresh, share, clear) for everyone; Developer for accounts the server marks `developer`, with the last scored
  snapshot, the server's tuning (Sync now, the JSON), the cut-off and episode-window overrides, "a listed word needs
  support", Reset episodes, Send report now and Reset tuning. iOS's screen share, Safari pipeline and Screen Time
  settings aren't on the Mac.
- The first version 0.3.1 installs take as an automatic update.

## Mac, Windows and Android 0.3.1 (Dec 14): automatic updates, one version, no intro
- **Automatic updates on the Mac and Windows** (`docs/UPDATES.md`). Mac: Sparkle 2 reads a signed appcast and installs
  at once, without the Quit prompt or a partner email. Windows: the agent reads a signed manifest every 6 hours,
  downloads the newer installer, checks its SHA-256 and runs it silently; the installer restarts the old agent if an
  update fails. Both fetch `https://freesunshine.app/updates/` with no identifiers, and one Ed25519 key signs both
  feeds (`scripts/publish-update.py`). Android updates through its store, so it has none (not a detection parity gap).
- **One beta version:** Mac (was 0.1.1), Windows (0.1.0-beta.16) and Android (0.1.0-beta.5, versionCode 6) are all
  0.3.1. Windows and Android keep the Developer page on any 0.x version, since 0.3.1 has no `-beta` suffix.
- **No intro screen** on iOS, Mac, Windows and Android: the sunrise with "sunshine" / "let the light in" and Begin is
  gone, and a new install opens on Sign in. On iOS the first guided page has no back button, since nothing is before
  it once signed in. iOS keeps `WelcomeView` for screenshot mode only; the Mac no longer compiles the sunrise. iOS
  ships it in its next TestFlight build.
- Sparkle's license is in `Core/Licenses/ThirdPartyNotices.txt` and `NOTICE`.

## iOS 1.7.15 (Dec 13): a blocked category no longer blocks its websites in Safari
The owner's report: with X blocked, x.com was blocked in Safari too whenever the share was off. Safari has its own
monitoring (the extension), so its websites shouldn't depend on the share. The share guard wasn't the cause: the shields
set `webDomainCategories` from the chosen categories, so a chosen category (Social) shielded its websites as well.
- **Categories shield apps only** (`LockGrace.applyShields`): `webDomainCategories` is always nil. Websites picked one by
  one in the picker still shield, since the user chose them.
- **The block screen logs the websites it covers** (`shield-web category= domain=`): iOS is reported to shield an app's
  own website when the app is shielded (Apple forums 771947), which no API turns off. If x.com is still blocked with
  only the X app chosen, the log shows it. Mac, Windows and Android don't shield websites, so there is no parity change.

## iOS 1.7.14 (Dec 12): App Review fixes
App Review's notes on 1.7.13 (81) and an audit against the guidelines after them. Sign-in stays required (answered in
the review reply); account-less use is planned in case Apple asks again (ROADMAP).
- **5.1.1(iv):** the Permissions page's buttons say Continue (Screen Time, Notifications) and Open Settings (Sensitive
  Content Warning), never Allow.
- **4.5.4 and 5.1.1(iv):** every permission is optional. The page's Continue works whatever was chosen; Home no longer
  asks for notifications on open. Safari and Blocked apps offer Not now until they're done (Home and Settings finish
  them later).
- **Block screen without notifications:** its Start works through a notification, so the app keeps the notification
  state in the App Group (`ShieldStart.notificationsAllowed`) and, when they're off, the block screen says "Open
  Sunshine and start monitoring to open this app." ShieldConfig now compiles `Shared/CaptureLaunch.swift`.
- **3.1.1:** Settings' Privacy and Support links add `?from=app`; the website hides Donate, Pricing, Self-host and Home
  there (sunshine-server, same day).
- **Mac (parity):** the Permissions page's buttons say Continue, Screen Recording is optional (Not now), and Home's
  button says Turn On Screen Recording. Windows has no permission prompts.

## iOS 1.7.13 (new build, Dec 11, later): the backstop no longer fires at the lock
The owner's test of build 82: audio from an app that was already playing in the background went on, but with YouTube in
front at the lock it stopped a few seconds later, when a shield went up. With the backstop off it played on, so the
lock grace's backstop was firing seconds after it was armed. Its Screen Time interval started at midnight, and Screen
Time counted the day's earlier use despite `includesPastActivity: false`. A shield doesn't stop an app already playing
in the background (field log 14), but it does stop the app that was in front.
- **The interval starts at the lock** (`LockGrace.armBackstop`), or at midnight when under 16 minutes of the day are left
  (Screen Time wants 15). Logs `lock-backstop armed … from-now=1`.
- **An early fire is caught** (`LockGrace.backstopFired`): a threshold reached sooner than its own length after the arm
  can't be real use, so the backstop watches again from now (`lock-backstop threshold-early after-arm= rearm=`), up to
  3 times per grace, then shields as before.
- Known gap, unchanged: unlocking straight into an open app leaves it unshielded until the backstop's use
  (`lockGrace.backstopSeconds`, 60 s) or until Sunshine runs.

## iOS 1.7.13 (next build, Dec 11): the share prompt can be left without getting stuck
The owner's test on build 82: Sunshine opened with the share prompt (sharing was still wanted from before), and after
switching away without choosing, he came back to the "Choose what to share" backdrop with no prompt and no way to
Settings. Root cause: iOS takes the prompt down when the app leaves, without a cancel callback, so the state stayed
`starting` (which shows only the backdrop) until the 90 s picker timeout, and the timer doesn't run in the background.
- **Leaving ends the attempt** (`ScreenCaptureManager.appDidEnterBackground`, log `picker-left`): `starting` with no
  stream yet goes back to idle. Sharing is still wanted, so the prompt opens again the next time Sunshine is in front,
  as at a launch; Cancel there, as before, stops asking.
- **"Not now" on the backdrop** (`declineShareConsent`, log `share-not-now`): a way out whenever the backdrop is up
  without a prompt over it. Same as a cancel: Home shows, and Home's switch turns sharing on again.
- Files: `App/ScreenCaptureManager.swift`, `App/ContentView.swift`.
- **Parity:** iOS only. The Mac takes stills with no share prompt; Windows and Android have none either.

## iOS 1.7.13 (new build, Dec 11): background audio keeps playing through a lock
The owner's test: with the lock grace on All open, a video playing in a monitored app paused the moment the phone
locked, and the block screen was waiting at unlock. On iOS 27 a lock ends the share with -3817 (userStopped), the code
Control Center uses, so the app shielded at once and only began the grace once the lock signal told the two apart
(1.7.3). That moment of shield was enough to pause the audio, which doesn't come back by itself.
- **No shield before a lock is told apart** (`ScreenCaptureManager.beginGraceWhileTellingApart`): with a grace mode on,
  a passcode and a share choice, a -3817 stop begins the grace at once and the share goes to paused, not interrupted.
  A lock then carries on as before (`pauseForLock` keeps the grace it finds). A deliberate stop (no lock signal within
  the 20 s window, or Sunshine back in front first) ends the grace, shields and reports "off" as before. Known cost: a
  Control Center stop leaves the monitored apps open for up to that window.
- **All open by default** (`LockGrace.defaultMode`; the owner's call, Dec 11): every user's monitored apps stay open
  through a lock until Sunshine runs again, the Check Monitoring shortcut runs or the backstop fires (1 min of use).
  Developer → Lock and background audio still overrides it on the device.
- **Server tuning** (`lockGrace.mode`: `off`, `hold`, `all`, `picked`; `lockGrace.backstopSeconds`: 15, 30, 60, 120,
  300 or 900), read straight from the App Group by `LockGrace`, so the ActivityMonitor extension sees it too. Server
  README "Detection tuning".
- **Parity:** iOS only. Windows, the Mac and Android have no app shields to lift at a lock.

## Windows 0.1.0-beta.16 (Dec 10)
The program is `Sunshine.exe` now, so Task Manager and Startup apps say Sunshine instead of `soulair.exe` (the cargo
bin is `sunshine`; the library crate keeps its name). An update from an older install upgrades in place: the installer
stops the old `Soulair.exe` agent, removes it and `soulair.ico`, and starts `Sunshine.exe`, which replaces the
`Soulair` Run-key value with `Sunshine` (no double start at sign-in) and renames `%LOCALAPPDATA%\Soulair` to
`%LOCALAPPDATA%\Sunshine` with `soulair.log` → `sunshine.log`, so the sign-in, queue, state and downloaded models carry
over. If a file there is still held open the rename waits for the next start, and the old folder is used meanwhile. New
installs go to `Programs\Sunshine`; existing ones stay in `Programs\Soulair` (Inno keeps the previous folder). The
mutex, pipe, DPAPI and AppId names don't change, so the old and new agents still find each other and the token opens.
The HTTP user agent is `Sunshine-Windows/<version>`.

## Android 0.1.0-beta.5 (Dec 9)
Monitoring starts again after the phone is unlocked. The screen receiver in `MonitorService.kt` was registered as not
exported, which on Android 12 and older puts it behind a permission the system's own broadcasts don't carry, so the
unlock broadcast never arrived and scanning stayed off after the first lock until the service was turned off and on.
It is now exported (only the system sends those actions), and while the screen is on but locked the service looks
again every 2 s, so a missed unlock can't leave scanning off.

## Android 0.1.0-beta.4 (Dec 9)
Sign-in shows sooner: the app asks the page to look as soon as the WorkOS callback is done, the page moves on
before partners and settings load (shared `windows/ui/app.js`, Windows too), and the time zone goes after. The page
no longer redraws under a finger held down, which could swallow a tap on Developer while monitoring runs (shared).
A `/v1/*` request from the page that fails is logged with its status.

## Android 0.1.0-beta.3 (Dec 9)
Model downloads work: they went through the plain request path, which stops at 16 MB and 30 s, so both models
(22 MB and 102 MB) failed. `android/rust/src/http.rs` now streams downloads to the core's checker with no size or
overall time limit, as Windows' WinHTTP transport does.

## Android 0.1.0-beta.2 (Dec 9)
Monitoring on Android, with the Windows scanner. `windows/src/win/scan.rs` moved to `windows/src/core/scan.rs`, generic
over a `Platform` (`core/screen.rs`); Windows implements it as before (`win/scan.rs`: DXGI, OCR, the foreground
window), and the ONNX runner moved to `core/onnx.rs` with the model kinds in `core/kind.rs`. Windows' behaviour is
unchanged. Android (`android/rust/src/monitor.rs`, `MonitorService.kt`): an accessibility service takes a screenshot
every 5 s while the screen is on and unlocked, reads the windows' text and the browser's address bar, and runs a tick
of the shared scanner; mip levels are made by halving the screenshot; the models are the Windows files from the
server's `win-marqo`/`win-freepik` slots on ONNX Runtime 1.31, downloaded on Wi-Fi. The warning is an overlay card with
the iOS copy; a new review-level event shows "Sunshine saw something concerning". Turning the service off reports
screen off to partners. Onboarding gains the accessibility disclosure page (shared `windows/ui/app.js`, shown only
when `SunshineDevice.accessibility`), and Home a "Turn on" while the service is off.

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
