# Automatic updates (Mac and Windows, from 0.3.1)

The Mac and Windows apps update themselves from `https://freesunshine.app/updates/`, which the sunshine-server Worker
serves from R2 `soulair-models/downloads/updates/` (its `src/site.ts`). iOS updates through the App Store and Android
will through the Play Store, so neither has an updater.

## What the apps do
- **Mac:** Sparkle 2 (`mac/Sources/App/Updater.swift`, settings in `mac/project.yml`). Every 6 hours it reads
  `appcast.xml`, checks the DMG's EdDSA signature against `SUPublicEDKey` (and Apple's notarization), and installs a
  newer build (`sparkle:version` above the running `CFBundleVersion`) at once instead of at the next quit. The quit for
  the update skips the Quit prompt and isn't reported to partners. No system profile is sent. From 0.3.3 the first
  check waits 3 minutes after launch (at login the network is often not up yet), and a check or download that fails is
  tried again after 10 minutes instead of 6 hours.
- **Windows:** the agent (`windows/src/update.rs`, loop in `win/agent.rs`). Three minutes after a start and then every
  6 hours it reads `windows.json`, checks its Ed25519 signature against the key built into the app, and if the version
  is newer (semver order: `0.3.1` > `0.3.1-beta.2` > `0.1.0-beta.16`) downloads `SunshineSetup-<version>.exe` into
  `%LOCALAPPDATA%\Sunshine\updates`, checks size and SHA-256, and runs it with `/VERYSILENT`. Skipped on a metered
  connection unless Developer → metered downloads is on. From 0.3.3 a check or download that fails is tried again after
  10 minutes instead of 6 hours. The installer stops the agent with `--stop-for-update` (not
  reported) and starts the new one; if it fails after stopping the agent, its `DeinitializeSetup` starts the old one
  again. The file is downloaded by the agent, not a browser, so it carries no Mark of the Web and SmartScreen doesn't
  ask; the first install from the website still does until the installer is code-signed.
- Log lines: Windows `update-current`, `update-deferred`, `update-installing version=`, `update-failed …`; Mac
  `mac-update installing version=`, `mac-update failed code=`, `mac-update check-failed code= retry=`,
  `mac-update automatic=on|off`; Windows also `update-skipped off`, `auto-update on|off`.

## Rules
- **No identifiers.** The checks are plain GETs with no token, device or install id (the privacy page says so).
- **Settings → Automatic updates** (0.3.3, the owner's call): on by default, on the Mac (Sparkle's
  `automaticallyChecksForUpdates` and `automaticallyDownloadsUpdates`) and Windows (`State.updates_off`, `PUT
  /local/auto-update`). Off stops checking; monitoring carries on, and partners aren't told, because an old version
  still reports. Android's shared UI hides the card (its agent doesn't report `autoUpdate`).
- **Blocking does nothing.** A feed that's missing, unsigned or older does nothing, so blocking it keeps the installed
  version running and monitoring. An update can't be used to stop monitoring quietly.
- **One key** signs both feeds: Ed25519, public half `O0mSG0UbU8xfAzgrLH1yutCuH9SS2PlrRnzln4pOGUI=` (in
  `mac/project.yml` and `windows/src/update.rs`). The private half is kept outside this repository by the owner. Losing
  it means installed apps can't take another update until they're reinstalled by hand, so keep a backup.
- **Versions only go up.** Mac `CFBundleVersion` is Codemagic's build number; Windows compares `Cargo.toml`'s version.
  A versioned file is cached as immutable: never replace one, publish a new version.
- The Mac App Store build, when there is one, leaves Sparkle out.

## Publishing a release
1. Bump the version: `windows/Cargo.toml`, `mac/project.yml` (`MARKETING_VERSION`), and for Android
   `android/rust/Cargo.toml` + `versionCode`. Mac, Windows and Android betas share one version (0.3.1 on Dec 14).
2. Build: Codemagic `mac-release` (note the build number it prints) and GitHub Actions **Windows**.
3. Sign and stage: `scripts/publish-update.py windows SunshineSetup-<v>.exe --version <v> --key <key> --out out/` and
   `scripts/publish-update.py mac Sunshine.dmg --version <v> --build <build number> --key <key> --out out/`.
4. Upload with the printed `wrangler r2 object put` commands, the versioned file before its feed. Also replace the
   website's `downloads/SunshineSetup.exe` and `downloads/Sunshine.dmg` so new installs get the same build.
5. Check: `curl https://freesunshine.app/updates/windows.json` and `appcast.xml`, then watch a PC and a Mac log the
   update.
6. Upload the release-signed APK to R2 `downloads/Sunshine.apk`, add `docs/releases/<version>.md` (the release
   notes), then run Actions → **Release** with the version and the commit the builds came from. It makes the GitHub
   Release `v<version>` (a normal release marked Latest, titled "(beta)") from the files freesunshine.app serves, with SHA256SUMS.txt.
