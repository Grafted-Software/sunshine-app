// A pretend phone for `main.swift`: the clock, the lock, the app in front, the user's Shortcuts automation, and Screen
// Time, which calls the real activity monitor extension the way field testing has seen iOS do it.
import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

/// The clock. The app's files are compiled together with this one, so their `Date()` is this function, and their
/// `Thread.sleep` waits on it: whatever else happens in that time happens in it.
func Date() -> Foundation.Date { Phone.now }
enum Thread {
    static func sleep(forTimeInterval seconds: TimeInterval) { Phone.wait(Int(seconds)) }
}

enum Phone {
    static let video = ApplicationToken(test: "video")
    static let chat = ApplicationToken(test: "chat")
    /// Monitored too, but the user's shortcut lacks it.
    static let shop = ApplicationToken(test: "shop")
    /// Monitored with its whole category.
    static let forum = ApplicationToken(test: "forum")
    static let social = ActivityCategoryToken(test: "social")
    static let website = WebDomainToken(test: "website")
    /// Not monitored. The shortcut runs for the first.
    static let news = ApplicationToken(test: "news")
    static let mail = ApplicationToken(test: "mail")
    static let monitored = [video, chat, shop, forum]
    /// The apps that run the user's shortcut, and what it calls them.
    static let ready = [video: "Video", chat: "Chat", forum: "Forum", news: "News"]
    static var shortcut = ready

    static private(set) var now = Foundation.Date(timeIntervalSince1970: 0)
    static private(set) var locked = false
    /// Whether Screen Time's callbacks come while the phone is locked. Seen over an hour into a lock; Apple says only
    /// with the device in use, so with this off they wait for the unlock.
    static var wakesWhileLocked = true
    /// Seconds a window's end comes late: with the phone in use at most 2 so far, and one that falls due with the phone
    /// locked at most 97.
    static var lateness: () -> Int = { 0 }
    static var latenessLocked: () -> Int = { 0 }
    /// Windows end and iOS doesn't say so.
    static var losesEnds = false
    /// Whether Screen Time counts an app's audio through a lock as its use. Not known.
    static var countsAudio = false
    /// Whether it counts the time in front of an app's block screen as its use. A developer says it does; not seen yet.
    static var countsBlockScreen = false
    /// When a use event counts the day's earlier use too. `atArm`: it comes a second after it's armed, and again if it's
    /// armed again right then, but not after a pause (field testing, Dec 23: at once five times in 0.35 s; that a pause helps
    /// is a guess). `everyArm`: even then. `always`: after 2 s of use, however often it's armed (Dec 11, field testing).
    enum OlderUse { case never, atArm, everyArm, always }
    static var countsOlderUse = OlderUse.never
    /// Seconds Sunshine keeps running after a lock ends the share, and so learns of an unlock. 0: frozen at once, as it was
    /// until Dec 22.
    static var sunshineAwake = 0
    /// Another app's audio is on at an unlock, so Sunshine waits 10 s for the phone to be locked again.
    static var audio = false
    /// What becomes of a use event shorter than a minute. Not known.
    enum ShortEvents: CaseIterable { case never, onTime, atOnce }
    static var shortEvents = ShortEvents.never
    /// The user's automation is on, and what they answer when it asks.
    static var automation = true
    static var shares = false
    static private(set) var front: ApplicationToken?
    /// Seconds a monitored app was used with no share, since the user was last asked or shared.
    static private(set) var unasked = 0
    /// Runs after every step of the clock.
    static var everyStep: () -> Void = {}

    private struct Monitor {
        /// When iOS says that the window ended; `isDue`: how late it says so is in it.
        var end: Foundation.Date
        var isDue = false
        let repeats: Bool
        let events: [DeviceActivityEvent.Name: DeviceActivityEvent]
        var used: [DeviceActivityEvent.Name: Int] = [:]
        /// Its events come with the next step of the clock, whatever is used.
        var atOnce = false
        /// Started in the callback of its own end: iOS never ends it (Dec 20, field testing).
        let dead: Bool
    }
    private static var monitors: [DeviceActivityName: Monitor] = [:]
    private static var startedAt: [DeviceActivityName: Foundation.Date] = [:]
    /// Ends that come from a stop or a replaced window, a moment later.
    private static var strayEnds: [DeviceActivityName] = []
    private static var ending: DeviceActivityName?
    private static let monitorExtension = ActivityMonitorExtension()

