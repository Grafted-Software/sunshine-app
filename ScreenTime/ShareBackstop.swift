import DeviceActivity
import Foundation
import ManagedSettings

/// A kill while sharing (1.7.12): the share opens the monitored apps, and the
/// share lives in Sunshine's process, so a kill or crash ends it with the apps
/// still open until the next launch. While a share is active with blocking on,
/// the app watches the blocked apps' use with a DeviceActivity event; Screen
/// Time runs the SunshineActivityMonitor extension even with Sunshine killed.
/// After `thresholdSeconds` of their use the extension looks at the share's
/// heartbeat (written on every sampled frame): fresh, it watches the next
/// stretch of use; stale, the share is gone, so it shields again.
///
/// Compiled into the app and the extension, like `LockGrace`: everything is in
/// the App Group, and the keys mirror `CaptureDefaultsKeys`.
enum ShareBackstop {
    static let activity = DeviceActivityName("sunshine.shareBackstop")
    static let event = DeviceActivityEvent.Name("sunshine.shareBackstop.use")
    /// Use of the blocked apps before the extension checks on the share.
    static let thresholdSeconds = 60
    /// A heartbeat older than this means the share is gone. Frames come every
    /// 2–5 s while the share runs, so this leaves a wide margin.
    static let staleSeconds: TimeInterval = 120
    /// Dec 21 (the owner's log): the share went silent with no stop (Sunshine frozen,
    /// most likely at a lock) and the apps stayed open for 48 minutes; the use event
    /// above never came. These checks are by time: while frames come, the app keeps a
    /// Screen Time window ending `checkAheadSeconds` out, pushed forward every
    /// `checkPushSeconds`. If Sunshine stops pushing, the window ends and the extension
    /// looks at the heartbeat (`checkFired`). It chains further checks under the other
    /// name, never the one that just ended (that one never fires, Dec 20).
    static let checks = [DeviceActivityName("sunshine.shareBackstop.check.a"), DeviceActivityName("sunshine.shareBackstop.check.b")]
    static let checkAheadSeconds: TimeInterval = 60
    static let checkPushSeconds: TimeInterval = 20
    static let checkChainSeconds: TimeInterval = 30

    private enum Keys {
        static let armed = "shareBackstopArmed"
        static let checkEnds = "shareBackstopCheckEnds"
        static let lastHeartbeatAt = "lastHeartbeatAt"
        static let broadcastState = "broadcastState"
    }

    private static let appGroup = "group.com.graftedsoftware.sunshine"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static var armed: Bool {
        get { defaults?.bool(forKey: Keys.armed) ?? false }
        set { defaults?.set(newValue, forKey: Keys.armed) }
    }

    // MARK: - The app

    /// The share is active: watch the blocked apps, if blocking is on.
    /// Idempotent; called on every broadcast transition.
    static func arm() {
        guard LockGrace.blockingEnabled else {
            disarm()
            return
        }
        guard !armed else { return }
        if start() {
            armed = true
            LockGrace.writeProbe()
            armCheck(checks[0], in: checkAheadSeconds)
            LockGrace.log("share-backstop armed threshold=\(thresholdSeconds)s check-ahead=\(Int(checkAheadSeconds))s")
        }
    }

    /// The app, on each sampled frame: keeps the time check ahead, at most every
    /// `checkPushSeconds`. Capture's processing queue only (`lastPush`).
    private static var lastPush: TimeInterval = 0

    static func pushCheck() {
        let now = ProcessInfo.processInfo.systemUptime
        guard armed, lastPush == 0 || now - lastPush >= checkPushSeconds else { return }
        lastPush = now
        armCheck(checks[0], in: checkAheadSeconds)
    }

    /// The share ended in the app (or the app launched): the app shields itself.
    static func disarm() {
        guard armed else { return }
        armed = false
        checkEnds = [:]
        DeviceActivityCenter().stopMonitoring([activity] + checks)
        LockGrace.log("share-backstop stopped")
    }

    // MARK: - The extension

    /// The threshold was reached, or the day's interval ended.
    static func fired(trigger: String) {
        guard armed else {
            DeviceActivityCenter().stopMonitoring([activity])
            return
        }
        let age = heartbeatAge
        let ageText = age.isFinite ? "\(Int(age))s" : "none"
        if LockGrace.sharing && age < staleSeconds {
            // Alive: an event fires once per interval, so start again to watch the next stretch.
            DeviceActivityCenter().stopMonitoring([activity])
            armed = start()
            LockGrace.log("share-backstop \(trigger) alive heartbeat=\(ageText) rearmed=\(armed ? 1 : 0)")
            return
        }
        shieldNow(trigger: trigger, ageText: ageText)
    }

