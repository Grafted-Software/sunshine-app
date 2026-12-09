# Plan: Freepik alone shouldn't report (Nov 16, from field testing)

Status: **built in iOS 1.7.0 and Windows 0.1.0-beta.10 (Nov 16), on the owner's go-ahead.** Awaiting the Codemagic build and the device check (the on-device test checklist). As planned, with Marqo's raw score on Windows (not its Marqo-alone weight), which also decides the reports' "two models" wording there.

## What happened

A neutral skit on X was reported twice on Nov 15 evening (field testing). Both reports came from Safari's closer look, with Freepik deciding alone on video frames that Marqo scored low:

| Frame (UTC) | Freepik (medium + high) | Marqo whole / best tile | What the rules did |
|---|---|---|---|
| 01:35:57 | 0.89 | 0.11 / 0.11 | Held at Urgent. The next frame was 0.48, so it didn't confirm, but a lone look at Urgent is still reported for review. **Alert 1.** |
| 01:39:20 | 0.81 | 0.41 / 0.55 | Held at Urgent. |
| 01:39:23 | 0.77 | 0.08 / 0.16 | The second look agreed, so it confirmed at 0.77. **Alert 2.** |

Two settings let this through:
1. **The gate at 0.05** (1.6.8): almost every image gets Freepik's look, and Freepik's score replaces Marqo's. Freepik's own mistakes now report: Nov 10's video, Nov 12's sand video and this skit. field testing warned about this.
2. **A lone look at Urgent is reported for review** (`SafariReport.settle`). It is the same rule as screen share and Windows. One wrong Freepik frame at Urgent is enough to report.

The closer look is on through the phone's Developer setting; the shipped default has it off. With it off, Marqo alone scores the skit's poster 0.80 (Urgent), so users would see this video reported too.

## The fix

Two rules, in the Safari handler and on Windows:

1. **Freepik counts from Marqo 0.15 on the whole image.** This is Windows' gate (`stage2.marqoGate`). Below it, the explicit score counts for nothing, as before 1.6.8. iOS: the built-in `defaultSafariCloserLookGate` goes from 0.05 to 0.15. Freepik still looks from 0.05 and its verdict is logged as `s2under=` so a log can show what the band below the gate would catch, but that verdict doesn't count. Server tuning `safari.closerLookGate` keeps working.
2. **Urgent needs both models.** Freepik at Urgent counts as Urgent only when Marqo's best tile reaches the level's Concerning cut-off (0.60 on High). Otherwise the score stops just under Urgent, so it is Concerning and needs its second look like any other Concerning score. This is the "next build" rule from field testing. On the Nov 10 bake-off data it kept 68% of the explicit tier at Urgent (Freepik alone gave 76%, Marqo alone 67%). It halved the neutral Urgents and reported as much in total. It reads the best tile rather than the whole image because it can only lift Freepik's verdict, never start one. New tuning field `safari.urgentNeedsBoth` (on), with a Developer switch.

On this log the two rules together leave the skit with **no reports**. The two alerts where both models agreed (18:03 and 13:36) are kept. Each rule alone leaves one skit report (table in field testing). They also clear Nov 12's sand video (Marqo 0.07–0.14 on the whole frame). They move Nov 10's video from Urgent to Concerning.

Two cautions on that result. It rests on one viewing of the skit, and the margin is thin: the 01:39:20 frame's best tile was 0.55 against the 0.60 cut-off. Another viewing could put a frame over it, and then the pair would confirm as Concerning. Also, the sand-video and Nov 10 outcomes come from field testing's numbers, not a replay: those logs aren't in this checkout, so replay them with `scripts/safari-freepik-replay.py` if you still have them.

## What it costs

- **The Nov 11 miss stays a miss.** Marqo scored that image 0.14, so Freepik's verdict won't count. That was the reason for 0.05. No Marqo cut-off separates it from the sand video (0.14 as well). The `s2under=` lines are there to find out whether a very confident Freepik in the 0.05–0.15 band (for example P(high) ≥ 0.90) catches such images without the skit's kind (its P(high) was 0.56 at most). The Nov 10 runs found that Marqo from 0.15 with Freepik deciding reports as much of the explicit set as Marqo alone.
- **Today's 18:02 alert** (Freepik 0.79, Marqo 0.07) would not be reported. Whether it was right is the owner's call; it bears on the gate.
- A true explicit video that Marqo scores under 0.60 on every tile is reported as Concerning instead of Urgent: no urgent email, no warning on the page.

## Parity

- **Windows:** the gate is already 0.15. Add "Urgent needs both models" to `windows/src/core/score.rs` (Freepik's verdict at Urgent needs Marqo at Concerning on that region), read from `tuning-windows.json`'s matching field. Then run `cargo test` and `cargo check --target x86_64-pc-windows-msvc`. Closes ROADMAP's "Windows' gate 0.15 vs iOS 0.05" parity gap.
- **Screen share** on iOS keeps its own stage 2 and isn't changed here.
- **Server:** document `safari.urgentNeedsBoth` and the new Windows field in the README "Detection tuning" table.

## Until the build ships

- **Tuning only, no build:** set `safari.closerLookGate: 0.15` in the live `tuning-ios.json`, and clear the gate in Developer on the phone if one is set there, because Developer wins. On this log that removes the 01:36 alert. The 01:39 one stays, as a lone Urgent.

## Questions for the owner

1. Was the 18:02 image (345 x 360) right? And the add-on's 19:51 (revealing) and 21:07 (swimwear)?
2. Should the closer look go on for every user from the tuning file? Every log with it on since Nov 10 says the handler holds it (at least 130 MB available, median 119 ms). Without it, Marqo alone reports this skit.

## Checks

- `scripts/safari-freepik-replay.py <log>` on each new log. `scripts/safari-log-summary.py` gets the two rules in its replay.
- the on-device test checklist: play the skit again with the build. Expect `s2under=` or a capped hold, and no alert.
