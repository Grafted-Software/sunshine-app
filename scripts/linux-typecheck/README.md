# A Linux check for the Swift that doesn't need Apple's SDK

There is no Apple compiler outside Codemagic, and the owner starts every build by hand, so a typo costs a failed
build. This catches most of them first: a type-check, and an optimised build with the compiler checking its own
work. It is not the Apple build: read "What it doesn't cover".

Made Nov 27, 2026 for iOS 1.7.6 (field testing), whose Safari handler, screen-share scoring and blind-eval
changes were type-checked with it before the first Codemagic build. That build failed all the same, compiling the
Safari extension, so the optimised builds and Swift 6.4 were added the same day ("Why an optimised build").

## Run it

```
scripts/linux-typecheck/fetch-swift.sh     # once per machine: Swift 6.4.0 for Ubuntu 24.04 x86_64, about 1.1 GB
scripts/linux-typecheck/check.sh           # about three minutes
```

`check.sh` uses the newest toolchain `fetch-swift.sh` has unpacked into `.superpowers/sdd/swift/` (git-ignored), or
`swiftc` on the `PATH`, or `SWIFTC=/path/to/swiftc`, and says which version on its first line. Keep it at the Swift
of the Xcode that Codemagic builds with (the build log's first line; Xcode 27.0 goes with Swift 6.4). It writes to
`.superpowers/sdd/typecheck/` (git-ignored) and runs one compile at a time. It prints one line per check and exits 0
when all are clean:

1. **The Safari extension target, as Xcode compiles it:** every file in `Core/` (but `ProcessStats.swift`) and
   `Safari/SafariWebExtensionHandler.swift`, and nothing from `App/` (`project.yml`: the target's sources are `Safari`
   and `Core`). So a use of an app-only type from `Core/` or the handler fails here.
2. **`Stage2Classifier` and screen share's scoring:** `App/Capture/FrameScorer.swift` (Dec 7: `detect`, `deciding`,
   `runStage2`, `stage2Crops`, `overrule`, `neutralRule` and the rest, moved out of the iOS manager so the Mac client
   shares them), compiled whole, plus the Start Sharing shortcut's `shortcutStartSharing` with its question
   (`askIfMonitored`), `askFirstCheckIn` and `appDidEnterBackground`, lifted out of `App/ScreenCaptureManager.swift` by
   `extract.py` (the class itself needs UIKit, ScreenCaptureKit and Objective-C selectors; `LIFT` in `check.sh` has the
   whole list), with `Shared/CaptureLaunch.swift`, `ScreenTime/`, `AppBlocker`, a
   `UIApplication` stub, Core, the handler and `App/Detection/Stage2Classifier.swift`. `screen-members.swift` declares
   what the lifted members use from the rest of the class. An error names a line in
   `.superpowers/sdd/typecheck/Lifted.swift` or in `FrameScorer.swift`; the `// MARK:` line above each lifted member
   gives its lines in the real file. The Mac's own
   `mac/Sources/Capture/ScreenCaptureManager.swift` needs ScreenCaptureKit and AppKit, so only step 6 checks it.
3. **BlindEval:** `BlindEval/Sources` with the same Core files.
4. **The Screen Time extensions, as Xcode compiles them** (Dec 22): the activity monitor, the block screen and its
   buttons, each with the files `project.yml` gives its target.
