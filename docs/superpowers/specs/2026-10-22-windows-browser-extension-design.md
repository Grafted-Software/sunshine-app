# Soulair browser extension for Windows: design (stretch goal, Oct 22, 2026)

Status: **spec only, not started.** It builds on the Windows client (`windows/`, spec `2026-10-22-windows-client-design.md`) and mirrors the iOS Safari extension (`Safari/`).

## Why
The Windows agent sees pixels. In a browser, an extension sees more, and sees it more exactly:

| | Screen pipeline (today) | Extension |
|---|---|---|
| Website | OCR of the address bar, browsers only | `location.hostname`, exact |
| Images | Photo regions found in a downscaled screenshot, visible part only | The image itself at full resolution, even before it scrolls into view |
| Page text | OCR every 30 s, or when the title changes | `innerText`, every page, almost free |
| Video | Whatever frame is on screen at the tick | A frame every 15 s from the `<video>` element (DRM video is black to both) |
| Private windows | Same as normal windows | Proven working by pings from an incognito context |
| CPU | OCR and region readback | Text matching is free; images are classified only once per URL |

Most of the content this app exists for is seen in a browser, so the extension is the biggest accuracy gain after the image models.

## Scope
- **Browsers:** Chrome and Edge, from one Manifest V3 codebase. Firefox is the same code plus `browser_specific_settings` and its own native-messaging registration. Brave, Vivaldi and Opera install from the Chrome Web Store.
  - Each browser's native-host registration must be verified separately. Brave and Vivaldi read their own registry keys; Opera is unverified.
