# Contributing to Sunshine

Thanks for your interest. Sunshine's code is public so anyone can read it, check what it sends, build it and run their
own server. **Pull requests from outside the project aren't accepted yet.** Issues are welcome: bugs, detection misses
and false positives (described in words; never attach explicit images), and ideas.

Security problems, including any way to switch monitoring off without the partner being told, go through
[SECURITY.md](SECURITY.md), not a public issue.

## Building

- **iOS and Mac:** XcodeGen (`project.yml`, `mac/project.yml`) and Xcode with the iOS 27 SDK (the Mac app targets macOS 15). No `.xcodeproj`
  is committed; run `xcodegen generate`. ScreenCaptureKit needs a real device.
- **Windows:** see [windows/README.md](windows/README.md). `cargo test` runs on any host; the app builds on Windows
  (`windows/scripts/build-installer.ps1`).
- **Server:** the [sunshine-server](https://github.com/Grafted-Software/sunshine-server) repository, which also explains
  how to self-host it with Docker.

## Building your own copy

The Apache License lets you build and publish a modified version, under its own name ([TRADEMARKS.md](TRADEMARKS.md)).
Change these so your build can't collide with the official apps or use the official server:

- bundle ids `com.graftedsoftware.sunshine*` (`project.yml`, `mac/project.yml`, `codemagic.yaml`);
- the App Group `group.com.graftedsoftware.sunshine` (entitlements, `Core/Capture/CaptureIDs.swift`,
  `Shared/CaptureLaunch.swift`);
- the URL scheme `sunshine://`;
- the managed server address `sunshine.graftedsoftware.com` (`SunshineManagedURL` in both `project.yml` files,
  `Core/Sync/ServerConfig.swift`, `windows/src/core/state.rs`).

## Rules the project follows

- **Privacy first.** Screenshots, page text and OCR never leave the device. Only labels are sent.
- **Client parity.** iOS, Mac and Windows report the same content at the same sensitivity levels. A detection change on
  one client goes to the others in the same change. The keyword lists in `Core/Detection/*.txt` are shared by every client.
- **Plain UI.** Text in the apps only explains what a setting does or how to use it.
