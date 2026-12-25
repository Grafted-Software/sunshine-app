import DeviceActivity
import Foundation
import ManagedSettings

/// Ask first, block if skipped (Dec 22, 2026; for everyone since Dec 23, Developer can
/// switch it off). Blocking the monitored apps all day is what hides them from Spotlight
/// and silences their notifications. With this on, the apps that the user's Shortcuts
/// automation asks for (`CoveredApps`) aren't blocked at rest: it runs Start Sharing when
/// one opens, and all of them are blocked for `blockMinutes` once a share is skipped or
/// ends, or until the user has left the block screen, if the phone can tell
/// (`countsBlockScreen`).
///
/// That's safe only while the automation runs, and nothing says when it's switched
/// off. So the apps stay blocked all day until it has asked on this phone (`checkIn`), so
/// nothing changes for whoever has no automation, and again once Screen Time counts up to
/// `watchSeconds` of their use at rest, which means nobody was asked (`useReached`). An
/// app it doesn't cover is blocked whenever there's no share. Fails closed: blocked
/// unless `resting`.
///
/// Compiled into the app and the activity monitor extension, as `LockGrace` is, which
/// sets the shields and says here what it set (`shieldsSet`). State is in the App Group.
enum AskFirst {
    /// How long the apps can stay blocked after a skipped or ended share (`blockMinutes`).
    static let blockChoices = [1, 2, 5, 10, 15]
    static let defaultBlockMinutes = 5
    /// And after the next unlock, if that ran out while the phone was locked.
    static let blockAfterUnlockSeconds: TimeInterval = 2 * 60
    /// Use of the apps at rest that means the automation didn't ask. The minute's event
    /// comes (field testing). Whether one this short does isn't known, so the short one
    /// can only be sooner: in doubt it's left to the minute's (`useReached`).
    static let watchSeconds = 60
    static let shortWatchSeconds = 15
    /// Before use that was counted at once is counted again (`useReached`).
    private static let recountPause: TimeInterval = 1
    /// A block ends this long after the last use counted on a block screen: more than the
    /// minute's event takes with somebody there all along (field testing: 60 to 70 s).
    private static let leftSeconds: TimeInterval = 90
    /// A block's end that comes later than this on an unlocked phone waited for the
    /// unlock: with the phone in use they came at most 2 s late, and one that fell due
    /// before an unlock 62 s late (field testing).
    private static let lateSeconds: TimeInterval = 10

    /// A block ends with a Screen Time window, which wakes the extension even with
    /// Sunshine frozen. Two names in turn: one armed again in the callback of its own
    /// end never fires (Dec 20, `LockGrace.unlockChain`).
    private static let blockEnds = [DeviceActivityName("sunshine.askFirst.block.a"), DeviceActivityName("sunshine.askFirst.block.b")]
    static let watch = DeviceActivityName("sunshine.askFirst.use")
    private static let watchEvent = DeviceActivityEvent.Name("sunshine.askFirst.use")
    private static let shortWatchEvent = DeviceActivityEvent.Name("sunshine.askFirst.use.short")
    /// A minute of any app at all, only logged (`useReached`).
    private static let anyWatchEvent = DeviceActivityEvent.Name("sunshine.askFirst.use.any")

    static func isBlockEnd(_ activity: DeviceActivityName) -> Bool { blockEnds.contains(activity) }

    private enum Keys {
        static let on = "askFirstOn"
        static let blockMinutes = "askFirstBlockMinutes"
        static let shortcutSeenAt = "askFirstShortcutSeenAt"
        static let resting = "askFirstResting"
        static let afterUnlock = "askFirstAfterUnlock"
        static let blockName = "askFirstBlockName"
        static let blockEndsAt = "askFirstBlockEndsAt"
        static let watchArmedAt = "askFirstWatchArmedAt"
        static let tooSoon = "askFirstTooSoon"
        static let countsBlockScreen = "askFirstCountsBlockScreen"
        static let lastLine = "askFirstLastLine"
        // Mirror of CaptureDefaultsKeys.
        static let safariActiveUntil = "safariActiveUntil"
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.graftedsoftware.sunshine") }

    // MARK: - State

    static var isOn: Bool { defaults?.object(forKey: Keys.on) as? Bool ?? true }

