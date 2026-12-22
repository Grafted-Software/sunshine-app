import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

/// What happens to the monitored apps while the phone is locked and the share is
/// paused (1.7.1). Lets a video app's background audio keep playing through a
/// lock while the shield is still sure to be back before the app can be seen
/// again. All open by default from Dec 11 (the owner's call); the server's
/// tuning (`lockGrace.mode`) can change that default, and a mode picked in
/// Developer on the device wins over both.
///
/// Off: the shields go up the moment the lock stops the share.
enum LockGraceMode: String, CaseIterable {
    /// Shield at once (the default until Dec 11).
    case off
    /// Keep every app open for `holdSeconds`, then shield, while the app can
    /// still run: shows whether the shield going up is what stops the audio.
    case hold
    /// Every monitored app stays open until unlock (and the backstop).
    case all
    /// Only the picked apps stay open; the rest are shielded at once.
    case picked
}

/// The lock grace's settings and state. Everything is in the App Group, because
/// the app and the SunshineActivityMonitor extension (the backstop) both read and
/// end it. Compiled into both, so no Core: the App Group name and the three
/// blocking keys mirror `CaptureIDs.appGroup` and `CaptureDefaultsKeys`, and lines
/// go to the console log through `ShieldStart.log`.
enum LockGrace {
    static let storeName = ManagedSettingsStore.Name("sunshine")
    static let activity = DeviceActivityName("sunshine.lockGrace")
    static let event = DeviceActivityEvent.Name("sunshine.lockGrace.use")
    /// The unlock checks: Screen Time windows whose ends wake the extension, which
    /// shields if the phone is unlocked (`unlockCheckFired`). The app arms one per
    /// offset at the grace's start, and from the first on the extension chains more,
    /// alternating two names (Dec 20: a window re-armed under the name that had just
    /// ended never fired, and the apps stayed open for 2 h 24 m). Close together at
    /// first: Sunshine itself is awake for about 30 s, and the automation ran at an
    /// unlock only after a lock of 44 s or more (Dec 22, field testing).
    static let unlockCheckOffsets: [TimeInterval] = [30, 40, 50, 60, 90, 120, 180, 240, 300, 480, 600, 900]
    static let unlockChecks = unlockCheckOffsets.indices.map { DeviceActivityName("sunshine.lockGrace.unlockCheck.\($0)") }
    static let unlockChain = [DeviceActivityName("sunshine.lockGrace.unlockCheck.a"), DeviceActivityName("sunshine.lockGrace.unlockCheck.b")]
    /// Seconds from one chained check to the next. From the start since Dec 22: past
    /// 2 minutes the app's own are 1 to 5 minutes apart, and are there in case the
    /// chain breaks.
    static let unlockChainSeconds: TimeInterval = 30
    /// A check that finds the phone unlocked shields only if another, this much later,
    /// finds the same. Face ID may unlock it at a glance at the lock screen, and the probe
    /// can still be read for about 10 s after a lock: with one check every 30 s, about every
    /// second glance would stop the audio the grace is for.
    private static let secondLookSeconds: TimeInterval = 15

    static func isUnlockCheck(_ activity: DeviceActivityName) -> Bool {
        unlockChecks.contains(activity) || unlockChain.contains(activity)
    }
    /// The backstop's thresholds to try, in seconds of use of the open apps.
    static let backstopChoices: [Int] = [15, 30, 60, 120, 300, 900]
    static let holdChoices: ClosedRange<Int> = 5...25

    private enum Keys {
        static let mode = "lockGraceMode"
        static let holdSeconds = "lockGraceHoldSeconds"
        static let pickedApps = "lockGracePickedApps"
        /// The old Developer switch (off left a grace open until Sunshine ran), no longer read.
        static let backstop = "lockGraceBackstop"
        static let backstopSeconds = "lockGraceBackstopSeconds"
        static let reshieldOnWake = "lockGraceReshieldOnWake"
        static let shortcutResume = "lockGraceShortcutResume"
        static let since = "lockGraceSince"
        static let armed = "lockGraceBackstopArmed"
        static let firedAt = "lockGraceBackstopFiredAt"
        static let firedLine = "lockGraceBackstopFiredLine"
        static let lastEnd = "lockGraceLastEnd"
        static let armedAt = "lockGraceBackstopArmedAt"
        static let rearms = "lockGraceBackstopRearms"
        /// Planned end of each armed unlock check, by activity name.
        static let unlockCheckEnds = "lockGraceUnlockCheckEnds"
        /// When a check first found the phone unlocked; nil once one finds it locked.
        static let unlockedAt = "lockGraceUnlockedAt"
        // Mirror of CaptureDefaultsKeys.remoteTuningData (the server's tuning).
        static let remoteTuningData = "remoteTuningData"
        // Mirrors of CaptureDefaultsKeys.
        static let appBlockingEnabled = "appBlockingEnabled"
        static let blockedApps = "blockedApps"
        static let broadcastState = "broadcastState"
    }

