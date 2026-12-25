# Roadmap and open items (as of Oct 24, 2026)

## Right now

See the issues on GitHub.

## The head's next steps (Dec 21)
- Read its logged verdicts against flagged captures, then decide on `headVeto` per channel.
- iOS and Mac: a lower Marqo floor for stage 2 (0.15) together with the veto, never the floor alone; `head-floor` lines first.
- Offer the head and the Freepik with features to everyone: drop `developerOnly` from the server's manifest entries
  (everyone then downloads Freepik once more, about 90 MB).

## Ask first's next steps (Dec 22, iOS only: no other client blocks apps)
For everyone since Dec 23. In use on a phone for a day and an evening (field testing, Dec 22 and 23) the automation asked
as the monitored apps opened, and every lock and every stopped share was followed by a block that ended by itself.
- The ready-made shortcut runs for 113 popular apps, and the user adds what's missing in Shortcuts. Its iCloud link is built into the app: should it ever stop working, only an app update replaces it, unless the tuning file can carry a new one.
- Sunshine learns each app the first time it's opened without a share, from its block screen (`CoveredApps`). It could also learn while a share is on: a Screen Time event of 15 s for each chosen app that it doesn't know yet, joined with the name the shortcut gave last. Then most apps would never show that first block screen.
- The shortcut's automation switched off is what people miss. It shows once they've started from a block screen, or after use with nobody asked: the block screen says so then (Dec 24). Home could too.
- **Seeing the switch from the setup page itself:** with Sunshine in the shortcut's own list of apps, going back to Sunshine is opening it, so a run that names Sunshine would say that the automation is on, right on the page. iOS would ask its question about sharing there and then, not at the first block screen. The rest is in LEARNINGS ("An automation for Sunshine itself"). Needs a try on an iPhone, as automations for apps don't fire in the simulator, and then a newly signed shortcut and a new link.
- An app chosen with its whole category stays blocked between shares, because iOS only gives the category's token. `FamilyActivitySelection(includeEntireCategory: true)` would give the tokens of its apps too.
- One use event watches all the apps that are open between shares, so when one of them is used with nobody asked, all of them are blocked all day. An event per app would say which one the shortcut no longer has, and only that one would have to be blocked.
- Tell partners when the automation goes missing (`use-reached … blocked-all-day`): server and the app. Only if Start Sharing doesn't run within a minute of it: iOS can count the day's earlier use just as an app opens.
- Use counted at once is counted again after a second, up to 4 times (`too-soon`). See in the logs whether a second is enough: at rest the fifth in a row blocks the apps all day.
- "Always block" stays, as a setting.
- A block ends 90 s after the user has left the block screen only if Screen Time counts the time there as use (`block-use … still-there`), which nobody has seen yet. If it doesn't: a minute of any app at all during a block would say that they've left, as long as that doesn't count the time on a block screen either (`block-any-use`: came once, on time; needs a test with somebody on the block screen all along). Or a second automation, When [apps] are closed → a Sunshine action that ends the block, would do it at once, for one more thing to set up. If the 15 s event comes on time (`event=15s`), 90 s can be 30.
- After a lock with no audio on, nothing has to stay open but for the apps' notifications: Sunshine could block the apps while it's still awake, so no unlock finds one open, and stop the checks (one every 30 s, for as long as the phone is locked). It needs iOS to say whether audio is on while the phone is locked (`lock-wait audio=`, logged since Dec 22).
- An unlock straight into an app is noticed within about 45 s by time. If the 15 s event comes on time, the lock grace's backstop can have one too: a look at the lock screen isn't use.
- With ask first on, opening Sunshine after a lock ended the share still brings the share prompt up by itself, though the apps ask for themselves now (field testing: dismissed four times on the way to Settings). Without it Home has to say Not Active there instead of Paused: its switch is on while paused, so starting the share from Home would take two taps and report an off.
- Whoever skips the Quick-Start Sunshine page finds it again only in Settings: Home could have a card for it, as for Safari, until the shortcut has asked.

