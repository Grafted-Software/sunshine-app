#!/usr/bin/env bash
# Build the Android APK, install it over the copy on a connected phone (adb install -r), start it and follow its log.
#
#   android/scripts/run-on-device.sh             build arm64, install, launch, logcat for the app's process
#   android/scripts/run-on-device.sh --no-build  install the APK already built
#   android/scripts/run-on-device.sh --log       only follow the log of the running app
#   android/scripts/run-on-device.sh --no-log    stop after launching
#
# Signing: a phone only takes an update signed with the key its installed copy has, so the script signs with the
# release key. Keep the keystore and its passwords outside the repository, in a file of shell assignments:
#
#   SUNSHINE_KEYSTORE=/path/to/keystore.jks       (optional: defaults to a .jks beside the env file)
#   SUNSHINE_KEYSTORE_PASSWORD=...
#   SUNSHINE_KEY_ALIAS=...
#   SUNSHINE_KEY_PASSWORD=...
#
# found at $SUNSHINE_SIGNING_ENV (default ~/.config/sunshine-android/signing.env). Without it the APK is signed with the
# debug key, which only installs on a phone without a release-signed copy; pass --debug-key to allow that.
#
# Tools: JDK 17+ (JAVA_HOME, or Homebrew's openjdk@21), the Android SDK (ANDROID_HOME, default ~/Library/Android/sdk)
# with platform 36 and NDK 28.2.13676358, Rust with the Android targets, cargo-ndk, and adb. See android/README.md.
# ANDROID_SERIAL picks the phone when more than one is connected.
set -euo pipefail

PACKAGE=com.graftedsoftware.sunshine
ABIS=${SUNSHINE_ABIS:-arm64-v8a}
build=1 install=1 log=1 debug_key=0
for arg in "$@"; do
  case "$arg" in
    --no-build) build=0 ;;
    --log) build=0 install=0 ;;
    --no-log) log=0 ;;
    --debug-key) debug_key=1 ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

android_dir=$(cd "$(dirname "$0")/.." && pwd)
apk="$android_dir/app/build/outputs/apk/release/app-release.apk"

# Tools on PATH, whatever shell this runs from.
export ANDROID_HOME=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}
[ -d "$HOME/.cargo/bin" ] && PATH="$HOME/.cargo/bin:$PATH"
for rustup_bin in /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin; do
  [ -d "$rustup_bin" ] && PATH="$rustup_bin:$PATH"
done
[ -d "$ANDROID_HOME/platform-tools" ] && PATH="$ANDROID_HOME/platform-tools:$PATH"
if [ -z "${JAVA_HOME:-}" ]; then
  for candidate in /opt/homebrew/opt/openjdk@21 /usr/local/opt/openjdk@21; do
    [ -x "$candidate/bin/java" ] && { JAVA_HOME="$candidate/libexec/openjdk.jdk/Contents/Home"; break; }
  done
  [ -z "${JAVA_HOME:-}" ] && JAVA_HOME=$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)
  export JAVA_HOME
fi
export PATH

command -v adb >/dev/null || { echo "adb not found (install the SDK's platform-tools)" >&2; exit 1; }

devices=$(adb devices | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')
if [ -z "${ANDROID_SERIAL:-}" ]; then
  [ "$devices" = 0 ] && { echo "No phone over adb. Plug it in and allow USB debugging." >&2; exit 1; }
  [ "$devices" -gt 1 ] && { echo "More than one device: set ANDROID_SERIAL (adb devices -l)." >&2; exit 1; }
fi

if [ "$build" = 1 ]; then
  [ -n "${JAVA_HOME:-}" ] || { echo "No JDK 17+ found: set JAVA_HOME" >&2; exit 1; }
  signing_env=${SUNSHINE_SIGNING_ENV:-$HOME/.config/sunshine-android/signing.env}
  if [ -f "$signing_env" ]; then
    set -a; . "$signing_env"; set +a
    if [ -z "${SUNSHINE_KEYSTORE:-}" ]; then
      SUNSHINE_KEYSTORE=$(ls "$(dirname "$signing_env")"/*.jks 2>/dev/null | head -1)
      export SUNSHINE_KEYSTORE
    fi
  fi
  if [ -z "${SUNSHINE_KEYSTORE:-}" ] || [ ! -f "$SUNSHINE_KEYSTORE" ]; then
    if [ "$debug_key" = 1 ]; then
      echo "Signing with the debug key."
    else
      echo "No release keystore (looked for $signing_env). Pass --debug-key to sign with the debug key." >&2
      exit 1
    fi
  fi
  (cd "$android_dir" && ./gradlew -Psunshine.abis="$ABIS" assembleRelease)
fi

if [ "$install" = 1 ]; then
  [ -f "$apk" ] || { echo "No APK at $apk: build first." >&2; exit 1; }
  echo "Installing $(basename "$apk") on $(adb shell getprop ro.product.model | tr -d '\r')..."
  adb install -r "$apk"
  adb logcat -c || true
  adb shell am start -n "$PACKAGE/.MainActivity" >/dev/null
fi

[ "$log" = 1 ] || exit 0

# Follow the app's own process; if it dies, wait for it to start again.
while :; do
  pid=""
  for _ in $(seq 1 30); do
    pid=$(adb shell pidof -s "$PACKAGE" 2>/dev/null | tr -d '\r' || true)
    [ -n "$pid" ] && break
    sleep 1
  done
  [ -n "$pid" ] || { echo "$PACKAGE isn't running." >&2; exit 1; }
  echo "--- logcat for $PACKAGE (pid $pid), Ctrl-C to stop"
  adb logcat -v color --pid="$pid" || true
  # logcat exits when the process goes; show a crash if there was one, then look for the next process.
  adb logcat -d -b crash -t 40 2>/dev/null | grep -A40 "Process: $PACKAGE" | tail -40 || true
done