    /// The share is gone: shields as blocking says, and the state says so too.
    private static func shieldNow(trigger: String, ageText: String) {
        armed = false
        checkEnds = [:]
        DeviceActivityCenter().stopMonitoring([activity] + checks)
        // The share is gone: say so, so the shields (and anything reading the state) agree.
        if LockGrace.sharing {
            defaults?.set("interrupted", forKey: Keys.broadcastState)
        }
        // A grace with no backstop of its own (Hold mode, or Sunshine frozen partway
        // through a stop, Dec 18) would keep the apps open until Sunshine runs again.
        if LockGrace.isActive && !LockGrace.backstopArmed {
            LockGrace.end(reason: "share-backstop")
        }
        let on = LockGrace.blockingEnabled
        LockGrace.applyShields(
            to: ManagedSettingsStore(named: LockGrace.storeName),
            selection: LockGrace.blockedSelection,
            on: on
        )
        LockGrace.log("share-backstop \(trigger) shielded=\(on ? 1 : 0) heartbeat=\(ageText)")
    }

    /// The extension: a time check's window ended. An end well before the planned one
    /// came from a push replacing the window, or a stop, and is ignored.
    static func checkFired(_ name: DeviceActivityName) {
        var ends = checkEnds
        guard let endsAt = ends[name.rawValue], Date() >= endsAt.addingTimeInterval(-5) else { return }
        ends[name.rawValue] = nil
        checkEnds = ends
        guard armed else { return }
        let age = heartbeatAge
        let ageText = age.isFinite ? "\(Int(age))s" : "none"
        let locked = LockGrace.lockedState
        let next = name == checks[0] ? checks[1] : checks[0]
        if LockGrace.sharing && age < staleSeconds {
            // Frames are still recent: look again soon.
            armCheck(next, in: checkChainSeconds)
            LockGrace.log("share-backstop check alive heartbeat=\(ageText)")
            return
        }
        if locked == "1" {
            // Frozen at a lock: the apps stay open while it lasts (as a lock grace).
            armCheck(next, in: checkChainSeconds)
            LockGrace.log("share-backstop check locked heartbeat=\(ageText)")
            return
        }
        shieldNow(trigger: "check", ageText: ageText)
    }

    static func isCheck(_ activity: DeviceActivityName) -> Bool { checks.contains(activity) }

    private static var checkEnds: [String: Date] {
        get { defaults?.dictionary(forKey: Keys.checkEnds) as? [String: Date] ?? [:] }
        set { defaults?.set(newValue, forKey: Keys.checkEnds) }
    }

    /// A window ending `seconds` from now; Screen Time wants 15 minutes, so it starts in the past.
    private static func armCheck(_ name: DeviceActivityName, in seconds: TimeInterval) {
        let calendar = Calendar.current
        let end = Date().addingTimeInterval(seconds)
        var start = end.addingTimeInterval(-(15 * 60 + 30))
        var endAt = end
        if !calendar.isDate(start, inSameDayAs: end) {
            start = calendar.startOfDay(for: end)
            endAt = max(end, start.addingTimeInterval(15 * 60 + 30))
        }
        let parts: Set<Calendar.Component> = [.hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(parts, from: start),
            intervalEnd: calendar.dateComponents(parts, from: endAt),
            repeats: false
        )
        // Set first: replacing the window ends the old one, which must not count.
        checkEnds[name.rawValue] = endAt
        do {
            try DeviceActivityCenter().startMonitoring(name, during: schedule)
        } catch {
            checkEnds[name.rawValue] = nil
            LockGrace.log("share-backstop check-arm-failed \(error)")
        }
    }

    // MARK: - Helpers

    /// Seconds since the share's last heartbeat; infinite without one.
    private static var heartbeatAge: TimeInterval {
        guard let text = defaults?.string(forKey: Keys.lastHeartbeatAt) else { return .infinity }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        return date.map { Date().timeIntervalSince($0) } ?? .infinity
    }

    /// Watches the blocked apps' use from now, every day until stopped.
    private static func start() -> Bool {
        let selection = LockGrace.blockedSelection
        guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty
            || !selection.webDomainTokens.isEmpty
        else { return false }
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0, second: 0),
            intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
            repeats: true
        )
        let watched = DeviceActivityEvent(
            applications: selection.applicationTokens,
            categories: selection.categoryTokens,
            webDomains: selection.webDomainTokens,
            threshold: DateComponents(minute: thresholdSeconds / 60, second: thresholdSeconds % 60),
            includesPastActivity: false
        )
        do {
            try DeviceActivityCenter().startMonitoring(activity, during: schedule, events: [event: watched])
            return true
        } catch {
            LockGrace.log("share-backstop arm-failed \(error)")
            return false
        }
    }
}