## Deferred bugs and polish
- **Screen Time denied** never shows "Open Settings": `AppBlocker` only exposes `approved`.
- **Every sign-in adds a "Safari monitoring turned on" digest line,** because the server's flag is per account.
- **A Safari extension that was switched off reaches the reports after 3 days without a page.** Safari tells the app at once now (`SafariExtension.isOn`, `MacSafari.isEnabled`), so it could be reported like Blocked apps off.
- **The cold-launch shield flow** needs device verification. Does showing the picker background the scene and clear `backToPreviousApp` early?
- ~~**A focus mode can hide the block-screen notification banner.**~~ No banner since Dec 22: Start opens Sunshine.
- **The block screen's Start on an iPad with Sunshine already on screen** (Split View): no scene phase changes, so the press isn't noticed until Sunshine is next brought forward, and after 20 s it no longer counts.
- ~~**The 'escort' keyword matches "Ford Escort"**~~ Fixed Oct 24: `escort*` is an ambiguous word now, counted only in the domain or with an image score of 0.30 or more. Dec 5: it still flagged a presidential escort with an image's support, so "escort" now counts only in a pair ("escort service", "female escort"; the lists take phrases).
- ~~**Review the other keywords for everyday senses**~~ Done Dec 5: `sex*`, `nude`, `naked` and `xxx` are pairs too. Watch field testing for what the pairs now miss ("sexting", a `.xxx` domain alone).
- **SCA still runs** when the score is already ≥ 0.95.
- ~~**A kill while sharing** leaves blocked apps open until the next launch. Fix with a DeviceActivityMonitor watchdog extension (1.7.1 adds one for the lock tests, `ActivityMonitor/`; it could arm a backstop while sharing too).~~ Fixed in 1.7.12: `ShareBackstop` shields again after 60 s of the apps' use once the share's heartbeat is over 120 s old.
- **The IPA check's `pipefail` pipe** should become a here-string.
- **Server side:** see `sunshine-server/docs/ROADMAP.md`:
  - de-duplicate urgent emails across the screen and Safari channels;
  - re-send an offline apps toggle-off;
  - a race on the shared queue at sign-out.

## App Review risks (before a public App Store release)
Audited Dec 6 for the first release; 1.7.13 fixed the code side (CHANGELOG). The owner still has the App Store Connect side: privacy labels, screenshots, the review account's partner, and submitting.
- ~~**A private selector** (`URLSessionTask.suspend` sent to `UIApplication`) leaves the foreground after a share starts.~~ Removed in 1.7.13.
- ~~**Developer in App Review:** it showed to every sandbox build, App Review's included.~~ 1.7.13: by account (`DEVELOPER_EMAILS`). **Parity gap:** Windows' Developer page and test mode don't read the flag (not on a store yet).
- **Donations:** none in the app (guideline 3.2.2: only approved nonprofits collect in an app). The landing page carries the Donate link.
- **Family Controls `.individual`:** review the guideline 2.5.x wording.
- **Background mode `audio`** (Dec 23): only for setup's steps, which float over Settings (Safari) and Shortcuts (Quick-Start Sunshine) in Picture in Picture. The review notes have to say so and where to see it (2.5.4).
- ~~**Notification-based "Start"** from a shield: make sure the copy is clear.~~ No notification since Dec 22.
- **Sign-in before Screen Time (5.1.1(v), raised Dec 12 on 1.7.13):** answered in the 1.7.14 reply (partner reporting is the account-based core). If Apple asks again, build account-less use: each device its own server user, a first name only when adding a partner, sign-in to sync (all clients).
- ~~**Allow buttons, required notifications, price words in screenshots (Dec 12).**~~ 1.7.14 and the listing (CHANGELOG).
- **Apple's nudity check feeds partner reports** (found Nov 9). Sensitive Content Analysis's documentation says it is "not ... a way for an app to report on someone's behavior" and not to "transmit any information off the person's device" about its verdict. Soulair scores its yes 0.95 and sends `nudity_check` (the server words it "possible nudity (Apple's check)"). Take it out of what is reported, keeping at most the on-device warning, or get Apple's answer in writing. **1.7.13: never counts** (`Detector.sensitiveCounts`), whatever the switches say. **Done in 1.7.12 (Dec 4):** off by default in the app as well as in the live tuning; on iOS 27 a yes counts only with `sexuallyExplicit`. The Developer toggles remain for tests. `safari.sensitive` and `stage1.sensitive` in the tuning file switch it off without a build. On iOS 27 its yes also covers gore and violence unless `detectedTypes` holds `sexuallyExplicit`, which `Detector` doesn't check.

