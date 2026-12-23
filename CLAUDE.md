# Sunshine apps (GitHub `Grafted-Software/sunshine-app`)

Start here in a new session. Read these files first:

- `docs/PROJECT.md`: what Sunshine is, its architecture, and where everything lives.
- `CHANGELOG.md`: what shipped in each version.
- `docs/LEARNINGS.md`: gotchas found so far (signing, iOS APIs, CI).
- `docs/ROADMAP.md`: next steps, deferred items and future scope.

Specs and plans for each version are in `docs/superpowers/`. The server is `Grafted-Software/sunshine-server`.

## Rules that bind every change

- **No static prose in the UI.** Text is allowed only to say what a setting does or how to use it. The owner's own verbatim copy (onboarding "How it works" with its step titles and Always / Sharing badges, "It's time for a change", the App Monitoring lead line, its "add apps any time" line and its accountability partner line, the intro tagline, the Home Bible verses, the Sensitivity levels, warning, "What is this?" text and lowering alert, the content warning "Get this content off your screen", the Flagged events intro "These were captured by Sunshine…") is the exception.
- **Brand.** Every user-visible string says "Sunshine"; the long form "Sunshine Accountability" is for the App Store name and the mail sender. Bundle IDs (`com.graftedsoftware.sunshine*`), the App Group, the keychain group, the URL scheme (`sunshine://`), Swift identifiers and file names stay "sunshine". Names from the Soulair months (Oct to Nov 16, 2026) stay because they are identifiers: the `soulair-vision` model slot, `SoulairVision*` types, `soulairVision*` tuning fields, `.soulairmodel` bundles, log tokens such as `soulair-vision loaded`, and on Windows the crate name `soulair`, the mutex, pipe, window-class and DPAPI names and the installer's AppId. Since 0.1.0-beta.16 the Windows program is `Sunshine.exe`, its data `%LOCALAPPDATA%\Sunshine` and its Run-key value `Sunshine` (an update moves the old ones). Changing a bundle ID means a new App Store app.
- **Theme.** Calm sunshine: cream `#FBF7F0` and amber `#E8A33D` through the `Theme` tokens.
- **Parity across clients.** iOS, Mac and Windows (and later Android) must have feature and accuracy parity: the same sensitivity levels and copy, the same content reported at each level, the same keyword rules, warnings, partner behaviour and server tuning. Any detection or behaviour change on one client is carried to the others in the same piece of work (Windows: `windows/`, run its `cargo test` and `cargo check --target x86_64-pc-windows-msvc`; Android: `android/`, which compiles `windows/src/core` and shows `windows/ui`, so a change there reaches it too), or recorded as a parity gap in `docs/ROADMAP.md`. Keep shared definitions in one place (`Core/Detection/*.txt`, the server's `config/tuning.json`); Windows reads the keyword files directly, so changing their format changes Windows too.
- **Third-party notices.** A new bundled or downloaded model, or a dependency whose licence asks for a notice, goes into `Core/Licenses/ThirdPartyNotices.txt` (shown in Settings → Licenses), `NOTICE`, and on Windows `windows/models/NOTICE.md`.
- **Builds.** iOS and Mac build on the maintainer's Mac with Xcode 27 (since Dec 16, 2026; Codemagic is retired). `codemagic.yaml` still records each step and check (`ios-check` and `mac-check` compile, `ios-mvp` signs and uploads to TestFlight, `mac-release` makes the notarized DMG), and the local builds run the same steps. Real compile errors show up only on a Mac, so read the build's log.
- **Linux type-check harness:** `scripts/linux-typecheck/` covers Foundation-level files only, so SwiftUI/UIKit code needs careful review by eye.
- **Public repository.** Never commit secrets, signing material, device logs or anything a user sent. Outside pull requests aren't accepted yet (CONTRIBUTING.md).