5. **Tests that run** (1.7.7): a Foundation-only file from `Core/` built with its checks in `tests/<name>/main.swift`
   and run. `KeywordSupport` holds the keyword rule (which listed word counts, and Safari's page support); `Stage2Rules` (1.7.9) screen share's rules for stage 2's explicit score (Marqo's floor, Urgent needs both); `CaptureConfirm` (1.7.11) screen share's "a report needs two captures". Put a
   decision there when it can be tested this way, as Windows puts its in `core`. `AskFirst` (Dec 22) runs the whole of
   the monitored apps' blocking (`ScreenTime/`, the activity monitor extension, `AppBlocker`) on a pretend phone
   (`tests/AskFirst/Phone.swift`: its clock, its lock, its user and iOS's Screen Time as field testing has seen it):
   each case by name, then 60 phones doing anything in any order. Change what iOS is found to do there first.
6. **Syntax of every Swift file** in the repository (`swiftc -frontend -parse` needs no imports, so this includes the
   SwiftUI views and the extensions).

Each of 1 to 3 is checked twice: a type-check, then **optimised** (`-O`, whole module, as Xcode archives, with
`-sil-verify-all`: the compiler verifies its intermediate code after every optimiser pass). A failed check prints the
errors, or for a compiler that failed its own verification, which check, in which function and after which pass.

## Why an optimised build

1.7.6's first archive failed in "SwiftCompile … (in target 'SafariExtension')" though every file type-checked, here
and with the same Swift 6.4. The step log the owner sent had no error line, so what stopped Apple's compiler isn't
known for certain. What was found, in that target: one line, `CaptureDefaults.vision(overruled ? nil : addOn)`, an
optional array chosen by `?:` and passed straight into a call. From it Swift 6.4's optimiser (the SimplifyCFG pass,
in `SafariChecker.classify`, where the line ends up after inlining) makes intermediate code that fails the compiler's
own verification. Swift 6.1.2 doesn't, and nor does 1.7.5's code on 6.4. A type-check never runs the optimiser, and
only an archive (Release) build does. The fix was to make it two calls (`overruled ? vision(nil) : vision(addOn)`),
after which every check here is clean.

swift.org's Linux compilers run that verification by default, so here the build stops with "SIL verification
failed". Apple's don't, so there the same thing may crash the compiler with no error line, build wrongly, or do no
harm (with the verification switched off, `-sil-verify-none`, the Linux compiler finished this build). Either way
the code shouldn't depend on it.

So: when an optimised check fails with no `error:` line, the compiler has tripped over valid code. Find the line by
halving the function named (rewrite or stub out half, run again; one check takes 20 seconds), then write it another
way and leave a comment saying why. A shape to be wary of: a non-trivial value (an array, a string, a struct holding
one) chosen by `?:` inside a call's argument list, in a function that tests the same condition more than once.

## How it works

- `stubs/` holds one small Swift module per Apple framework the checked files import (Vision, CoreML, CoreGraphics,
  ImageIO, SensitiveContentAnalysis, Security, UserNotifications, SafariServices, CryptoKit, os, the Screen Time ones,
  and empty ones for the screen-share imports): the types and members the code uses, with bodies that do nothing.
  Screen Time's do a little for the test that runs: `ManagedSettings` keeps the shields by store name, and
  `DeviceActivity` keeps what is monitored and refuses what iOS refuses (a window under 15 minutes, a 21st activity).
- `shims/Shims.swift` stands in for what can't be built on Linux (`Stage2ModelStore`'s background downloads,
  `ProcessStats`' mach calls, the class Xcode generates from `NSFW.mlmodel`) and for what Foundation lacks there
  (App Group containers, file coordination, `URLSession.bytes(from:)`).
- Foundation's networking is a separate module on Linux, so it is imported for every file.

## When it reports an error

- **"FAILED (exit 134, 0 error lines)" on an optimised check:** see "Why an optimised build".

- **In a stub or shim** ("cannot find X in scope", "has no member"): the code started using an API the stubs don't
  have. Add it to the stub with the signature Apple documents, not a looser one.
- **"cannot find 'x' in scope" in `Lifted.swift`:** a lifted member uses a stored property or helper that isn't in
  `screen-members.swift`, or a new member should be lifted too (the `LIFT` list in `check.sh`).
- **Anything else** is almost always a real error the Apple compiler would report too.

## What it doesn't cover

- SwiftUI, UIKit, ScreenCaptureKit, WidgetKit and App Intents code: everything in `App/` but the files and members
  listed above, and the widget extension. Those are only syntax-checked. Have a reviewer read them as the compiler
  would.
- Apple's real signatures, availability and concurrency checks. The stubs were written from memory and are
  permissive, and the check runs in Swift 5 mode without the app's build settings. So a clean run is not a clean
  Apple build.
- Apple's compiler itself. The optimised builds use swift.org's Swift for Linux of the same version: the same
  optimiser, but another build of it, other code inlined from Foundation, and x86_64, not arm64. A problem in the
  optimiser can show here and not there, or the other way round.
- Anything at run time but the tests of step 5, and those only as far as the pretend phone is right about iOS.

Keep it honest: when the Codemagic build reports an error this check passed, add the missing strictness to the stub
(or a line here saying why it can't be caught).