## Windows client (started Oct 22; merged into main, beta.2 on Oct 24)
Done:
- `windows/`: a Rust agent with DXGI whole-screen capture, OCR and title keywords, sync, DPAPI token, tray, WorkOS/self-hosted sign-in, a WebView2 settings window, and a per-user installer.
- Image pipeline: photo-region finder → Marqo (stage 1) → Freepik (stage 2, gated) on ONNX Runtime 1.31, plus a private calibration harness (`scripts/eval-models.py`).
- **Parity with iOS 1.6.3 (beta.2):** keyword tiers from the shared files, sensitivity levels with suggestive cut-offs, the iOS level copy, the warning on every urgent scan, server tuning (levels, keywords, episode window). 54 core tests; type-checked and clippy-clean for `x86_64-pc-windows-msvc`. **Never run on Windows yet.**

Parity gaps, in the order recommended:
1. **Calibrate the suggestive cut-offs on Freepik's "low" class.** iOS's 0.25 / 0.40 (Medium) and 0.15 / 0.30 (High) were measured on Vision's swimsuit label. Run `eval-models.py` on 100+ benign photos (faces, beach, sport) and swimwear; if benign "low" passes 0.30, set Windows' own cut-offs in `tuning-windows.json` (`levels.<level>.suggestiveDigest/Urgent`) rather than moving iOS.
2. ~~Server-hosted models~~ Done Oct 24: slots `win-marqo` and `win-freepik`, fetched during onboarding and daily. Next: a MobileNet ONNX slot (iOS's preferred stage 2, 12 MB) and a model choice in the Windows tuning, so both clients can run the same model and be compared; then the installer can drop its copies.
3. **Urgent needs two scans** behind a tuning flag. Windows already needs Freepik's agreement for urgent, which is a second opinion on the same frame; a second scan costs 5 s at the current tick. Decide from Windows logs whether single-scan spikes happen.
4. **Scan interval:** tunable now (`sampleIntervalSeconds` in `tuning-windows.json`, 5 s by default, doubled on Battery Saver). Measure CPU with `GET /local/status` at 3 s before lowering it in the file.
5. **Test mode dog photos.** Windows only sees the word "dog" or example.com; iOS also sees dog photos. A cheap image check (or the test words alone on both) keeps test runs comparable.
6. ~~Sensitivity copy and explanations~~ Done Oct 25 (beta.3): the settings window follows the iOS layout, Sensitivity card, alerts and Developer page. Not ported (no Windows equivalent): Safari monitoring, App Monitoring, Sensitive Content Warning, the share start/stop button (Windows monitors whenever Soulair runs; Quit is in the tray).
7. **Server: staleness issue.** A killed process or an uninstall reports nothing. Add a digest issue for a Windows device with no heartbeat in >24 h.
8. **Code signing** for SmartScreen.
9. **CPU plan (Oct 25, waiting on the beta.3 `stats` lines):** measure first (the on-device test checklist 13d), then pick. No accuracy cost: keep the closer-look model loaded longer than the 60 s back-off (`keepLoadedSeconds` ≥ 150: today a backed-off spot often finds Freepik unloaded and pays a 0.3–1.5 s reload), cache the window check for an unchanged window, stop the settings window polling while minimized, read only the end of the log for Diagnostics. Trade-offs, each now a Developer/tuning setting to try: Back off on Marqo hits (borderline video ~13–17% of a core; a neutral spot that turns explicit without Marqo rising waits up to 60 s), fewer closer looks a minute on battery, MobileNet as the closer look (cheap, but weak on swimwear), slower OCR. Two findings: a page that loads within one scan and then stays still isn't OCR'd until something moves; the installer model's stored hash goes stale if an update ships new models.
10. **More CPU savings under video and games** if real hardware needs it: 10 s ticks whenever on battery; a lower stage-2 budget on battery; OCR of the foreground window's rectangle only.
11. **Sunshine Shield (Dec 17, Windows first; feasibility study by the owner's thread).** Shipped on Windows: cover
    every monitor, mute, wait for the content to pass (clean scans of a changing screen), Close an App, False Alarm,
    `shieldWindowMinutes`. On the Mac since Dec 18 (`mac/Sources/Shield/`): a window over every screen and Space,
    Core Audio mute, quit or force quit an app, Activity Monitor in place of Task Manager. Next, after a few days of normal use: on Windows, "Pause it" through the system media
    controls; a cover that Chrome doesn't count as covering, so video keeps drawing behind it. DRM video: read the streaming service's rating advisory
    on screen (a rating mark next to "sex", "nudity") as a digest event, then maybe a title lookup. **Parity gaps:**
    Android (the accessibility overlay can cover and mute, but its capture can't leave the
    cover out), iOS (no drawing over other apps; Safari could pause and mute the page's video).
10. **Stretch: browser extension** for Chrome/Edge/Firefox via native messaging. Spec: `docs/superpowers/specs/2026-10-22-windows-browser-extension-design.md`. Needs a server contract bump (`browser` channel).

## Detection (all clients)
Decided Oct 24: stage 2 on every frame, MobileNet with Stage 1 on Tiles as the tested setup; urgent needs two captures; suggestive signal on per-level cut-offs; a warning on every urgent capture; server tuning for everything in Developer.
1. **Make MobileNet + Tiles the shipped default** through the server tuning (`stage2.model: "mobilenet"`, `stage1.crops: "tiles"`) once more sessions agree; no build needed.
2. ~~The suggestive weight against "Low = explicit only"~~ Done Oct 25: weight 0 (blind evaluation: swimwear on Low went from 20% reviewed to 0%, explicit unchanged).
3. **Medium's review band.** Oct 24 photos at `sug` 0.21–0.30 sat under Medium's 0.25 / 0.40 or in review; the recheck may be enough. Revisit with the next logs before moving cut-offs.
4. **A Developer "Score this photo" tool** that runs the detector on a picked image and shows every signal, on every client, so tuning uses numbers.
5. **Freepik-first or MobileNet-first end state:** remove the stage 2 modes that lost once the defaults hold, and the fine tile grid.
6. ~~Per-platform tuning~~ Done Oct 24: one file per client (`tuning-ios.json`, `tuning-windows.json`).
7. **Blind evaluation on both clients** (Oct 25):
   - Windows: `scripts\blind-eval.ps1` over the full sets.
   - iOS: `BlindEval/` on Codemagic, a small set (150 images) because Codemagic bills by the minute. It uses the same lists, classes and table, and its own JSONL (iOS's scoring isn't Windows').
   - Gaps: iOS doesn't model the two-captures rule or Sensitive Content Analysis, and doesn't cover the Safari handler. A larger iOS run is a matter of `PER_CLASS` and `SEXUAL_LIMIT`.
8. **Blind tables, first round (Oct 25), done on both clients:**
   - Freepik stays the default.
   - Suggestive weight 0.
   - Suggestive cut-offs Medium 0.20 / 0.35 and High 0.10 / 0.25.
   - The Windows photo finder now grows photos through their smooth parts.

   - **The finder, measured (Oct 25, the same 550 images as Oct 24):** no photo region was found in 20 of 1,100 page and thumb layouts, against 148 before. The gated explicit set on Medium went from 66% to 80% (Freepik). Neutral on High went from 1.0% to 1.5%, all in the skin stratum.

   Next:
   - Revisit Windows' gates (0.10 / 0.25 gained 3 points on sexual content for a third more closer looks).
   - Decide whether to keep MobileNet as an option at all. It caught 43–55% of sexual images against Freepik's 66–85%, and flagged 2–6% of neutral photos.
9. **Windows swimwear signal: the soulair-vision add-on (Oct 25, beta.7; the model is live in `win-marqo`).** iOS gets about 25 points of its swimwear catch on Medium from Vision's `swimsuit` label; Windows had nothing like it. The add-on is a small trained head on Marqo (stage 1), in the same model file, on its own cut-offs (0.60 / 0.80 on Medium and High). Round 1 on the blind eval (Freepik, page and thumb, same run with and without it):
   - Medium: swimwear 40% → 68%, underwear 32% → 55%. High: revealing 44% → 65%.
   - Neutral flagged 0.3% on Medium and 1.7% on High, against 0.3% and 1.5% without it; none urgent.
   - Against iOS (Freepik + Vision, Oct 25): 65% and 45% on Medium. Windows would now catch more than iOS, a parity gap the other way until iOS decides (plan Task 8: the same add-on as a Core ML slot, or record both).
   - **Task 8 measured on iOS (Oct 25, BlindEval, 30 photos a class):** with the add-on beside Vision's label, Medium swimwear 75% → 80%, underwear 38% → 63%, High revealing 48% → 60%, and still no neutral photo flagged. Alone it trails Vision's label on swimwear (67%). So the parity path is the add-on beside Vision's label on iOS. Not built yet.
   - **Known gap, accepted (Oct 25):** beach and pool scenes with no suggestive clothing. About 10–15% are flagged at 0.60 in validation; the blind eval has no such stratum.
   - The gated tier (Oct 25) doesn't move: the explicit set is 77% on Low, 80% → 81% on Medium and 84% on High; its borderline images 21% on Medium and 27% → 29% on High. Low is unchanged everywhere.
   - Still to measure: CPU on a PC.
   - **Live since Oct 25:** R2's `win-marqo` slot serves `marqo-soulair-384-dc32fdc8b9.onnx`. PCs on beta.7 or later use the add-on; older ones read only Marqo's first output, which is unchanged. Rollback: `stage1.soulairVision: false` in `tuning-windows.json`, or put the previous entry (`marqo-nsfw-384-1b0f54e418.onnx`, still in R2) back in `models/manifest.json`. Plan: `docs/superpowers/plans/2026-10-25-windows-suggestive-head.md`.
10. **Safari's false flags (Oct 26–29, iOS 1.6.6 on TestFlight).** Marqo alone flagged about 3% of ordinary browsing images on High, as its blind eval predicted. The NSFW model on with the Marqo check on Strict removed those; Strict now compares crop by crop, and Apple's check needs an explicit score of 0.30 (Oct 29). Next:
   - Field test on the phone with Apple's check off, then on; read the `safari-scored` lines (`sca=~1` is a yes that didn't count).
   - If Strict holds, make it the server default (`safari.explicit: "strict"`, `safari.nsfwModel: true`), and decide whether `sensitiveSupportScore` should become a tuning field (on every client that has such a check; Windows has none).
   - Add a neutral class of 16:9 and 9:16 web thumbnails to the blind eval, and a fresh explicit set to check Strict's catch rate (67% / 37% on High on Oct 25, combined the old way).
   - Not a parity gap: Windows has no lovoo and no Apple check; its second opinion is Freepik, and Marqo alone is capped there (`MARQO_ALONE_WEIGHT`).
   - Nov 3: alerts carry what decided them (server `trigger` … `agreement`; iOS `AlertContext`, Windows `core::score::Context`), and the emails say it plainly with the evidence's strength. Next: a **Reports list in the app**, every alert the partners were sent with the same wording, so the user sees a false alarm first (a server endpoint and an app screen; Windows too).
   - Nov 3 coverage audit: fixed Safari's 2 MB image cap, iOS's whole-screen unchanged gate and Windows' six-region cap. Next, from the new `safari-fetch-failed` / `safari-unreadable` lines: if images behind a login are common, read them through the page itself (content script or background fetch with the user's cookies); if many videos are unreadable, look for another way to see them. Then images inside web components (open shadow roots). Not fixable in the extension: other browsers and in-app browsers (screen share only).
   - Nov 3: Safari follows endless pages (every image that comes on screen, embedded frames, added text). Field test on the X timeline: `safari-scored` lines keep coming while you scroll. CSS background images still aren't checked; if a site shows photos only that way, its feed is unchecked.
   - Nov 2: a Safari report needs two looks, as screen share and Windows need two captures. Field test: read `safari-hold` and the `look=` on flag lines; a still image you stay on is still reported, so false urgents from images you look at need a scoring fix, not this rule.
11. **Safari accuracy (Nov 9 research; the report has the measurements and sources).** In Safari one model decides alone, on every image that comes on screen; the plan is that it never does. In order, each step that touches the explicit score measured on the explicit set first (`scripts/safari-bakeoff.py`, then BlindEval), read recall-first: the cut-off that keeps about 98% of Marqo's catches, then the saving.
    - **Now, no build:** the two runs in the on-device test checklist; decide on Apple's check (`safari.sensitive` and `stage1.sensitive` to false stop it from the tuning file; on screen share it counts by itself, so count the log's `sca=1` lines first).
    - **Tuning only:** move `xxx`, `nsfw` and `nudes` to the ambiguous keyword list (both clients); then `safari.tiles: false` once the bake-off shows its cost (it halves Marqo's false flags on neutral images).
    - **One build, no new model** (Windows in the same work or a recorded gap): shadow log lines for each new rule first, and the numeric signals sent with each event; Marqo alone is never urgent in Safari, as Windows weights it; a listed word in page text needs the address, the page's own adult label or an image to support it (decide on purpose whether a search for a listed word still counts alone); an on-device adult-domain list (StevenBlack's, MIT, about 0.6 MB as hashes) and the RTA / `rating` meta tag as signals, a hit alone concerning at most and only for a page shown in front; platform markers (Reddit's `nsfw` attribute, Bluesky's labels) only ever to raise confidence; Apple's check out of everything scored, sent or worded; a reported image address adds to its alert instead of alerting again. Optional, if the bake-off shows it keeps the catches: a still image's second look scores its mirror image and takes the lower.
    - **A second opinion in the Safari handler:** Freepik part built Nov 10 (1.6.7, off by default, CPU-only, kept loaded or freed after each look; without the model, today's score capped just under urgent); a tester's phone has held it in every log since Nov 10, and it is on by default from 1.7.6, with Freepik's neutral overruling the add-on and the swimsuit label (item 0). Freepik and viddexa's EfficientNet-B4 in one TestFlight experiment behind Developer switches (CPU-only, loaded for a flagged image and released; read `mem=` / `avail=`, and again after the build moves to the iOS 27 SDK). If it can't load, today's rule at concerning: a missing second opinion is never a missing report. Urgent then needs the two models plus page-level evidence or a second distinct image. Rejected flags add up per site (distinct images, lapsing with time, capped at concerning; "sexy" verdicts go to the suggestive tier).
    - **Models and evaluation:** start the neutral side now: a web-crawled set in both blind evals (`conceptual-captions-list.py`), 3,000+ neutral images for any cut-off decision, catch rate at a fixed false-flag rate with ranges. Later, retrain the add-on on Perception Encoder Core T's features with hard negatives mined from a large neutral pool.
    - Parity: keywords, the domain list and the reporting rules apply to Windows as they are; Windows already has the second opinion and no tiles, lovoo or Apple check. The same bake-off shows whether Freepik's final say at 0.60 costs catches on Windows and screen share.

## Future scope
- **Managed server launch:** Cloudflare Workers Paid, D1 and WorkOS. Run an end-to-end WorkOS sign-in test (never done) and point the app's managed URL at it. See the server roadmap.
- **Teens in the EU, EEA and UK** (Dec 24): closed until a lawyer has looked (`NO_TEENS` in the server's `src/age.ts`). **At 18** a teen writes to support, who changes the account; there's no screen for it. **If the Android app goes to Google Play**, ask Play Age Signals as iOS asks the App Store.
- **Mac client** (Dec 7, in progress; spec `docs/superpowers/specs/2026-12-07-mac-client-design.md`): phases 1 to 4 are in (server, app shell, screen monitoring, the Safari extension), and `mac-release` builds the notarized download. Automatic updates shipped in 0.3.1 (`docs/UPDATES.md`). Next: window titles and the Mac App Store. Parity gaps: no window titles yet, no app blocking (macOS can't shield apps), no film or floating steps in Safari setup (the Mac's window stays beside Safari's, with the switches listed).
- **Android client** (in progress from Dec 9; spec `docs/superpowers/specs/2026-12-09-android-client-design.md`), built against `contract/sync.schema.json` and held to the parity rule (CLAUDE.md): the shared keyword files, the sensitivity levels and copy, the warning, and `GET /v1/config`. (Windows is in beta; see above.) Parity gaps in 0.1.0-beta.2: text inside images isn't read (node text, no OCR); no image check until the models download on Wi-Fi (no copies in the APK); the default display only; the search query in a browser's address bar isn't parsed yet; no battery or OEM steps in onboarding.
- **v2.0:** an on-device VPN or content filter for full coverage. It needs an LLC and an Apple organization account.
- **New app icon variants** (dark and tinted) once the user has the artwork.