    /// How long the next block lasts (Developer). An app left in front behind its block
    /// screen opens with nobody asked when the block ends, until `useReached`: this is
    /// what sitting that out costs. Asking again and sharing ends a block at any time.
    static var blockMinutes: Int {
        get {
            let chosen = defaults?.object(forKey: Keys.blockMinutes) as? Int ?? defaultBlockMinutes
            return blockChoices.contains(chosen) ? chosen : defaultBlockMinutes
        }
        set {
            defaults?.set(newValue, forKey: Keys.blockMinutes)
            log("block-minutes=\(newValue)")
        }
    }

    /// When the automation last ran with no share on; nil until it has, and again once
    /// it's found missing.
    private(set) static var shortcutSeenAt: Date? {
        get { defaults?.object(forKey: Keys.shortcutSeenAt) as? Date }
        set { defaults?.set(newValue, forKey: Keys.shortcutSeenAt) }
    }

    /// The last block is over and nobody was asked since.
    private static var resting: Bool {
        get { defaults?.bool(forKey: Keys.resting) ?? false }
        set { defaults?.set(newValue, forKey: Keys.resting) }
    }

    /// The covered apps are open: the automation asks when one of them opens.
    static var isResting: Bool { isOn && resting && shortcutSeenAt != nil && !CoveredApps.tokens.isEmpty }

    /// The block's time ran out while the phone was locked, so it comes back once, for
    /// `blockAfterUnlockSeconds` after the unlock (`blockEnded`).
    private static var afterUnlock: Bool {
        get { defaults?.bool(forKey: Keys.afterUnlock) ?? false }
        set { defaults?.set(newValue, forKey: Keys.afterUnlock) }
    }

    /// The planned end of the current block; nil when none is timed.
    private(set) static var blockEndsAt: Date? {
        get { defaults?.object(forKey: Keys.blockEndsAt) as? Date }
        set { defaults?.set(newValue, forKey: Keys.blockEndsAt) }
    }

    private static var watchArmedAt: Date? {
        get { defaults?.object(forKey: Keys.watchArmedAt) as? Date }
        set { defaults?.set(newValue, forKey: Keys.watchArmedAt) }
    }

    /// How many times in a row a minute of use was counted at once (`useReached`).
    private static var tooSoon: Int {
        get { defaults?.integer(forKey: Keys.tooSoon) ?? 0 }
        set { defaults?.set(newValue, forKey: Keys.tooSoon) }
    }

    /// Screen Time has counted time on a block screen as use of the app on this phone, so
    /// it can tell when somebody is there: a block lasts as long as they are, and ends
    /// `leftSeconds` after. Until it has, a block lasts for `blockMinutes`.
    private(set) static var countsBlockScreen: Bool {
        get { defaults?.bool(forKey: Keys.countsBlockScreen) ?? false }
        set { defaults?.set(newValue, forKey: Keys.countsBlockScreen) }
    }

    /// The last event, for Developer.
    static var lastLine: String? { defaults?.string(forKey: Keys.lastLine) }

    // MARK: - The app

    /// Developer's switch. Starts from nothing either way; the caller applies the shields next.
    static func setOn(_ on: Bool) {
        guard on != isOn else { return }
        clear()
        shortcutSeenAt = nil
        countsBlockScreen = false
        defaults?.set(on, forKey: Keys.on)
        log(on ? "on" : "off")
    }

    /// Developer's reset: as on a new phone. The caller applies the shields next.
    static func reset() {
        clear()
        for key in [Keys.on, Keys.blockMinutes, Keys.shortcutSeenAt, Keys.countsBlockScreen, Keys.lastLine] {
            defaults?.removeObject(forKey: key)
        }
    }

    /// Start Sharing or Check Monitoring ran with no share on, or the shortcut has just
    /// shown that it covers an app (`CoveredApps`), so the automation works on this phone.
    /// The block starts here, before the prompt, so however the prompt is skipped
    /// (cancelled, left, Sunshine killed) the apps are blocked. `canAsk` false: signed out,
    /// so nothing will ask, and they're blocked all day. The caller applies the shields
    /// next. Returns what was going on until now, for the log; nil when off.
    static func checkIn(canAsk: Bool) -> String? {
        guard isOn else { return nil }
        let before = isResting ? "rest" : LockGrace.isActive ? "locked-open" : shortcutSeenAt != nil ? "blocked" : "all-day"
        clear()
        shortcutSeenAt = canAsk ? Date() : nil
        LockGrace.writeProbe() // for `blockEnded`, which has to tell whether the phone is locked
        return before
    }

    // MARK: - With the shields