    private static let appGroup = "group.com.graftedsoftware.sunshine"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    // MARK: - Settings (Developer → Lock and background audio)

    /// Built in when neither Developer nor the server's tuning sets one (Dec 11).
    static let defaultMode: LockGraceMode = .all
    static let defaultBackstopSeconds = 60

    /// Developer's choice on this device, else the server's `lockGrace.mode`, else All open.
    static var mode: LockGraceMode {
        get {
            defaults?.string(forKey: Keys.mode).flatMap(LockGraceMode.init(rawValue:))
                ?? remote?.mode.flatMap(LockGraceMode.init(rawValue:))
                ?? defaultMode
        }
        set { setting(Keys.mode, newValue.rawValue, log: "mode=\(newValue.rawValue)") }
    }

    /// The `lockGrace` part of the server's tuning (`RemoteTuning`, which the
    /// extension doesn't compile). Unknown or out-of-range values are dropped.
    private struct Remote: Decodable {
        var mode: String?
        var backstopSeconds: Int?
    }

    private struct RemoteTuningPart: Decodable {
        var lockGrace: Remote?
    }

    private static var remote: Remote? {
        defaults?.data(forKey: Keys.remoteTuningData)
            .flatMap { try? JSONDecoder().decode(RemoteTuningPart.self, from: $0) }?
            .lockGrace
    }

    /// Hold mode: seconds the shields wait after the lock. Within the ~30 s the
    /// app may still run once the share has stopped.
    static var holdSeconds: Int {
        get { clamp(defaults?.object(forKey: Keys.holdSeconds) as? Int ?? 20, holdChoices) }
        set { setting(Keys.holdSeconds, clamp(newValue, holdChoices), log: "hold=\(newValue)") }
    }

    /// Picked mode: the apps that stay open while locked (application tokens only).
    static var pickedApps: FamilyActivitySelection {
        get {
            defaults?.data(forKey: Keys.pickedApps)
                .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
                ?? FamilyActivitySelection()
        }
        set {
            defaults?.set(try? JSONEncoder().encode(newValue), forKey: Keys.pickedApps)
            log("lock-setting picked=\(newValue.applicationTokens.count)")
        }
    }

    /// All and picked modes: the Screen Time monitor shields again after
    /// `backstopSeconds` of use of the open apps, even with Sunshine not running.
    /// Always on since Dec 16: with it switched off in Developer, an unlock that
    /// didn't wake Sunshine left the apps open until Sunshine was next opened.
    static var backstopSeconds: Int {
        get {
            if let value = defaults?.object(forKey: Keys.backstopSeconds) as? Int, backstopChoices.contains(value) {
                return value
            }
            if let value = remote?.backstopSeconds, backstopChoices.contains(value) {
                return value
            }
            return defaultBackstopSeconds
        }
        set { setting(Keys.backstopSeconds, newValue, log: "backstop-s=\(newValue)") }
    }

    /// When Sunshine runs again during a grace (unlock while it's still alive, or
    /// it's opened), the grace ends: the share resumes if it can, else the shields go up.
    static var reshieldOnWake: Bool {
        get { defaults?.object(forKey: Keys.reshieldOnWake) as? Bool ?? true }
        set { setting(Keys.reshieldOnWake, newValue, log: "reshield-on-wake=\(newValue ? 1 : 0)") }
    }

    /// The Check Monitoring shortcut first tries to restart the paused share
    /// with the last share choice, without the consent prompt.
    static var shortcutResume: Bool {
        get { defaults?.object(forKey: Keys.shortcutResume) as? Bool ?? true }
        set { setting(Keys.shortcutResume, newValue, log: "shortcut-resume=\(newValue ? 1 : 0)") }
    }

