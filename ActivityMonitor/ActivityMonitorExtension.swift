import DeviceActivity
import Foundation
import ManagedSettings

/// Also the share's backstop (1.7.12, `ShareBackstop`): shields again after a
/// kill while sharing. And ask first's timers (Dec 22, `AskFirst`, Developer only):
/// the end of a block, and use of the apps that nobody was asked about.
///
/// The lock grace's backstop (1.7.1, Developer only): Screen Time runs this
/// even while Sunshine is suspended or killed. After the threshold's use of the
/// apps a grace left open, or at the day's end, it ends the grace and puts the
/// shields back (`LockGrace.backstopFired`). Kept tiny: the extension's memory
/// limit is a few MB.
final class ActivityMonitorExtension: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        guard activity == LockGrace.activity else { return }
        LockGrace.log("lock-backstop interval-start grace=\(LockGrace.isActive ? 1 : 0) locked=\(LockGrace.lockedState)")
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        if ShareBackstop.isCheck(activity) {
            ShareBackstop.checkFired(activity)
            return
        }
        if LockGrace.isUnlockCheck(activity) {
            LockGrace.unlockCheckFired(activity)
            return
        }
        if AskFirst.isBlockEnd(activity) {
            AskFirst.blockEnded(activity)
            return
        }
        if activity == ShareBackstop.activity {
            // Only the day's real end checks on the share; a stop from the app is ignored.
            if LockGrace.isNearIntervalEnd { ShareBackstop.fired(trigger: "interval-end") }
            return
        }
        guard activity == LockGrace.activity else { return }
        guard LockGrace.isNearIntervalEnd else {
            // Sent when the app stops the monitor: logged to learn whether it is.
            LockGrace.log("lock-backstop interval-end-on-stop grace=\(LockGrace.isActive ? 1 : 0)")
            return
        }
        LockGrace.backstopFired(trigger: "interval-end")
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        if activity == ShareBackstop.activity, event == ShareBackstop.event {
            ShareBackstop.fired(trigger: "threshold")
            return
        }
        if activity == AskFirst.watch, event == AskFirst.watchEvent {
            AskFirst.useReached()
            return
        }
        guard activity == LockGrace.activity, event == LockGrace.event else { return }
        LockGrace.backstopFired(trigger: "threshold")
    }
}