- **Platform:** Windows only. The extension talks to the local Soulair agent; there's no extension-only mode.
- **Not in scope:**
  - blocking or blurring pages (Soulair reports; it doesn't filter, see v2.0);
  - Chrome on other platforms;
  - reading browsing history.

## Architecture

```
content.js ──runtime.sendMessage──▶ background.js (service worker)
                                        │  fetch(image, {credentials: "include"}) → createImageBitmap → OffscreenCanvas ≤ 448 px → JPEG
                                        ▼
                         runtime.connectNative("com.graftedsoftware.soulair")
                                        │  stdio, 4-byte length + JSON (Chrome's native messaging)
                                        ▼
                 Soulair.exe --native-host <caller origin>      (short-lived, no models, a few MB)
                                        │  the agent's named pipe (same-user check, as the settings window)
                                        ▼
                 agent: /local/browser/{page,image,frame,ping} → keywords / Marqo → Freepik → EpisodeTracker
                                        ▼
                 POST /v1/sync events {channel: "browser", source: host}, heartbeat browser_seen_at
```

### Extension
- **`content.js`:** a port of `Safari/Resources/content.js`, with the same limits, so partners see the same behavior on both platforms:
  - page text capped at 2,000 characters;
  - up to 5 on-screen images per page URL, at least 100 px on a side;
  - one video frame every 15 s (canvas, skipping tainted videos);
  - a ping every 30 s carrying `incognito`.
- **`background.js`:**
  - **Images:** the extension fetches each image itself, with `host_permissions: <all_urls>`, so cross-origin images aren't tainted and the user's cookies apply. It then downscales to ≤448 px on the long edge, encodes JPEG at 0.85, and sends it.
    - Unlike iOS, the agent never refetches a URL, so logged-in and short-lived image URLs work.
  - **Native port:** it keeps one `connectNative` port open. An open port keeps the MV3 service worker alive in current Chrome; check this per browser.
  - **De-duplication:** each image URL is sent once per 10 minutes, as on iOS.
- **Permissions:** `nativeMessaging`, plus host permissions `<all_urls>`. No `tabs`, `history` or `webRequest` permissions.
- **Store copy:** the iOS manifest description, adapted: "Checks the pages you visit on this computer. Only short labels leave it."

### Native host (`Soulair.exe --native-host`)
- **Registration:** the agent registers it at every start, like the Run key and URL scheme:
  - `HKCU\Software\Google\Chrome\NativeMessagingHosts\com.graftedsoftware.soulair` (also Edge's, Brave's and Vivaldi's keys);
  - `HKCU\Software\Mozilla\NativeMessagingHosts\com.graftedsoftware.soulair`.
  - Each key points to a JSON manifest in `%LOCALAPPDATA%\Soulair\` whose `allowed_origins` (or Firefox's `allowed_extensions`) lists only the store IDs.
- **Validation:** the host checks the caller origin Chrome passes as `argv[1]` against the same list, then relays each message to the agent over the pipe.
  - It enforces limits before relaying: 1 MiB per message, 10 images a minute, text capped.
- **Memory:** it stays small (no models, no WebView), because the browser keeps it running while the port is open.

### Agent
- **New routes `/local/browser/*`** (pipe only; never proxied to the server):
  - `page {host, title, description, text, incognito}`: keywords and test text, scored as on iOS (`Detector.keywordHit`).
  - `image {host, jpeg}`: decoded with WIC (built into Windows), then Marqo, then Freepik when gated; the same `core::score` as the screen pipeline.
  - `frame {host, jpeg}`: same as image.
  - `ping {browser, incognito}`: records "this browser's extension is alive" (and alive in private windows).
- **Episodes:** its own `EpisodeTracker` for the browser channel, like the Safari extension's own tracker.
- **Cross-channel duplicates:** the same incident on both channels makes two events, as iOS does with screen + Safari. Coalescing them is the server roadmap item "de-duplicate urgent emails across channels".
- **Screen pipeline:** it keeps running in browser windows, as a backstop for a disabled extension, unsupported sites, canvas-drawn content and DRM players.

## Tamper resistance
This is where Windows can do better than iOS, because the agent sees which app is in front:
- **Coverage check.** The agent already knows the foreground exe. When a supported browser has been in front for more than 10 minutes with no ping from its extension, the extension is off, missing or not allowed on that site.
  - **Report:** `POST /v1/monitoring {source:"browser", state:"off"}`, which emails partners (same 30-minute limit). Turning back on is reported too, in the digest.
- **Private windows.** The settings window shows a per-browser checklist: installed, reporting, allowed in private windows (proven by an incognito ping, as on iOS).
  - A browser used in private mode without an incognito ping is reported like "off".
- **Optional, needs admin: lock private browsing off.** An installer option sets the browser policies `IncognitoModeAvailability = 1` (Chrome), `InPrivateModeAvailability = 1` (Edge) and Firefox's `DisablePrivateBrowsing`. It's opt-in, because it changes the browser for every user on the PC.
- **Force-install (open question).** Chrome and Edge honor `ExtensionInstallForcelist` from HKLM; whether HKCU is honored on a non-domain-joined PC needs testing. With admin, force-install makes the extension impossible to remove from the browser. Without it, the coverage check above is the safeguard.

## Server changes (`sunshine-server`; contract bump)
1. **Migration `0007_browser`:**
   - `users.browser_seen_at`;
   - `users.browser_enabled`, `browser_enabled_at` (mirroring the Safari columns);
   - `pending_events.channel` accepts `browser`.
2. **`contract.ts`:**
   - `channel: "screen" | "safari" | "browser"`;
   - `browser_seen_at` beside `safari_seen_at`;
   - regenerate `contract/sync.schema.json`, versioned.
3. **`monitoring.ts`:** source `browser`, with the lines "Browser monitoring turned off/on" and the same off-email rule.
4. **Emails and digest:**
   - `where()` shows "Chrome — example.com" (the agent sends the browser name in a new optional `client` field, or the channel stays generic as "Browser — example.com");
   - `issueLine` includes "Browser monitoring turned off";
   - a stale-extension issue mirroring the Safari one.
5. **Tests:** contract, monitoring, digest issue, emails.

## Settings window (Windows)
- **A "Browsers" card:** each detected browser (from the registry and from foreground history) with its state:
  - Installed
  - Reporting
  - Private windows allowed
  - an "Add to {browser}" button that opens the store listing from the settings process.
- **Onboarding:** a "Browsers" step after "How it works", gated like Safari on iOS: every browser used on this PC reports, including from a private window.

## Privacy
Same rule as everywhere: page text, titles, images and frames are scored in memory on this PC and dropped. Only `{id, at, source: host, category, score, tier, channel: "browser"}` leaves.
- The native host and agent never log content or URLs. Hosts appear only in events, as on iOS.
- The extension fetches only images already on the page, and only within the per-page and per-minute caps.

## Milestones
1. **Extension and native host, Chrome/Edge:** page text, images and pings to the agent; events on the `screen` channel with `source` = host (no server change yet).
2. **Server contract bump** (`browser` channel, `browser_seen_at`, monitoring source) and the switch to it.
3. **Coverage check and the Browsers card; onboarding step.**
4. **Firefox; store submissions** (Chrome Web Store, Edge Add-ons, AMO): privacy policy text, screenshots, review.
5. **Optional admin installer policies** (private browsing off, force-install).

## Open questions
- **Stores:** reviewers' view of `<all_urls>` and native messaging, which is common for parental-control and accountability extensions. Prepare a clear single-purpose statement.
- **Force-install:** is HKCU `ExtensionInstallForcelist` honored on unmanaged Windows for store-hosted extensions? Test Chrome and Edge.
- **Service worker lifetime:** does an open native port keep it alive in every target browser, or is a reconnect on wake needed?
- **Image budget:** are 5 images per page enough on infinite-scroll feeds? iOS uses 5. Consider "5 per page view per 30 s of scrolling", measured against CPU.
