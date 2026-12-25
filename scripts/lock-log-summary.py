#!/usr/bin/env python3
"""What happened at each lock and unlock, from the app's console log (Settings -> Diagnostics -> share the log).
Stdlib only. For the 1.7.1 lock tests (the on-device test checklist, Developer -> Lock and background audio).

  lock-log-summary.py <console.log> [--tz=-05:00] [--all]

Prints a timeline of the lock-related lines, each with its time since the share stop that started it, then one row per
stop (its code, and whether it was a lock: -3817 stops are told apart by `stop-classified lock|user` since 1.7.3): how long the share was paused, whether a grace left apps open and how it ended (Sunshine woke, the shortcut,
the backstop, a hold, the share back), whether the backstop fired while the phone was locked, and whether the share
came back without the consent prompt. --tz shows local times (the log is UTC); --all keeps every line in the timeline.

Lines read (App/ScreenCaptureManager.swift, ScreenTime/LockGrace.swift, ScreenTime/AskFirst.swift,
Shared/CaptureLaunch.swift, App/AppIntents/SunshineShortcuts.swift):
  stream-stopped code=          stop-or-lock waiting      stop-classified lock|user|resumed reason=   paused-for-lock code=      relock-check unlocked    resume-after-unlock
  startCapture-call | -ok | -error | -watchdog            resume-missing-filter    picker-present   stop-requested
  lock-grace start code= mode= hold= picked= backstop= reshield-on-wake= shortcut-resume= locked=
  lock-grace end reason= after=Ns locked=                 lock-grace skipped blocking=0|picked=0
  lock-backstop armed threshold= | arm-failed | stopped | interval-start | interval-end-on-stop
  lock-backstop threshold|interval-end shielded= after= locked= sharing= | ... ignored grace=0
  lock-backstop threshold-early|threshold-locked after-arm=Ns rearm= locked=              (watching again)
  lock-unlock-check armed count= last-in=Ns | locked|unlocked after=Ns pending= | shielded= after=Ns locked= sharing=
                                (unlocked: the first look, which may be a glance at the lock screen; shielded: the second)
  lock-wake signal= state= can-resume= reshield-on-wake= app= locked= audio=0|1          (audio=1: acts 10 s later)
  lock-wait audio=0|1 grace=0|1                          (20 s after a lock, Sunshine still awake: is other audio on?)
  lock-signal protected-data-available|unavailable       lock-shortcut-check sharing= grace= state= resume= ...
  lock-setting ...              shortcut-is-screen-shared 0|1 [just-skipped] [asks=0|1]   (asks: does Sunshine know this app as monitored?)
  shield-start pressed          shield-start opened ms=                                  (the block screen, Dec 22)
  shortcut-start-sharing OUTCOME sharing= state=          picker-closed after-start       developer-close-picker 0|1
  ask-first check-in from= was=rest|blocked|all-day|locked-open can-ask=0|1 ms=          (ask first, Dec 22)
  ask-first blocked for=Ns      ask-first block-end late=Ns locked= after-unlock=0|1 rest|open-while-locked|blocked-again
  ask-first block-use after=Ns event=15s|60s safari=0|1 still-there|too-soon|ignored            (blocked, and Screen Time counted use)
  ask-first block-any-use after=Ns                       (blocked, and a minute of any app at all: has the user left the block screen?)
  ask-first use-reached after=Ns event=15s|60s safari=0|1 blocked-all-day|too-soon|watching|ignored   ask-first on|off | ... arm-failed
                                (too-soon: a minute counted at once is the day's earlier use, so it's counted again)
  ask-first app pressed token=none|unknown|chosen paired=0|1 holds=0|1 named=Ns|no       (Start on an app's block screen, Dec 23)
  ask-first app named again=0|1 length= left=Ns|no       ask-first app paired open-between-shares=N   (the shortcut asks for it from now on)
  resume-failed reason=error|watchdog|missing-filter launch=0|1 [show-picker | app=]   (1.7.2; launch= 1.7.4)
  resume-saved launch= state= back= app=    resume-for-launch adopted back=    quick-action share launch=cold|warm   (1.7.4)
  startCapture-ok [resumed launch=0|1]      startCapture-watchdog after=Ns resume=0|1   (1.7.4)
  resume-activity start|update paused=|end reason=|start-failed|none-to-update|disabled-in-settings  (1.7.2; from 1.7.4 only end reason=removed)
  picker-filter | picker-cancel
"""
import argparse
import datetime as dt
import re
import sys

KEEP = re.compile(
    r"^(stream-stopped|stop-or-lock|stop-classified|paused-for-lock|relock-check|resume-|startCapture-|"
    r"picker-|developer-close-picker|stop-requested|lock-|shield-|ask-first|shortcut-|quick-action|fail )"
)
STAMP = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z) (.*)$")