    static func turnOn(at time: String) {
        now = ISO8601DateFormatter().date(from: time)!
        DeviceActivityCenter.didStart = { name, schedule, events in
            let time = schedule.intervalEnd
            let seconds = (time.hour ?? 0) * 3600 + (time.minute ?? 0) * 60 + (time.second ?? 0)
            var end = Calendar.current.startOfDay(for: now).addingTimeInterval(Double(seconds))
            if end <= now { end += 24 * 3600 }
            // On a schedule that doesn't repeat, a use event never came (Dec 11 to 22, field testing).
            let coming = events.filter { schedule.repeats && (shortEvents != .never || threshold($0.value) >= 60) }
            monitors[name] = Monitor(end: end, repeats: schedule.repeats, events: coming, dead: name == ending)
            monitors[name]?.used = coming.mapValues { event in
                countsOlderUse == .always || shortEvents == .atOnce && threshold(event) < 60 ? threshold(event) - 2 : 0
            }
            // An event at once comes with the next second, so one armed again right then is a second after the last.
            let paused = startedAt.updateValue(now, forKey: name).map { (2...5).contains(now.timeIntervalSince($0)) } ?? false
            monitors[name]?.atOnce = !coming.isEmpty && (countsOlderUse == .everyArm || countsOlderUse == .atArm && !paused)
        }
        DeviceActivityCenter.didStop = { name in
            if monitors.removeValue(forKey: name) != nil { strayEnds.append(name) }
        }
    }

    /// Monitored, and iOS will say when it ends.
    static func isLive(_ name: DeviceActivityName) -> Bool { monitors[name].map { !$0.dead } ?? false }

    static var nothingTimed: Bool { monitors.isEmpty }

    static func isBlocked(_ app: ApplicationToken) -> Bool {
        let shield = ManagedSettingsStore(named: LockGrace.storeName).shield
        if shield.applications?.contains(app) == true { return true }
        guard app == forum, case .specific(let categories, let except)? = shield.applicationCategories else { return false }
        return categories.contains(social) && !except.contains(app)
    }

    static var websiteBlocked: Bool {
        ManagedSettingsStore(named: LockGrace.storeName).shield.webDomains?.contains(website) == true
    }

    // MARK: - The user

    /// Opens an app, which runs the user's shortcut if it's one of its apps, blocked or not. After Start Sharing the
    /// shortcut opens the app again, and that runs it once more.
    static func open(_ app: ApplicationToken) {
        front = app
        guard runsShortcut(app) else { return }
        Sunshine.startSharing(answer: shares)
        _ = runsShortcut(app)
    }

    /// Whether the shortcut goes on to Start Sharing.
    private static func runsShortcut(_ app: ApplicationToken) -> Bool {
        guard automation, let name = shortcut[app] else { return false }
        let asks = CoveredApps.opened(name)
        return asks && !Sunshine.sharing
    }

    /// Start on the block screen of the app in front, then the prompt, then another app or the same. How that can go:
    struct Start {
        /// The shortcut names the app only after Start.
        var isQuick = false
        /// The shortcut finds no name behind a block screen.
        var isNameless = false
        /// The token that iOS gives Sunshine, if it isn't the picker's.
        var token: ApplicationToken?
        /// Seconds in Sunshine, and on the Home Screen on the way back. With 0 there the shortcut names the app before
        /// iOS says that Sunshine is off the screen, as in field testing.
        var inSunshine = 3, onHome = 0
    }
    static func openAndStart(_ app: ApplicationToken, then next: ApplicationToken?, _ how: Start = Start()) {
        if how.isQuick || how.isNameless { front = app } else { open(app) }
        if how.isNameless, automation, shortcut[app] != nil { _ = CoveredApps.opened("") }
        wait(1)
        start(then: next, how)
    }
    static func start(then next: ApplicationToken?, _ how: Start = Start()) {
        guard let app = front, isBlocked(app) else { return }
        ShieldStart.press(app: app == forum ? Data() : try! JSONEncoder().encode(how.token ?? app))
        front = nil
        if let press = ShieldStart.takePress(), let pressed = press.app { CoveredApps.pressed(app: pressed) }
        AppBlocker.shared.apply(sharingActive: false)
        if how.isQuick { _ = runsShortcut(app) }
        if shares { Sunshine.share() }
        asked()
        wait(how.inSunshine)
        if how.onHome > 0 { CoveredApps.leftSunshine() }
        wait(how.onHome)
        if let next { open(next) }
        CoveredApps.leftSunshine()
    }

