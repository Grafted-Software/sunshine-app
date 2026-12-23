#!/bin/bash
# Checks, on Linux, the Swift that can be checked without Apple's SDK: a type-check, and an optimised build with
# every optimiser pass verified. See README.md beside this file.
#   scripts/linux-typecheck/check.sh            every check
#   SWIFTC=/path/to/swiftc scripts/linux-typecheck/check.sh
# Exit status 0 when every check is clean.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
OUT=$ROOT/.superpowers/sdd/typecheck
# The newest toolchain fetch-swift.sh has unpacked.
SWIFTC=${SWIFTC:-$(ls "$ROOT"/.superpowers/sdd/swift/*/usr/bin/swiftc 2>/dev/null | sort -V | tail -1)}
SWIFTC=${SWIFTC:-$(command -v swiftc || true)}
if [ -z "$SWIFTC" ] || [ ! -x "$SWIFTC" ]; then
  echo "No swiftc. Run scripts/linux-typecheck/fetch-swift.sh, or set SWIFTC." >&2
  exit 2
fi
echo "$("$SWIFTC" --version 2>/dev/null | head -1)"
rm -rf "$OUT" && mkdir -p "$OUT/modules"
failed=0

# 1. The stub modules, in the order they import each other.
for module in CoreGraphics ImageIO CoreML Vision os CryptoKit UserNotifications SensitiveContentAnalysis Security \
              SafariServices CoreMedia LocalAuthentication ScreenCaptureKit UIKit \
              Combine ManagedSettings FamilyControls DeviceActivity ManagedSettingsUI; do
  if ! "$SWIFTC" -emit-module -module-name "$module" -parse-as-library "$HERE/stubs/$module.swift" -I "$OUT/modules" \
       -emit-module-path "$OUT/modules/$module.swiftmodule" -swift-version 5 > "$OUT/stub-$module.txt" 2>&1; then
    echo "stub module $module doesn't build: see $OUT/stub-$module.txt"
    failed=1
  fi
done

# Foundation's networking is its own module on Linux; the app's files only import Foundation.
COMMON=(-swift-version 5 -I "$OUT/modules" -Xfrontend -import-module -Xfrontend FoundationNetworking)
# ProcessStats (mach task info) can't be built on Linux: shims/Shims.swift stands in for it.
CORE=$(find "$ROOT/Core" -name "*.swift" | grep -v "/ProcessStats.swift$" | sort)

# compile <name> <log name> <swiftc arguments…>: runs the compiler and reports its errors, or its crash. A compiler
# that fails one of its own checks prints no "error:" line, so the exit status counts too.
compile() {
  local name=$1 log=$OUT/$2.txt
  shift 2
  # In a subshell, so the shell's own "Aborted" line for a compiler that aborts stays out of the report.
  ( "$SWIFTC" "$@" > "$log" 2>&1 ) 2> /dev/null
  local code=$? errors
  errors=$(grep -c "error:" "$log" || true)
  if [ "$code" = "0" ] && [ "$errors" = "0" ]; then
    echo "$name: clean"
    return
  fi
  failed=1
  echo "$name: FAILED (exit $code, $errors error lines; all of it in ${log#"$ROOT"/})"
  grep "error:" "$log" | grep -v "^ " | sed "s|$ROOT/||" | sort -u | head -40
  # The compiler's own failure: which of its checks, in which function, after which pass.
  grep -m1 -A1 "SIL verification failed" "$log" | cut -c1-220
  grep -m1 -A1 "^In function" "$log" | cut -c1-220
  grep -m1 "While running pass" "$log" | sed 's/^[0-9. \t]*//' | cut -c1-220
}
# typecheck <name> <log name> <module name> <files…>
typecheck() {
  local name=$1 log=$2 module=$3
  shift 3
  compile "$name" "$log" -typecheck "${COMMON[@]}" -module-name "$module" "$@"
}
# optimised <name> <log name> <module name> <files…>: the whole module at -O, as Xcode archives it, with the SIL
# verified after every pass. This is where a compiler bug the code trips over shows (README, "Why an optimised build").
optimised() {
  local name=$1 log=$2 module=$3
  shift 3
  compile "$name, optimised" "$log" -c -O -wmo -Xfrontend -sil-verify-all "${COMMON[@]}" -module-name "$module" "$@" \
    -o "$OUT/$log.o"
}

# 2. The Safari extension target as Xcode compiles it: Core and the Safari handler, nothing from App/ (project.yml).
#    Stage2ModelStore is App's, so its shim is left out: a use of it from Core or the handler fails here.
sed '/^\/\/\/ `App\/Detection\/Stage2ModelStore.swift`/,/^}/d' "$HERE/shims/Shims.swift" > "$OUT/CoreShims.swift"
SAFARI=($CORE "$ROOT/Safari/SafariWebExtensionHandler.swift" "$OUT/CoreShims.swift")
typecheck "The Safari extension target (Core, the Safari handler)" safari SafariExtension "${SAFARI[@]}"
optimised "The Safari extension target" safari-opt SafariExtension "${SAFARI[@]}"

# 3. Screen share's scoring (App/Capture/FrameScorer.swift, shared with the Mac since Dec 7) whole, and the iOS
#    manager's shortcut members lifted out of their class, with Core, the handler and the stage 2 classifier.
LIFT="shortcutStartSharing endShortcutCover newShortcutApp askIfMonitored answerShortcutQuestion askFirstCheckIn appDidEnterBackground"
SCREEN=($CORE "$ROOT/Safari/SafariWebExtensionHandler.swift" "$ROOT/App/Detection/Stage2Classifier.swift" "$ROOT/Shared/CaptureLaunch.swift"
        "$ROOT/App/Capture/FrameScorer.swift" "$ROOT"/ScreenTime/*.swift "$ROOT/App/Blocking/AppBlocker.swift"
        "$HERE/shims/Shims.swift" "$HERE/shims-screen/ScreenShims.swift" "$OUT/Lifted.swift")
if python3 "$HERE/extract.py" "$ROOT/App/ScreenCaptureManager.swift" "$OUT/Lifted.swift" $LIFT > "$OUT/lift.txt" 2>&1; then
  typecheck "Stage2Classifier, FrameScorer and the manager's $LIFT" screen SunshineCheck "${SCREEN[@]}"
  optimised "Stage2Classifier, FrameScorer and the manager's members" screen-opt SunshineCheck "${SCREEN[@]}"
else
  failed=1
  cat "$OUT/lift.txt"
fi

# 4. BlindEval, the Mac tool, with its own Stage2ModelStore.
BLINDEVAL=($CORE "$ROOT/App/Detection/Stage2Classifier.swift" "$ROOT/BlindEval/Sources/Stage2ModelStore.swift" "$ROOT/BlindEval/Sources/FeatureRecorder.swift"
           "$ROOT/BlindEval/Sources/main.swift" "$OUT/CoreShims.swift")
typecheck "BlindEval" blindeval BlindEval "${BLINDEVAL[@]}"
optimised "BlindEval" blindeval-opt BlindEval "${BLINDEVAL[@]}"

# 5. The Screen Time extension targets as Xcode compiles them (project.yml), so a type one of them doesn't compile
#    fails here.
APPGROUP=$HERE/shims-screentime/AppGroup.swift
typecheck "The activity monitor target" activitymonitor SunshineActivityMonitor "$ROOT"/ActivityMonitor/*.swift \
  "$ROOT"/ScreenTime/*.swift "$ROOT/Shared/CaptureLaunch.swift" "$APPGROUP"
typecheck "The block screen target" shieldconfig SunshineShieldConfig "$ROOT"/ShieldConfig/*.swift
typecheck "The block screen's buttons target" shieldaction SunshineShieldAction "$ROOT"/ShieldAction/*.swift \
  "$ROOT/Shared/CaptureLaunch.swift" "$APPGROUP"

# 6. Tests that run: Foundation-only Core files with their checks (tests/<name>/main.swift), built and run here.
#    KeywordSupport: the 1.7.7 keyword rule (which word counts, and Safari's page support).
#    FreepikHead: the head's file and its rule, with the numbers Windows expects.
#    ReportedImages: 1.7.10, an image Safari reported isn't reported again.
#    CaptureConfirm: 1.7.11, screen share's "a report needs two captures" (the next capture confirms).
#    SafariSetup: Dec 23, what Safari's setup asks for next and when it's done, for the iPhone and the Mac.
for test in Detection/KeywordSupport Detection/Stage2Rules Detection/FreepikHead Detection/ReportedImages \
            Detection/CaptureConfirm Capture/SafariSetup; do
  source=$ROOT/Core/$test.swift
  test=${test#*/}
  if "$SWIFTC" -swift-version 5 "$source" "$HERE/tests/$test/main.swift" \
       -o "$OUT/test-$test" > "$OUT/test-$test.txt" 2>&1 && "$OUT/test-$test" >> "$OUT/test-$test.txt" 2>&1; then
    echo "$(tail -1 "$OUT/test-$test.txt")"
  else
    failed=1
    echo "$test tests: FAILED (all of it in ${OUT#"$ROOT"/}/test-$test.txt)"
    grep -E "error:|FAILED" "$OUT/test-$test.txt" | head -20
  fi
done

#    AskFirst (Dec 22): the monitored apps' blocking, all of it (ScreenTime/, the activity monitor extension and the
#    app's AppBlocker), on a pretend phone (tests/AskFirst/Phone.swift) with Screen Time's stubs. In UTC: a Screen Time
#    window can't start the day before, so the time of day counts.
objects=()
for module in os Combine ManagedSettings FamilyControls DeviceActivity; do
  "$SWIFTC" -c -module-name "$module" -parse-as-library "$HERE/stubs/$module.swift" -I "$OUT/modules" -swift-version 5 \
    -o "$OUT/$module.o" > "$OUT/object-$module.txt" 2>&1
  objects+=("$OUT/$module.o")
done
if "$SWIFTC" -swift-version 5 -O -I "$OUT/modules" "$ROOT"/ScreenTime/*.swift "$ROOT"/ActivityMonitor/*.swift \
     "$ROOT/App/Blocking/AppBlocker.swift" "$ROOT/Core/Capture/CaptureIDs.swift" "$ROOT/Core/Capture/CaptureLog.swift" \
     "$ROOT/Core/Detection/CaptureConfirm.swift" "$ROOT/Shared/CaptureLaunch.swift" "$APPGROUP" "$HERE"/tests/AskFirst/*.swift "${objects[@]}" \
     -o "$OUT/test-AskFirst" > "$OUT/test-AskFirst.txt" 2>&1 \
   && (cd "$OUT" && XDG_CONFIG_HOME="$OUT" TZ=UTC ./test-AskFirst) >> "$OUT/test-AskFirst.txt" 2>&1; then
  echo "$(tail -1 "$OUT/test-AskFirst.txt")"
else
  failed=1
  echo "AskFirst tests: FAILED (all of it in ${OUT#"$ROOT"/}/test-AskFirst.txt)"
  grep -E "error:|FAILED" "$OUT/test-AskFirst.txt" | head -20
fi

# 7. Syntax of every Swift file in the repository (this needs no imports, so it covers SwiftUI and UIKit code too).
syntax=0
while IFS= read -r file; do
  if ! "$SWIFTC" -frontend -parse "$ROOT/$file" > "$OUT/parse.txt" 2>&1 || grep -q "error:" "$OUT/parse.txt"; then
    syntax=$((syntax + 1))
    echo "syntax: $file"
    grep "error:" "$OUT/parse.txt" | head -5
  fi
done < <(cd "$ROOT" && git ls-files '*.swift' | grep -v "^scripts/linux-typecheck/")
if [ "$syntax" != "0" ]; then failed=1; echo "Syntax: $syntax files with errors"; else echo "Syntax of every Swift file: clean"; fi

[ "$failed" = "0" ] && echo "All clean (this is not the Apple build: see scripts/linux-typecheck/README.md)."
exit $failed