    static func resetSettings() {
        for key in [Keys.mode, Keys.holdSeconds, Keys.pickedApps, Keys.backstop, Keys.backstopSeconds,
                    Keys.reshieldOnWake, Keys.shortcutResume] {
            defaults?.removeObject(forKey: key)
        }
        log("lock-setting reset")
    }

    /// One line with every setting, for the grace's start line and Developer.
    static var settingsLine: String {
        "mode=\(mode.rawValue) hold=\(holdSeconds) picked=\(pickedApps.applicationTokens.count)"
            + " backstop=\(backstopSeconds) reshield-on-wake=\(reshieldOnWake ? 1 : 0)"
            + " shortcut-resume=\(shortcutResume ? 1 : 0)"
    }

    // MARK: - State

    /// When the current grace began; nil when there's none.
    static var since: Date? {
        get { defaults?.object(forKey: Keys.since) as? Date }
        set { defaults?.set(newValue, forKey: Keys.since) }
    }

    static var isActive: Bool { since != nil }

    /// The backstop's monitor is running.
    static var backstopArmed: Bool {
        get { defaults?.bool(forKey: Keys.armed) ?? false }
        set { defaults?.set(newValue, forKey: Keys.armed) }
    }

    static var backstopFiredAt: Date? { defaults?.object(forKey: Keys.firedAt) as? Date }
    static var backstopFiredLine: String? { defaults?.string(forKey: Keys.firedLine) }
    static var lastEnd: String? { defaults?.string(forKey: Keys.lastEnd) }

    /// What the shields leave open right now.
    enum Open: Equatable {
        case none
        case all
        case apps(Set<ApplicationToken>)
    }

    static var open: Open {
        guard isActive else { return .none }
        switch mode {
        case .off: return .none
        case .hold, .all: return .all
        case .picked: return .apps(pickedApps.applicationTokens)
        }
    }

    static var blockingEnabled: Bool { defaults?.bool(forKey: Keys.appBlockingEnabled) ?? false }

    static var blockedSelection: FamilyActivitySelection {
        defaults?.data(forKey: Keys.blockedApps)
            .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
            ?? FamilyActivitySelection()
    }

    static var sharing: Bool { defaults?.string(forKey: Keys.broadcastState) == "active" }

    // MARK: - Shields

    /// The one place the shields are set (AppBlocker and the backstop). `on`:
    /// blocking is on and the share isn't active. A grace leaves `open` unshielded,
    /// and `AskFirst` at rest the apps, but not the websites picked one by one: the
    /// automation that asks only covers apps.
    static func applyShields(to store: ManagedSettingsStore, selection: FamilyActivitySelection, on: Bool) {
        let apps = selection.applicationTokens, categories = selection.categoryTokens, domains = selection.webDomainTokens
        let open = on ? self.open : .none
        let shield = on && open != .all
        let shieldApps = shield && !AskFirst.isResting
        var exempt: Set<ApplicationToken> = []
        if case .apps(let tokens) = open {
            exempt = tokens
        }
        let shieldedApps = apps.subtracting(exempt)
        store.shield.applications = shieldApps && !shieldedApps.isEmpty ? shieldedApps : nil
        store.shield.applicationCategories = shieldApps && !categories.isEmpty ? .specific(categories, except: exempt) : nil
        store.shield.webDomains = shield && !domains.isEmpty ? domains : nil
        // 1.7.15: a chosen category no longer shields its websites. Safari has its own
        // monitoring (the extension), so with Social chosen x.com stayed blocked in Safari
        // whenever the share was off. Websites picked one by one still shield.
        store.shield.webDomainCategories = nil
        // After the shields: frozen here, the apps are blocked with nothing to end it.
        AskFirst.shieldsSet(on: on, up: shieldApps)
    }

    // MARK: - Begin and end (the app)

