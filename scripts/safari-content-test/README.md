# Browser checks for Safari's content script

`Safari/Resources/content.js` decides what Safari sends to the app and when: page text only after 3 s on screen, the
second look at a held image or video frame, and what happens when the tab is hidden or the page left ("Time to look
away", `docs/PROJECT.md`). None of that can be run on this machine in Safari, so these checks run the script itself in
Chromium, on test pages, with the extension bridge stubbed: every message it would send to native is recorded, and
the stub answers `{hold}` where a scenario wants native to hold an image or a frame.

Made Nov 27, 2026 while reviewing 1.7.6's time to look away. Its own checks had covered a hidden tab but not a page
that is left, and that path answered "still on screen" (inside `pagehide` the page still reads as visible).

## Run it

```
node scripts/safari-content-test/harness.js                  # the script in this checkout
node scripts/safari-content-test/harness.js other.js only=t11,t12
VERBOSE=1 node scripts/safari-content-test/harness.js        # what each check saw
```

It needs Node with `playwright` and its Chromium (Claude's cloud sessions have both; elsewhere `npm i playwright` and
`npx playwright install chromium`). About a minute; three pages at a time. It prints one line per check and exits 0
when all pass.

## What it checks (45 checks)

- **Page text** (t1, t2, t4, t5, t6, t15, t20): nothing before 3 s on screen; not sent when scrolled off, removed,
  or the tab hidden sooner; sent once back on screen 3 s; a page left sooner sends nothing, its address included;
  leaving sends what had its 3 s and not what hadn't; a feed-like first screen goes in two messages.
- **Held images** (t7 to t11, t16, t17): kept after 5 s on screen (`HOLD_MS`, Dec 18; 4 s from Dec 6, 3 s before); gone when scrolled off sooner, and sent again when
  back; a hidden tab or a page left answers the hold at once (kept only with 5 s on screen before that); a hold
  that arrives after the tab was hidden is answered at once.
- **Held videos** (t12, t13, t14): the next frame 5 s after the hold; gone, with no second frame, when the tab is
  hidden or the page left first.
- **The search in the address** (t21 to t23; 1.7.7): sent at once, with no text, and still there when the page is
  left after 1 s; none for an address without one, or whose `q` is a link (a redirect); sent for a single-page site's
  new address.
- **The app's setup page** (t24, t25; Dec 23): only `/safari-check` gives its origin with the ping, and native's
  answer shows on it (`data-sunshine`); an ordinary page's ping names nothing and changes nothing on the page.
- **Back from the page cache** (t18, t19): what was answered as gone is sent again and unsent text starts its 3 s
  again. t18 sends `pagehide` and `pageshow` itself, with no `visibilitychange`; t19 uses a real Back, which this
  Chromium reloads instead of restoring.

**A known flaky check (Nov 29):** t20 ("a feed-like first screen goes in at most 2 messages") fails about one run in six, sending 3 messages within 3 ms of each other. It does so with 1.7.6's `content.js` too, so it's the check's timing, not a change: run it again (`only=t20`) before reading a failure there as real.

## What it doesn't cover

- Safari. Event order and timing are Chromium's (`pagehide` before `visibilitychange` is in the HTML standard, and
  WebKit follows it). Whether a message sent while a page is leaving reaches native in Safari, and what Safari does on
  a restore from its page cache, are for the phone (the on-device test checklist).
- Native: the handler's side of a hold (`SafariReport.settle`) is type-checked by `scripts/linux-typecheck`, not run.
- A hidden tab is made by overriding `document.visibilityState` and sending `visibilitychange`, not by the browser.