    /// `LockGrace.applyShields` has set the shields: starts and stops the timers to match.
    /// `on`: blocking is on and there's no share. `up`: the apps are shielded. Idempotent.
    static func shieldsSet(on: Bool, up: Bool) {
        guard isOn else { return }
        if !on {
            clear()
        } else if isResting {
            startWatch()
        } else if up {
            // Blocked all day, only the automation ends it. The same with no app it covers.
            if shortcutSeenAt == nil || CoveredApps.tokens.isEmpty { stopBlockEnd() } else { startBlockEnd() }
            startWatch() // of the time on a block screen (`useReached`)
        } else {
            stopBlockEnd() // open while locked
            stopWatch()
        }
    }

    private static func clear() {
        resting = false
        afterUnlock = false
        stopBlockEnd()
        stopWatch()
    }

    /// Without `AppBlocker`: the extension's own changes, and `CoveredApps`'.
    static func applyShields() {
        LockGrace.applyShields(
            to: ManagedSettingsStore(named: LockGrace.storeName),
            selection: LockGrace.blockedSelection,
            on: LockGrace.blockingEnabled && !LockGrace.sharing
        )
    }

    // MARK: - The block's end

    private static func startBlockEnd() {
        if let end = blockEndsAt {
            guard Date() > end.addingTimeInterval(lateSeconds) else { return }
            afterUnlock = true // it ran out and iOS hasn't said so: `blockEnded`'s late case
        }
        armBlockEnd()
    }

    private static func armBlockEnd() {
        let name = defaults?.string(forKey: Keys.blockName) == blockEnds[0].rawValue ? blockEnds[1] : blockEnds[0]
        let longest = afterUnlock ? blockAfterUnlockSeconds : TimeInterval(blockMinutes * 60)
        let seconds = countsBlockScreen ? min(longest, leftSeconds) : longest
        let (schedule, end) = LockGrace.window(endingIn: seconds)
        // Set first: replacing a monitor can end its old window, which must not count.
        defaults?.set(name.rawValue, forKey: Keys.blockName)
        blockEndsAt = end
        do {
            try DeviceActivityCenter().startMonitoring(name, during: schedule)
            log("blocked for=\(Int(seconds))s")
        } catch {
            // Blocked until the automation or Sunshine runs again.
            blockEndsAt = nil
            log("block-end arm-failed \(error)")
        }
    }

    private static func stopBlockEnd() {
        guard blockEndsAt != nil else { return }
        blockEndsAt = nil
        DeviceActivityCenter().stopMonitoring(blockEnds)
    }

    /// The extension: a block's window ended. An end long before the planned one came
    /// from a stop or a replaced window, and is ignored.
    ///
    /// Unlocked, the block is over. If its time ran out while the phone was locked, a
    /// monitored app may have been left in front behind its block screen, and an unlock
    /// straight into it doesn't always run the automation (field testing). So the apps
    /// open only while the phone stays locked, which lets their notifications in, and are
    /// blocked once more, for `blockAfterUnlockSeconds`, after the unlock (`LockGrace`'s
    /// unlock check). That block's end is final, or short visits would never get to rest.
    static func blockEnded(_ activity: DeviceActivityName) {
        guard isOn, activity.rawValue == defaults?.string(forKey: Keys.blockName),
              let end = blockEndsAt, Date() >= end.addingTimeInterval(-5) else { return }
        blockEndsAt = nil
        guard LockGrace.blockingEnabled, !LockGrace.sharing, !LockGrace.isActive else { return }
        let locked = LockGrace.lockedState
        let late = Date().timeIntervalSince(end)
        let about = "block-end late=\(Int(late))s locked=\(locked) after-unlock=\(afterUnlock ? 1 : 0)"
        if !afterUnlock, locked == "1" || late > lateSeconds {
            afterUnlock = true
            if locked == "1", LockGrace.beginWhileLocked() {
                applyShields()
                log("\(about) open-while-locked")
            } else {
                armBlockEnd()
                log("\(about) blocked-again")
            }
            return
        }
        // The watch before the shields come down: without it nothing would notice that
        // the automation is gone. Afresh, so nothing it counted in the block is in it.
        guard watchAgain() else {
            armBlockEnd()
            return
        }
        afterUnlock = false
        resting = true
        applyShields()
        log("\(about) rest")
    }

    // MARK: - The watch