    static func leave() { front = nil }

    /// Goes to an app that isn't monitored.
    static func openMail() { front = mail }

    static func lock() {
        guard !locked else { return }
        if Sunshine.sharing {
            Sunshine.endShare(lock: true)
            awakeUntil = now.addingTimeInterval(Double(sunshineAwake))
        }
        locked = true
        wakesIn = nil
        protectedIn = 10
    }
    private static var awakeUntil = Foundation.Date(timeIntervalSince1970: 0)

    /// The probe file, which tells the extension that the phone is locked, can still be read for about 10 s after a lock.
    private static var protectedIn = 0
    private static func protect(after seconds: Int) {
        guard protectedIn > 0 else { return }
        protectedIn -= seconds
        if protectedIn <= 0, FileManager.default.fileExists(atPath: probe.path) {
            try! FileManager.default.removeItem(at: probe)
            try! FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
        }
    }

    /// Back in the app that was in front, which doesn't run the automation (field testing).
    static func unlock() {
        guard locked else { return }
        locked = false
        protectedIn = 0
        if FileManager.default.fileExists(atPath: probe.path) {
            try! FileManager.default.removeItem(at: probe)
            LockGrace.writeProbe()
        }
        guard now < awakeUntil else { return }
        if !audio { Sunshine.learnsOfUnlock() } else if now.addingTimeInterval(10) <= awakeUntil { wakesIn = 10 }
    }

    /// A look at the lock screen, which Face ID unlocks: the app behind it isn't in use.
    static func glance(_ seconds: Int) {
        let app = front
        front = nil
        unlock()
        wait(seconds)
        lock()
        front = app
    }

    /// Seconds until Sunshine acts on an unlock with audio on.
    private static var wakesIn: Int?

    /// iOS forgets what it was asked to watch.
    static func forgetMonitors() { monitors = [:] }

    static func asked() { unasked = 0 }

    /// Also while Screen Time's callback sleeps, so inside a wait.
    static func wait(_ seconds: Int) {
        let until = now.addingTimeInterval(Double(seconds))
        while now < until {
            let left = Int(until.timeIntervalSince(now))
            let waiting = callsEnds && monitors.values.contains { $0.end <= now && !$0.dead }
            let soon = waiting || !strayEnds.isEmpty || monitors.values.contains(where: \.atOnce)
            let step = soon ? 1 : [left, nextCall, protectedIn, wakesIn].compactMap { $0 }.filter { $0 > 0 }.min()!
            now += Double(step)
            protect(after: step)
            wakesIn = wakesIn.map { $0 - step }
            if wakesIn == 0 {
                wakesIn = nil
                Sunshine.learnsOfUnlock()
            }
            Sunshine.heartbeat()
            screenTime(after: step)
            everyStep()
        }
    }

    // MARK: - Screen Time

    private static var probe: URL {
        FileManager.appGroupFolder!.appendingPathComponent("Logs/lock-probe")
    }

    /// The app in use: in front, unlocked and not behind its block screen.
    private static var inUse: ApplicationToken? { locked ? nil : front.flatMap { isBlocked($0) ? nil : $0 } }
    /// And what Screen Time counts as in use.
    private static var counted: ApplicationToken? {
        if locked { return countsAudio ? front.flatMap { isBlocked($0) ? nil : $0 } : nil }
        return countsBlockScreen ? front : inUse
    }

    /// Seconds until Screen Time has something to say: an end, or a threshold of use.
    private static var nextCall: Int? {
        monitors.values.flatMap { monitor in
            let end = monitor.dead ? 0 : Int(monitor.end.timeIntervalSince(now).rounded(.up))
            return [end] + monitor.events.filter { counts($0.value, counted) }.map { threshold($0.value) - (monitor.used[$0.key] ?? 0) }
        }.filter { $0 > 0 }.min()
    }

    private static var callsEnds: Bool { !losesEnds && (!locked || wakesWhileLocked) }