    /// The share was stopped by a lock. Starts a grace unless the mode is off
    /// or blocking is. The caller applies the shields next.
    @discardableResult
    static func begin(code: Int) -> Bool {
        guard mode != .off else { return false }
        guard blockingEnabled else {
            log("lock-grace skipped blocking=0")
            return false
        }
        if mode == .picked && pickedApps.applicationTokens.isEmpty {
            log("lock-grace skipped picked=0")
            return false
        }
        if backstopArmed {
            stopBackstop()
        }
        // The backstop first, then the grace (Dec 18, the owner's log): iOS can freeze
        // Sunshine at any line here, and a grace without its backstop kept the apps
        // open for hours. Without a backstop there's no grace: the shields go up.
        if mode == .all || mode == .picked {
            defaults?.set(0, forKey: Keys.rearms)
            guard armBackstop() else { return false }
        }
        // The first check before the grace, the rest after: few lines between a
        // freeze and an open grace with nothing to end it.
        armUnlockCheck(unlockChecks[0], in: unlockCheckOffsets[0])
        since = Date()
        writeProbe()
        log("lock-grace start code=\(code) \(settingsLine) locked=\(lockedState)")
        for (name, offset) in zip(unlockChecks, unlockCheckOffsets).dropFirst() {
            armUnlockCheck(name, in: offset)
        }
        log("lock-unlock-check armed count=\(unlockCheckEnds.count) last-in=\(Int(unlockCheckOffsets.last ?? 0))s")
        return true
    }

    /// The extension (`AskFirst.blockEnded`): the apps open for as long as the phone
    /// stays locked, with the same unlock check and backstop to shield them again. The
    /// caller applies the shields next. The checks are chained from the first, and the
    /// probe is there already (it can't be written while locked).
    static func beginWhileLocked() -> Bool {
        guard mode == .all else { return false }
        defaults?.set(0, forKey: Keys.rearms)
        guard armBackstop() else { return false }
        guard armUnlockCheck(unlockChain[0], in: unlockChainSeconds) else {
            stopBackstop()
            return false
        }
        since = Date()
        log("lock-grace start code=ask-first \(settingsLine) locked=\(lockedState)")
        return true
    }

    /// Ends the grace, if there is one; the caller applies the shields next.
    /// Returns whether one was active.
    @discardableResult
    static func end(reason: String) -> Bool {
        // The grace first: stopping a monitor may call the extension's intervalDidEnd.
        let start = since
        since = nil
        if backstopArmed {
            stopBackstop()
        }
        stopUnlockChecks()
        guard let start else { return false }
        let line = "lock-grace end reason=\(reason) after=\(seconds(since: start))s locked=\(lockedState)"
        defaults?.set("\(stamp()) \(line)", forKey: Keys.lastEnd)
        log(line)
        return true
    }

    // MARK: - Backstop (DeviceActivity)

