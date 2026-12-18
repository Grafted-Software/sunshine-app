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

    private enum Keys {
        static let armed = "shareBackstopArmed"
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
            LockGrace.log("share-backstop armed threshold=\(thresholdSeconds)s")
        }
    }

    /// The share ended in the app (or the app launched): the app shields itself.
    static func disarm() {
        guard armed else { return }
        armed = false
        DeviceActivityCenter().stopMonitoring([activity])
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
        armed = false
        DeviceActivityCenter().stopMonitoring([activity])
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