def fields(message):
    return dict(re.findall(r"([\w-]+)=(\S+)", message))


def parse(path):
    out = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            match = STAMP.match(raw.rstrip("\n"))
            if not match:
                continue
            when = dt.datetime.strptime(match.group(1).replace("Z", "+0000"), "%Y-%m-%dT%H:%M:%S.%f%z") \
                if "." in match.group(1) else dt.datetime.strptime(match.group(1).replace("Z", "+0000"), "%Y-%m-%dT%H:%M:%S%z")
            out.append((when, match.group(2)))
    out.sort(key=lambda item: item[0])
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("log")
    parser.add_argument("--tz", default="+00:00", help="UTC offset for shown times, e.g. -05:00")
    parser.add_argument("--all", action="store_true", help="every line in the timeline, not only lock lines")
    args = parser.parse_args()
    sign = -1 if args.tz.startswith("-") else 1
    hours, minutes = args.tz.lstrip("+-").split(":")
    zone = dt.timezone(sign * dt.timedelta(hours=int(hours), minutes=int(minutes)))

    lines = parse(args.log)
    if not lines:
        sys.exit("no stamped lines in that file")

    locks = []  # one dict per lock stop
    current = None
    print("Timeline (seconds since the lock that started it):")
    for when, message in lines:
        if not args.all and not KEEP.match(message):
            continue
        info = fields(message)
        if message.startswith("stream-stopped"):
            # -3821/-3805/-3804 are locks; -3817 (userStopped) is a lock on iOS 27 too (field testing),
            # told apart by the next stop-classified line (1.7.3).
            code = info.get("code")
            kind = "lock" if code in ("-3821", "-3805", "-3804") else ("user?" if code == "-3817" else "other")
            current = {"at": when, "code": code, "kind": kind, "grace": None, "end": None, "backstop": None,
                       "resumed": None, "wakes": [], "shortcuts": [], "launch": False}
            locks.append(current)
        offset = f"+{(when - current['at']).total_seconds():7.1f}s" if current else "         "
        print(f"  {when.astimezone(zone):%m-%d %H:%M:%S} {offset}  {message}")
        if current is None:
            continue
        if message.startswith("stop-classified"):
            current["kind"] = message.split()[1]
        elif message.startswith("lock-grace start"):
            current["grace"] = info.get("mode", "?")
        elif message.startswith("lock-grace end"):
            current["end"] = (info.get("reason", "?"), info.get("after", "?"), info.get("locked", "?"))
            if info.get("reason") == "launch":
                current["launch"] = True
        elif message.startswith("lock-backstop") and message.split()[1] in ("threshold", "interval-end"):
            current["backstop"] = (message.split()[1], info.get("after", "?"), info.get("locked", "?"), info.get("shielded", "?"))
            if "ignored" not in message and current["end"] is None:
                current["end"] = ("backstop-" + message.split()[1], info.get("after", "?"), info.get("locked", "?"))
        elif message.startswith("lock-unlock-check shielded") and current["end"] is None:
            current["end"] = ("unlock-check", info.get("after", "?"), info.get("locked", "?"))
        elif message.startswith("lock-wake"):
            current["wakes"].append(info.get("signal", "?"))
        elif message.startswith("lock-shortcut-check"):
            current["shortcuts"].append(info.get("resume", "?") + "/" + info.get("state", "?"))
        elif message.startswith("startCapture-ok") and current["resumed"] is None:
            current["resumed"] = (when - current["at"]).total_seconds()
        elif message.startswith("picker-present") and current["resumed"] is None:
            current["resumed"] = "consent"

    print()
    print(f"{len(locks)} share stop(s):")
    print("  stopped at      code   kind   grace   ended by (after, locked)          backstop (after, locked, shielded)  wakes / shortcut  share back")
    for lock in locks:
        end = "-" if not lock["end"] else f"{lock['end'][0]} ({lock['end'][1]}, locked={lock['end'][2]})"
        backstop = "-" if not lock["backstop"] else \
            f"{lock['backstop'][0]} ({lock['backstop'][1]}, locked={lock['backstop'][2]}, {lock['backstop'][3]})"
        resumed = lock["resumed"]
        back = "no" if resumed is None else ("consent prompt" if resumed == "consent" else f"saved choice +{resumed:.0f}s")
        if lock["launch"]:
            back += " (app relaunched)"
        wakes = ",".join(lock["wakes"]) or "-"
        if lock["shortcuts"]:
            wakes += " / " + ",".join(lock["shortcuts"])
        print(f"  {lock['at'].astimezone(zone):%m-%d %H:%M:%S}  {lock['code'] or '?':6} {lock['kind']:6} {lock['grace'] or 'off':6}  {end:34} {backstop:35} {wakes:17} {back}")


if __name__ == "__main__":
    main()