    private static func screenTime(after seconds: Int) {
        if let inUse, monitored.contains(inUse), !Sunshine.sharing { unasked += seconds }
        let counted = counted
        var reached: [(DeviceActivityEvent.Name, DeviceActivityName)] = []
        for name in monitors.keys {
            let atOnce = monitors[name]?.atOnce == true
            monitors[name]?.atOnce = false
            for (event, watched) in monitors[name]?.events ?? [:] where atOnce || counts(watched, counted) {
                let before = monitors[name]?.used[event] ?? 0
                monitors[name]?.used[event] = atOnce ? 24 * 3600 : before + seconds
                if atOnce || before + seconds == threshold(watched) { reached.append((event, name)) }
            }
        }
        for (event, name) in reached { monitorExtension.eventDidReachThreshold(event, activity: name) }
        guard callsEnds else { return }
        let strays = strayEnds
        strayEnds = []
        for name in strays { end(name) }
        for name in monitors.keys {
            if let monitor = monitors[name], monitor.end <= now, !monitor.isDue {
                monitors[name]?.isDue = true
                monitors[name]?.end += Double(locked ? latenessLocked() : lateness())
            }
            guard let monitor = monitors[name], monitor.end <= now, !monitor.dead else { continue }
            if monitor.repeats {
                monitors[name]?.isDue = false
                monitors[name]?.end += 24 * 3600
                monitors[name]?.used = [:]
            } else {
                monitors[name] = nil // the name still counts against iOS's 20 until it's stopped
            }
            end(name)
        }
    }

    private static func end(_ name: DeviceActivityName) {
        ending = name
        monitorExtension.intervalDidEnd(for: name)
        ending = nil
    }

    private static func threshold(_ event: DeviceActivityEvent) -> Int {
        (event.threshold.minute ?? 0) * 60 + (event.threshold.second ?? 0)
    }

    /// An event with nothing to watch counts every app.
    private static func counts(_ event: DeviceActivityEvent, _ app: ApplicationToken?) -> Bool {
        guard let app else { return false }
        if event.applications.isEmpty && event.categories.isEmpty && event.webDomains.isEmpty { return true }
        return event.applications.contains(app) || app == forum && event.categories.contains(social)
    }
}

/// Sunshine's side, with its own `AppBlocker`: what `ScreenCaptureManager` does on a share's start and end
/// (`transition`, `beginLockGrace`) and when the automation's Start Sharing runs (`askFirstCheckIn`).
enum Sunshine {
    private static let defaults = UserDefaults(suiteName: "group.com.graftedsoftware.sunshine")!

    static var sharing: Bool { LockGrace.sharing }

    static func startSharing(answer: Bool, signedIn: Bool = true) {
        guard !sharing else { return }
        if AskFirst.checkIn(canAsk: signedIn) != nil {
            LockGrace.end(reason: "shortcut")
            AppBlocker.shared.apply(sharingActive: false)
            Phone.asked()
        }
        if answer && signedIn { share() }
    }

    static func share() {
        set("active")
        LockGrace.end(reason: "state-active")
        AppBlocker.shared.apply(sharingActive: true)
        heartbeat()
        Phone.asked()
    }

    static func endShare(lock: Bool = false) {
        if lock { LockGrace.begin(code: -3821) }
        set(lock ? "paused" : "idle")
        if !lock { LockGrace.end(reason: "state-idle") }
        AppBlocker.shared.apply(sharingActive: false)
    }

    /// Still running after a lock when the phone is unlocked (`wakeDuringGrace`).
    static func learnsOfUnlock() {
        guard !killed, LockGrace.end(reason: "wake-protected-data") else { return }
        AppBlocker.shared.apply(sharingActive: false)
    }

    /// Killed while sharing: the state still says active and no frame comes.
    static private(set) var killed = false
    static func kill() { killed = true }
    static func relaunch() {
        killed = false
        LockGrace.end(reason: "launch")
        set("idle")
        AppBlocker.shared.apply(sharingActive: false)
    }

    static func heartbeat() {
        guard sharing, !killed else { return }
        defaults.set(formatter.string(from: Phone.now), forKey: "lastHeartbeatAt")
    }
    private static let formatter = ISO8601DateFormatter()

    private static func set(_ state: String) { defaults.set(state, forKey: "broadcastState") }
}