    /// Watches the use of the covered apps, every day until stopped, on the schedule of
    /// the share's and the lock grace's backstops, whose event comes (`LockGrace.armBackstop`).
    /// Each event comes once per start.
    @discardableResult
    private static func startWatch() -> Bool {
        let apps = CoveredApps.tokens
        guard !apps.isEmpty else { return true } // nothing opens, and an event with no app counts everything
        let center = DeviceActivityCenter()
        if watchArmedAt != nil, center.activities.contains(watch) { return true }
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0, second: 0),
            intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
            repeats: true
        )
        // Only the one that's needed, should iOS refuse the others.
        for names in [[watchEvent, shortWatchEvent, anyWatchEvent], [watchEvent]] {
            var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
            for name in names {
                let seconds = name == shortWatchEvent ? shortWatchSeconds : watchSeconds
                events[name] = DeviceActivityEvent(
                    applications: name == anyWatchEvent ? [] : apps,
                    threshold: DateComponents(minute: seconds / 60, second: seconds % 60),
                    includesPastActivity: false
                )
            }
            do {
                try center.startMonitoring(watch, during: schedule, events: events)
                watchArmedAt = Date()
                return true
            } catch {
                log("watch arm-failed events=\(events.count) \(error)")
            }
        }
        watchArmedAt = nil
        return false
    }

    /// Also `AppBlocker`, when other apps are chosen: the next `shieldsSet` watches those.
    static func stopWatch() {
        guard watchArmedAt != nil else { return }
        watchArmedAt = nil
        tooSoon = 0
        DeviceActivityCenter().stopMonitoring([watch])
    }

    /// From nothing: what was counted so far is gone, and each event comes once more.
    private static func watchAgain() -> Bool {
        stopWatch()
        return startWatch()
    }

    /// The extension: the apps were used for `watchSeconds` (or `shortWatchSeconds`).
    ///
    /// At rest nobody was asked, so the automation is switched off or no longer covers one
    /// of them: blocked all day until it runs again.
    ///
    /// During a block an app can only be in front behind its block screen, so somebody is
    /// still there and the block goes on, or the app would open with nobody asked. Once
    /// they've left, every next opening asks, so it can end (`leftSeconds`).
    static func useReached(_ event: DeviceActivityEvent.Name) {
        guard let armedAt = watchArmedAt else {
            DeviceActivityCenter().stopMonitoring([watch])
            return
        }
        guard LockGrace.blockingEnabled, !LockGrace.sharing else { return } // the app is about to stop it
        let atRest = isResting
        let short = event == shortWatchEvent
        let seconds = short ? shortWatchSeconds : watchSeconds
        let after = Int(Date().timeIntervalSince(armedAt).rounded())
        let onTime = after >= seconds - 1
        if event == anyWatchEvent {
            // Should time on a block screen not count, a minute of anything else during a
            // block would say that the user has left it. Nothing acts on it yet.
            if !atRest { log("block-any-use after=\(after)s") }
            return
        }
        // Apple counts an app's own website as use of the app. Safari has its own
        // monitoring (the extension, which pings while a page is on screen).
        let safari = (defaults?.object(forKey: Keys.safariActiveUntil) as? Date).map { $0 > Date() } ?? false
        let about = "\(atRest ? "use-reached" : "block-use") after=\(after)s event=\(seconds)s safari=\(safari ? 1 : 0)"
        if short, safari || !onTime {
            log("\(about) ignored") // the minute's is still to come
            return
        }
        // A minute counted at once is the day's earlier use (field testing, Dec 22: both
        // events 0.2 s after they were armed, as a block began with the app in front).
        // Count again after a pause: armed again right away it came at once again, five
        // times in 0.35 s (Dec 23). The fifth in a row counts: at rest, fail closed.
        let before = tooSoon
        if after < 5, before < 4 {
            Thread.sleep(forTimeInterval: recountPause)
            guard watchArmedAt == armedAt else { return } // asked or shared meanwhile, which starts or stops the watch
            if watchAgain() {
                tooSoon = before + 1
                log("\(about) too-soon")
                return
            }
        }
        guard atRest else {
            let there = onTime && !safari
            if there {
                countsBlockScreen = true
                if shortcutSeenAt != nil { armBlockEnd() }
            }
            if after >= 5 { _ = watchAgain() }
            log("\(about) \(there ? "still-there" : "ignored")")
            return
        }
        if safari && watchAgain() {
            log("\(about) watching")
            return
        }
        stopWatch()
        resting = false
        shortcutSeenAt = nil
        CoveredApps.shortcut = .missing
        applyShields()
        log("\(about) blocked-all-day")
    }

    // MARK: - Helpers

    static func log(_ line: String) {
        defaults?.set("\(LockGrace.stamp()) \(line)", forKey: Keys.lastLine)
        LockGrace.log("ask-first \(line)")
    }
}