    /// Watches the open apps' use from now; the extension shields after
    /// `backstopSeconds` of it. The day's interval ends at midnight, which
    /// shields too.
    @discardableResult
    private static func armBackstop() -> Bool {
        let center = DeviceActivityCenter()
        // The schedule of the share's backstop, whose event comes: 162 times by Dec 22,
        // 60 s or more after it was armed and nearly always within 65 (field testing).
        // From Dec 11 to 22 this one ran from now to midnight, once, and its event never
        // came, not after 2 minutes of YouTube either (Dec 20). Before that it ran from
        // midnight, once, and fired seconds after the lock, counting the day's earlier use
        // despite `includesPastActivity: false`, and the shield stopped the audio of the
        // app that was in front (Dec 11). Should that happen again, `backstopFired`
        // watches again.
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0, second: 0),
            intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
            repeats: true
        )
        let watched: DeviceActivityEvent
        let threshold = DateComponents(minute: backstopSeconds / 60, second: backstopSeconds % 60)
        switch mode {
        case .picked:
            watched = DeviceActivityEvent(
                applications: pickedApps.applicationTokens,
                threshold: threshold,
                includesPastActivity: false
            )
        default:
            let selection = blockedSelection
            watched = DeviceActivityEvent(
                applications: selection.applicationTokens,
                categories: selection.categoryTokens,
                webDomains: selection.webDomainTokens,
                threshold: threshold,
                includesPastActivity: false
            )
        }
        do {
            try center.startMonitoring(activity, during: schedule, events: [event: watched])
            backstopArmed = true
            defaults?.set(Date(), forKey: Keys.armedAt)
            log("lock-backstop armed threshold=\(backstopSeconds)s")
            return true
        } catch {
            backstopArmed = false
            log("lock-backstop arm-failed \(error)")
            return false
        }
    }

    private static func stopBackstop() {
        DeviceActivityCenter().stopMonitoring([activity])
        backstopArmed = false
        log("lock-backstop stopped")
    }

    /// The interval's real end is at 23:59:59. An end at any other time comes from
    /// `stopMonitoring` (the app ending or re-arming a grace), not from the day.
    static var isNearIntervalEnd: Bool {
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return now.hour == 23 && (now.minute ?? 0) >= 58
    }

    /// The extension: a threshold or the interval's end. Ends the grace and
    /// shields at once, unless the share is back.
    static func backstopFired(trigger: String) {
        let locked = lockedState
        defaults?.set(Date(), forKey: Keys.firedAt)
        guard let start = since else {
            let line = "lock-backstop \(trigger) ignored grace=0 locked=\(locked)"
            defaults?.set("\(stamp()) \(line)", forKey: Keys.firedLine)
            log(line)
            DeviceActivityCenter().stopMonitoring([activity])
            backstopArmed = false
            return
        }
        // Two events that say nothing about an unlocked phone, where a shield would stop
        // the audio the grace is for (Dec 11): one sooner than its own length after the
        // arm (Screen Time counted older use), and one with the phone locked. Watch
        // again, after an early one at most 3 times per grace, and leave the apps to the
        // unlock checks. Without a check to come, shield (fail closed).
        if trigger == "threshold", let armedAt = defaults?.object(forKey: Keys.armedAt) as? Date {
            let elapsed = Int(Date().timeIntervalSince(armedAt).rounded())
            let early = elapsed < backstopSeconds - 1
            if early || locked == "1" {
                let rearms = (defaults?.integer(forKey: Keys.rearms) ?? 0) + (early ? 1 : 0)
                defaults?.set(rearms, forKey: Keys.rearms)
                DeviceActivityCenter().stopMonitoring([activity])
                backstopArmed = false
                let line = "lock-backstop threshold-\(early ? "early" : "locked") after-arm=\(elapsed)s rearm=\(rearms) locked=\(locked)"
                defaults?.set("\(stamp()) \(line)", forKey: Keys.firedLine)
                log(line)
                let watching = rearms <= 3 && armBackstop()
                if watching || !unlockCheckEnds.isEmpty { return }
            }
        }
        since = nil
        DeviceActivityCenter().stopMonitoring([activity])
        backstopArmed = false
        let on = blockingEnabled && !sharing
        applyShields(to: ManagedSettingsStore(named: storeName), selection: blockedSelection, on: on)
        let line = "lock-backstop \(trigger) shielded=\(on ? 1 : 0) after=\(seconds(since: start))s locked=\(locked)"
            + " sharing=\(sharing ? 1 : 0)"
        defaults?.set("\(stamp()) \(line)", forKey: Keys.firedLine)
        defaults?.set("\(stamp()) lock-grace end reason=backstop-\(trigger) after=\(seconds(since: start))s", forKey: Keys.lastEnd)
        log(line)
    }

    // MARK: - Unlock check (DeviceActivity, Dec 20)

    /// Dec 20 (the owner's test): unlocked straight into YouTube after a lock, it
    /// played on for 2 minutes and the use backstop never fired, while Sunshine stayed
    /// frozen. These checks are by time, not use: a window's end wakes the extension,
    /// which shields if the phone is unlocked. Screen Time wants a window of at least
    /// 15 minutes, so each starts in the past.
    private static var unlockCheckEnds: [String: Date] {
        get { defaults?.dictionary(forKey: Keys.unlockCheckEnds) as? [String: Date] ?? [:] }
        set { defaults?.set(newValue, forKey: Keys.unlockCheckEnds) }
    }

    /// A window that ends `seconds` from now, to be woken then (`intervalDidEnd`).
    static func window(endingIn seconds: TimeInterval) -> (schedule: DeviceActivitySchedule, end: Date) {
        let calendar = Calendar.current
        let end = Date().addingTimeInterval(seconds)
        var start = end.addingTimeInterval(-(15 * 60 + 30))
        var endAt = end
        if !calendar.isDate(start, inSameDayAs: end) {
            // Just after midnight: the window can't start the day before.
            start = calendar.startOfDay(for: end)
            endAt = max(end, start.addingTimeInterval(15 * 60 + 30))
        }
        let parts: Set<Calendar.Component> = [.hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(parts, from: start),
            intervalEnd: calendar.dateComponents(parts, from: endAt),
            repeats: false
        )
        return (schedule, endAt)
    }

    @discardableResult
    private static func armUnlockCheck(_ name: DeviceActivityName, in seconds: TimeInterval) -> Bool {
        let (schedule, end) = window(endingIn: seconds)
        // Set first: replacing a monitor can end its old window, which must not count.
        unlockCheckEnds[name.rawValue] = end
        do {
            try DeviceActivityCenter().startMonitoring(name, during: schedule)
            return true
        } catch {
            unlockCheckEnds[name.rawValue] = nil
            log("lock-unlock-check arm-failed \(name.rawValue) \(error)")
            return false
        }
    }

    private static func stopUnlockChecks() {
        defaults?.removeObject(forKey: Keys.unlockedAt)
        guard !unlockCheckEnds.isEmpty else { return }
        unlockCheckEnds = [:]
        DeviceActivityCenter().stopMonitoring(unlockChecks + unlockChain)
    }

    /// The extension: a check's window ended. An end long before the planned one
    /// came from `stopMonitoring` or a replaced window, and is ignored.
    static func unlockCheckFired(_ activity: DeviceActivityName) {
        var ends = unlockCheckEnds
        guard let endsAt = ends[activity.rawValue], Date() >= endsAt.addingTimeInterval(-5) else { return }
        ends[activity.rawValue] = nil
        unlockCheckEnds = ends
        guard let start = since else {
            stopUnlockChecks()
            return
        }
        let locked = lockedState, now = Date()
        let unlockedAt = locked == "0" ? defaults?.object(forKey: Keys.unlockedAt) as? Date ?? now : nil
        defaults?.set(unlockedAt, forKey: Keys.unlockedAt)
        let firstLook = unlockedAt == now
        if locked == "1" || unlockedAt.map({ now.timeIntervalSince($0) < secondLookSeconds - 1 }) == true {
            // Chain the next check, under a name that isn't just ending (re-arming that one
            // never fired, Dec 20).
            let pending = ends.filter { $0.value > now }
            if firstLook || !unlockChain.contains(where: { pending[$0.rawValue] != nil }) {
                let next = unlockChain.first { $0 != activity && ends[$0.rawValue] == nil }
                armUnlockCheck(next ?? unlockChain[activity == unlockChain[0] ? 1 : 0], in: locked == "1" ? unlockChainSeconds : secondLookSeconds)
            }
            log("lock-unlock-check \(locked == "1" ? "locked" : "unlocked") after=\(seconds(since: start))s pending=\(pending.count)")
            return
        }
        // Unlocked, or no probe to tell: shield (fail closed), as the backstop does.
        since = nil
        stopUnlockChecks()
        if backstopArmed {
            DeviceActivityCenter().stopMonitoring([LockGrace.activity])
            backstopArmed = false
        }
        let on = blockingEnabled && !sharing
        applyShields(to: ManagedSettingsStore(named: storeName), selection: blockedSelection, on: on)
        let line = "lock-unlock-check shielded=\(on ? 1 : 0) after=\(seconds(since: start))s locked=\(locked)"
            + " sharing=\(sharing ? 1 : 0)"
        defaults?.set("\(stamp()) lock-grace end reason=unlock-check after=\(seconds(since: start))s", forKey: Keys.lastEnd)
        log(line)
    }

    // MARK: - Locked or not

    /// A file only readable while the phone is unlocked (complete protection),
    /// written as the grace starts (protected data lasts ~10 s past the lock).
    /// Lets the extension, which has no UIApplication, tell whether it fired
    /// while the screen was locked.
    private static var probeURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("lock-probe")
    }

    static func writeProbe() {
        guard let url = probeURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("1".utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }

    /// "1" locked (the probe can't be read), "0" unlocked, "?" no probe.
    static var lockedState: String {
        guard let url = probeURL, FileManager.default.fileExists(atPath: url.path) else { return "?" }
        return (try? Data(contentsOf: url)) == nil ? "1" : "0"
    }

    // MARK: - Helpers

    static func log(_ line: String) {
        ShieldStart.log(line)
    }

    private static func setting(_ key: String, _ value: Any, log line: String) {
        defaults?.set(value, forKey: key)
        log("lock-setting \(line)")
    }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func seconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date).rounded())
    }

    static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }
}
