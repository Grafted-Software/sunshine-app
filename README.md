# Sunshine

Sunshine is a free accountability app for staying accountable with someone you trust. It looks for sexual content on
your screen, on the device itself, and when it finds some it emails your accountability partners: a regular digest,
and an immediate note when something is serious. Switching it off, signing out or removing monitored apps is reported
too.

**Screenshots never leave the device and are never stored.** Frames and page text are checked in memory and
discarded. Only labels, such as "flagged at 9:41 PM", go to the Sunshine server.

Website: [freesunshine.app](https://freesunshine.app)

## Clients in this repository

| Client | Path | What it watches |
|---|---|---|
| iPhone and iPad (iOS 27+) | `App/`, `Core/`, `Shared/`, `Widget/` | The screen while sharing is on (ScreenCaptureKit), sampled every 5 seconds |
| Safari extension (iOS and Mac) | `Safari/` | Page text, images and video frames as they come on screen |
| Screen Time blocking (iOS) | `ScreenTime/`, `ShieldConfig/`, `ShieldAction/`, `ActivityMonitor/` | Apps you pick stay blocked unless sharing is on |
| Mac (macOS 15+) | `mac/` | A snapshot of every display every 5 seconds |
| Windows 10 and 11 (beta) | `windows/` | Every monitor and app, as a tray utility written in Rust |

Every client uses the same sensitivity levels, the same keyword lists (`Core/Detection/*.txt`) and the same server.
Detection runs on the device with open models: LOVOO's NSFWDetector, Marqo's and Freepik's image classifiers, plus
Apple's Vision framework on Apple platforms. Thresholds are tuned from the server
without a new build.

The server, which stores labels and sends the emails, is in
[sunshine-server](https://github.com/Grafted-Software/sunshine-server). You can use the free managed service, or run
your own with Docker and choose **Use a different server** when you sign in.

## Building

- **iOS and Mac:** `xcodegen generate` (in the repo root for iOS, in `mac/` for the Mac), then build in Xcode with the
  iOS 27 SDK. Screen capture needs a real device. Official builds are made on the maintainer's Mac with Xcode 27; `codemagic.yaml` records the build steps and checks.
- **Windows:** see [windows/README.md](windows/README.md).

To publish your own build, read [CONTRIBUTING.md](CONTRIBUTING.md) first: it lists the identifiers to change.

## Documentation

- [docs/PROJECT.md](docs/PROJECT.md): how it all works, client by client
- [docs/LEARNINGS.md](docs/LEARNINGS.md): platform gotchas found along the way
- [docs/ROADMAP.md](docs/ROADMAP.md) and [CHANGELOG.md](CHANGELOG.md)
- `docs/superpowers/`: design specs and plans for each version

## Known limits

- Detection is best effort. It has false positives and misses.
- On iOS, screen capture stops when the app is force-quit or iOS ends it; secure fields and some DRM content render
  black.

## License

Apache License 2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)). The Sunshine name and icon are not covered by the license;
see [TRADEMARKS.md](TRADEMARKS.md). Security reports: [SECURITY.md](SECURITY.md).
