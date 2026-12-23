// Run by check.sh with the real ScreenTime/*.swift, activity monitor extension and AppBlocker on the pretend phone in
// Phone.swift: when the monitored apps are blocked, and that they never stay open with nobody asked (`AskFirst`).
import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

var failures = 0
func expect(_ condition: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what()) [\(Phone.now), last: \(AskFirst.lastLine ?? "-")]")
    }
}

let group = UserDefaults(suiteName: "group.com.graftedsoftware.sunshine")!
for key in group.dictionaryRepresentation().keys { group.removeObject(forKey: key) } // from a run before
FileManager.appGroupFolder = FileManager.default.temporaryDirectory.appendingPathComponent("ask-first-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: FileManager.appGroupFolder!, withIntermediateDirectories: true)
let logFile = FileManager.appGroupFolder!.appendingPathComponent("Logs/console.log")
func consoleLog() -> String { (try? String(contentsOf: logFile, encoding: .utf8)) ?? "" }

let minute = 60
let apps = [Phone.video, Phone.chat]
var allBlocked: Bool { apps.allSatisfy(Phone.isBlocked) }
var allOpen: Bool { !apps.contains(where: Phone.isBlocked) }

/// A phone with two monitored apps, one of them through its category, and a website.
func start(askFirst: Bool = true, at time: String = "2026-12-22T10:00:00Z") {
    if Sunshine.killed { Sunshine.relaunch() }
    Phone.unlock()
    Phone.leave()
    Phone.automation = true
    Phone.shares = false
    Phone.wakesWhileLocked = true
    Phone.lateness = { 0 }
    Phone.latenessLocked = { 0 }
    Phone.losesEnds = false
    Phone.countsAudio = false
    Phone.countsBlockScreen = false
    Phone.countsOlderUse = .never
    Phone.shortEvents = .never
    Phone.sunshineAwake = 0
    Phone.audio = false
    DeviceActivityCenter.refusesShortEvents = false
    AppBlocker.shared.reset()
    if Sunshine.sharing { Sunshine.endShare() }
    DeviceActivityCenter().stopMonitoring()
    Phone.turnOn(at: time)
    var selection = FamilyActivitySelection()
    selection.applicationTokens = [Phone.video]
    selection.categoryTokens = [Phone.social]
    selection.webDomainTokens = [Phone.website]
    AppBlocker.shared.choose(selection)
    AskFirst.setOn(askFirst)
    group.set(15, forKey: "askFirstBlockMinutes") // what the cases below spell out
    AppBlocker.shared.apply(sharingActive: false)
}

/// Asked once and skipped, then the 15 minutes are over.
func rest() {
    Phone.open(Phone.video)
    Phone.leave()
    Phone.wait(15 * minute + 2)
    expect(AskFirst.isResting && allOpen, "15 minutes after a skipped share nothing is blocked")
}

// Off (Developer): blocked whenever there's no share, whatever the automation does.
start(askFirst: false)
let linesAbove = consoleLog().components(separatedBy: "ask-first").count
Phone.open(Phone.video)
Phone.wait(60 * minute)
expect(allBlocked && Phone.websiteBlocked, "off: always blocked")
expect(Phone.nothingTimed, "off: nothing timed")
expect(consoleLog().components(separatedBy: "ask-first").count == linesAbove, "off: nothing logged")

// A new phone: on, and blocked all day until the automation has run once.
AppBlocker.shared.reset()
expect(AskFirst.isOn && AskFirst.shortcutSeenAt == nil && Phone.nothingTimed, "nothing stored: on, and not asked yet")
start()
Phone.wait(24 * 60 * minute)
expect(allBlocked && Phone.websiteBlocked, "blocked until the automation has run")
expect(AskFirst.blockEndsAt == nil, "with no end")

// A skipped share: blocked for 15 minutes, then nothing is, but for the website.
Phone.open(Phone.video)
expect(allBlocked, "a skipped share blocks")
Phone.wait(14 * minute + 50)
expect(allBlocked, "still blocked at 14:50")
Phone.wait(12)
expect(allOpen && AskFirst.isResting, "open at 15:02")
expect(Phone.websiteBlocked, "a website picked by itself stays blocked: the automation can't cover it")
expect(Phone.isLive(AskFirst.watch), "and use is watched")
Phone.leave()

// Developer's other lengths, from the next block on.
for minutes in AskFirst.blockChoices {
    start()
    AskFirst.blockMinutes = minutes
    Phone.open(Phone.video)
    Phone.leave()
    AskFirst.blockMinutes = 15
    Phone.wait(minutes * minute - 10)
    expect(allBlocked, "\(minutes) min: blocked 10 s before the end")
    Phone.wait(12)
    expect(allOpen && AskFirst.isResting, "\(minutes) min: open 2 s after it")
}
AskFirst.blockMinutes = 7
expect(AskFirst.blockMinutes == AskFirst.defaultBlockMinutes, "a length that isn't offered counts as the default")
group.removeObject(forKey: "askFirstBlockMinutes")
expect(AskFirst.blockMinutes == 5, "which is 5 minutes")

// The block sat out on the block screen: the app opens with nobody asked, once, for a minute.
start()
AskFirst.blockMinutes = 5
Phone.open(Phone.video)
Phone.wait(5 * minute + 50)
expect(allOpen && Phone.unasked == 50, "sat out: open, and used with nobody asked")
Phone.wait(12)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "until a minute of it")
Phone.wait(24 * 60 * minute)
expect(allBlocked, "then blocked until it's asked about, however long it's sat out")

// Screen Time counts the time in front of the block screen: the block lasts as long as somebody is there and ends 90 s
// after the last use it counted, whatever length was chosen. Also if the events count the day's earlier use at first.
for (events, older) in [(Phone.ShortEvents.onTime, Phone.OlderUse.never), (.never, .never), (.onTime, .atArm), (.never, .atArm)] {
    start()
    Phone.countsBlockScreen = true
    Phone.shortEvents = events
    Phone.countsOlderUse = older
    AskFirst.blockMinutes = 5
    let which = "(short events \(events), older use \(older))"
    Phone.open(Phone.video)
    Phone.wait(40 * minute)
    expect(allBlocked && AskFirst.countsBlockScreen, "still in front of the block screen after 40 minutes: blocked \(which)")
    Phone.leave()
    Phone.wait(25)
    expect(allBlocked, "left for 25 s: blocked \(which)")
    Phone.wait(67)
    expect(allOpen && AskFirst.isResting, "left for 92 s: open \(which)")
    // The phone has shown that it counts, so the next block ends as soon.
    Phone.open(Phone.video)
    Phone.leave()
    Phone.wait(85)
    expect(allBlocked, "skipped again and left: blocked for 85 s \(which)")
    Phone.wait(7)
    expect(allOpen && AskFirst.isResting, "and open after 92 \(which)")
}

// A shorter length is kept to, and the switch forgets what the phone has shown.
start()
Phone.countsBlockScreen = true
AskFirst.blockMinutes = 5
Phone.open(Phone.video)
Phone.wait(62)
Phone.leave()
expect(AskFirst.countsBlockScreen, "a minute on the block screen: counted")
AskFirst.blockMinutes = 1
Phone.open(Phone.video)
Phone.leave()
Phone.wait(62)
expect(allOpen && AskFirst.isResting, "1 min chosen: open after 1 minute")
AskFirst.setOn(false)
expect(!AskFirst.countsBlockScreen, "switched off: forgotten")

// Older use counted every time the events are armed says nothing about the block screen.
start()
Phone.countsOlderUse = .everyArm
Phone.open(Phone.video)
Phone.wait(14 * minute + 50)
expect(allBlocked && !AskFirst.countsBlockScreen, "older use counted every time: the block's length is as chosen")

// An app's own website in Safari counts as use of the app: nobody is in front of a block screen.
start()
Phone.countsBlockScreen = true
Phone.shortEvents = .onTime
group.set(Phone.now.addingTimeInterval(Double(15 * minute)), forKey: "safariActiveUntil")
Phone.open(Phone.video)
Phone.wait(14 * minute + 50)
group.removeObject(forKey: "safariActiveUntil")
Phone.leave()
expect(allBlocked && !AskFirst.countsBlockScreen, "used in Safari during a block: the block's length is as chosen")
Phone.wait(12)
expect(allOpen && AskFirst.isResting, "and not longer")

// A minute of another app during a block is logged and changes nothing. At rest it isn't use of a monitored app.
start()
Phone.shortEvents = .onTime
let anyUsesAbove = consoleLog().components(separatedBy: "block-any-use").count
Phone.open(Phone.video)
Phone.openMail()
Phone.wait(62)
expect(consoleLog().components(separatedBy: "block-any-use").count == anyUsesAbove + 1, "a minute of another app during a block: logged")
Phone.wait(13 * minute + 48)
expect(allBlocked && !AskFirst.countsBlockScreen, "and nothing more: blocked at 14:50")
Phone.wait(12)
expect(allOpen && AskFirst.isResting, "and open at 15:02")
Phone.wait(60 * minute)
expect(allOpen && AskFirst.isResting, "an hour of another app at rest: still at rest")

// Asked again and again, as when the shortcut opens the app after each skip: the windows of the blocks before, stopped
// early, end too, one of them under the name that's in use again. That isn't the end of the block.
start()
for _ in 1...3 { Phone.open(Phone.video) }
Phone.wait(14 * minute + 50)
expect(allBlocked, "asked three times: still blocked at 14:50")
Phone.wait(12)
expect(allOpen && AskFirst.isResting, "and open at 15:02")
Phone.leave()

// At rest for days, then asked: blocked from before the prompt, open with the share, and nothing left running.
Phone.wait(26 * 60 * minute)
expect(allOpen, "at rest the next day too")
Phone.shares = true
Phone.open(Phone.chat)
expect(allOpen && Sunshine.sharing, "shared: open")
expect(!Phone.isLive(AskFirst.watch) && AskFirst.blockEndsAt == nil, "shared: ask first has nothing running")
Phone.wait(30 * minute)
expect(allOpen, "open as long as the share lasts")
Sunshine.endShare()
expect(allBlocked, "the share ended: blocked")
Phone.wait(15 * minute + 2)
expect(allOpen && AskFirst.isResting, "and 15 minutes later nothing is")

// A lock ends the share: open while locked, blocked within 45 s of the unlock, then 15 minutes.
start()
Phone.shares = true
Phone.open(Phone.video)
Phone.lock()
Phone.wait(20 * minute)
expect(allOpen, "locked: open, for the audio")
Phone.unlock()
Phone.wait(47)
expect(allBlocked, "unlocked straight into the app: blocked")
Phone.wait(14 * minute + 30)
expect(allBlocked, "for 15 minutes")
Phone.wait(40)
expect(allOpen && AskFirst.isResting, "then nothing is")

// Locked for up to a minute, within 25 s of the unlock; and at once if Sunshine is still running, as it is for the first
// half minute.
for seconds in [32, 45, 55] {
    start()
    Phone.shares = true
    Phone.open(Phone.video)
    Phone.lock()
    Phone.wait(seconds)
    Phone.unlock()
    Phone.wait(27)
    expect(allBlocked, "unlocked after \(seconds) s: blocked within 27")
}
for seconds in [1, 3, 9, 15, 28] {
    start()
    Phone.sunshineAwake = 29
    Phone.shares = true
    Phone.open(Phone.video)
    Phone.lock()
    Phone.wait(seconds)
    expect(allOpen, "locked for \(seconds) s with Sunshine running: open, for the audio")
    Phone.unlock()
    expect(allBlocked && !LockGrace.isActive, "unlocked: blocked at once")
    Phone.leave()
    Phone.wait(15 * minute + 2)
    expect(allOpen && AskFirst.isResting, "for 15 minutes")
}

// Listening through a lock, a look at the lock screen doesn't stop the audio, whenever it comes; the unlock after it
// blocks. With audio on, Sunshine takes 10 s to act on an unlock.
start()
Phone.sunshineAwake = 29
Phone.audio = true
Phone.shares = true
Phone.open(Phone.video)
Phone.lock()
for look in 1...70 {
    Phone.wait(look == 1 ? 5 : 33)
    Phone.glance(4)
    Phone.wait(12)
    expect(allOpen && LockGrace.isActive, "look \(look) at the lock screen: the audio plays on")
}
Phone.unlock()
Phone.wait(47)
expect(allBlocked, "unlocked: blocked")
for seconds in [3, 15, 27] {
    Sunshine.share()
    Phone.lock()
    Phone.wait(seconds)
    Phone.unlock()
    Phone.wait(9)
    expect(allOpen, "unlocked \(seconds) s after a lock with audio on: open for 9 s")
    Phone.wait(11)
    expect(allBlocked, "blocked within 20")
}

// What a check saw in the lock before says nothing about this one.
start()
Phone.shares = true
Phone.open(Phone.video)
Phone.lock()
Phone.wait(28)
Phone.unlock()
Phone.wait(5)
Phone.open(Phone.video)
Phone.lock()
Phone.wait(27)
Phone.glance(4)
Phone.wait(minute)
expect(allOpen && LockGrace.isActive, "a check saw the unlock before, and the next lock's first one a look: the audio plays on")

// However long the lock was: the checks Sunshine sets at the lock are minutes apart after the first six.
for minutes in [4, 7, 11, 14, 40] {
    start()
    Phone.shares = true
    Phone.open(Phone.video)
    let before = consoleLog().components(separatedBy: "lock-unlock-check locked").count
    Phone.lock()
    Phone.wait(minutes * minute + 5)
    let wakes = consoleLog().components(separatedBy: "lock-unlock-check locked").count - before
    expect(wakes <= 2 * minutes + 20, "locked for \(minutes) minutes: the extension isn't woken much more than twice a minute (\(wakes) times)")
    Phone.unlock()
    Phone.wait(47)
    expect(allBlocked, "unlocked after \(minutes) minutes: blocked")
}

// No check comes: a minute of use does it. That's after the unlock; the audio through a lock, if Screen Time counts it,
// plays on.
for audio in [false, true] {
    start()
    Phone.countsAudio = audio
    Phone.shares = true
    Phone.open(Phone.video)
    Phone.losesEnds = true
    Phone.lock()
    Phone.wait(3 * 60 * minute)
    expect(allOpen, "locked for 3 hours: open (audio \(audio))")
    Phone.unlock()
    Phone.wait(62)
    expect(allBlocked, "no check came: blocked after a minute of use (audio \(audio))")
}

// The audio plays on even if Screen Time counts it, and the day's earlier use with it, seconds after the lock.
start()
Phone.shares = true
Phone.open(Phone.video)
Phone.countsAudio = true
Phone.countsOlderUse = .always
Phone.lock()
Phone.wait(20)
expect(allOpen, "older use counted right after the lock: open")
Phone.wait(3 * 60 * minute)
expect(allOpen, "for as long as it's locked")
Phone.unlock()
Phone.wait(47)
expect(allBlocked, "and blocked after the unlock")

// Screen Time only calls at the unlock: the same, from there.
start()
Phone.wakesWhileLocked = false
Phone.shares = true
Phone.open(Phone.video)
Phone.lock()
Phone.wait(8 * 60 * minute)
Phone.unlock()
Phone.wait(47)
expect(allBlocked, "a night later: blocked after the unlock")

// The phone is locked on the block screen and the 15 minutes run out: open while it's locked, blocked again after the
// unlock, for 2 minutes and not more.
for wakes in [true, false] {
    start()
    Phone.wakesWhileLocked = wakes
    Phone.open(Phone.video)
    Phone.wait(5 * minute)
    Phone.lock()
    Phone.wait(60 * minute)
    if wakes { expect(allOpen && !AskFirst.isResting, "locked and over: open, so its notifications come") }
    Phone.unlock()
    Phone.wait(47)
    expect(allBlocked, "unlocked on the block screen: still blocked (wakes \(wakes))")
    Phone.lock()
    Phone.wait(10 * minute)
    Phone.unlock()
    Phone.wait(5)
    expect(allOpen && AskFirst.isResting, "2 minutes later it's over, locked or not (wakes \(wakes))")
}

// They run out seconds before the unlock, and iOS only says so then: the same (62 s late, field testing).
start()
Phone.wakesWhileLocked = false
Phone.open(Phone.video)
Phone.wait(14 * minute)
Phone.lock()
Phone.wait(minute + 15)
Phone.unlock()
Phone.wait(2 * minute - 10)
expect(allBlocked, "unlocked on the block screen 15 s after its time ran out: still blocked")
Phone.wait(15)
expect(allOpen && AskFirst.isResting, "for 2 minutes")

// The automation is switched off: a minute of use nobody asked about, then blocked all day.
start()
rest()
Phone.automation = false
Phone.open(Phone.video)
Phone.wait(30)
Phone.open(Phone.chat)
Phone.wait(28)
expect(allOpen, "58 seconds of use at rest: open")
Phone.wait(3)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "a minute of it: blocked")
expect(consoleLog().contains("ask-first use-reached after="), "and logged")
Phone.wait(24 * 60 * minute)
expect(allBlocked, "all day, and the next")
Phone.automation = true
Phone.open(Phone.video)
Phone.leave()
Phone.wait(15 * minute + 2)
expect(allOpen && AskFirst.isResting, "until the automation runs again")

// Blocked all day, the time on a block screen is counted too, and sets no end.
for events in [Phone.ShortEvents.onTime, .never] {
    for neverAsked in [true, false] {
        start()
        Phone.countsBlockScreen = true
        Phone.shortEvents = events
        if !neverAsked {
            Phone.open(Phone.video)
            Phone.leave()
            Phone.wait(15 * minute + 2)
        }
        Phone.automation = false
        Phone.open(Phone.video)
        Phone.wait(neverAsked ? 62 : 124)
        let which = "(short events \(events), \(neverAsked ? "never asked" : "the automation gone"))"
        expect(allBlocked && AskFirst.shortcutSeenAt == nil, "blocked all day \(which)")
        expect(AskFirst.countsBlockScreen && AskFirst.blockEndsAt == nil, "a minute on its block screen: counted, and no end \(which)")
        Phone.leave()
        Phone.wait(24 * 60 * minute)
        expect(allBlocked && AskFirst.blockEndsAt == nil, "and still blocked a day later \(which)")
    }
}

// The event for 15 s of it blocks sooner if iOS sends one on time. Sent too soon, never sent or refused, the minute's does.
for (events, refused, seconds) in [(Phone.ShortEvents.onTime, false, 15), (.atOnce, false, 60), (.never, false, 60), (.onTime, true, 60)] {
    start()
    Phone.shortEvents = events
    DeviceActivityCenter.refusesShortEvents = refused
    rest()
    Phone.automation = false
    Phone.open(Phone.video)
    Phone.wait(seconds - 2)
    expect(allOpen, "short events \(events), refused \(refused): open for \(seconds - 2) s")
    Phone.wait(3)
    expect(allBlocked && AskFirst.shortcutSeenAt == nil, "short events \(events), refused \(refused): blocked after \(seconds) s")
}

// Older use counted as the block ends: that's no missing automation, and the minute is counted from there. If the events
// keep coming at once, they count.
start()
Phone.shortEvents = .onTime
Phone.countsOlderUse = .atArm
rest()
Phone.wait(60 * minute)
expect(allOpen && AskFirst.isResting, "events for older use as the block ended: still at rest")
Phone.automation = false
Phone.open(Phone.video)
Phone.wait(16)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "and 15 s of use nobody asked about blocks")
start()
Phone.countsOlderUse = .always
Phone.open(Phone.video)
Phone.wait(15 * minute + 15)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "sat out, with older use counted every time: blocked within 15 s")
start()
Phone.countsOlderUse = .everyArm
Phone.open(Phone.video)
Phone.leave()
Phone.wait(15 * minute + 15)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "counted at once every time: nothing would notice a missing automation, so blocked")

// Shared while the extension waits to count again: that starts nothing.
start()
Phone.countsOlderUse = .atArm
Phone.open(Phone.video)
Phone.shares = true
Phone.everyStep = {
    Phone.everyStep = {}
    Phone.open(Phone.video)
}
Phone.wait(1)
expect(Sunshine.sharing && allOpen && !Phone.isLive(AskFirst.watch), "shared before use was counted again: not counted")

// An app's own website counts as use of the app. Safari has its own monitoring, so that isn't a missing automation.
for events in Phone.ShortEvents.allCases {
    start()
    Phone.shortEvents = events
    rest()
    Phone.automation = false
    group.set(Phone.now.addingTimeInterval(Double(10 * minute)), forKey: "safariActiveUntil")
    let before = consoleLog().components(separatedBy: "use-reached").count
    Phone.open(Phone.video)
    Phone.wait(10 * minute - 10)
    expect(allOpen && Phone.isLive(AskFirst.watch), "used in Safari: watched on (short events \(events))")
    let wakes = consoleLog().components(separatedBy: "use-reached").count - before
    expect(wakes <= 20, "and the extension isn't woken more than twice a minute (short events \(events): \(wakes) times)")
    group.removeObject(forKey: "safariActiveUntil")
    Phone.wait(62)
    expect(allBlocked, "used in the app: blocked (short events \(events))")
}

// Signed out, nothing can ask: blocked all day.
start()
rest()
Sunshine.startSharing(answer: true, signedIn: false)
Phone.wait(60 * minute)
expect(allBlocked && AskFirst.shortcutSeenAt == nil, "signed out: blocked all day")

// The switches: ask first off, monitoring off and on, other apps.
start()
rest()
AskFirst.setOn(false)
AppBlocker.shared.apply(sharingActive: false)
expect(allBlocked && Phone.nothingTimed, "ask first off: blocked, nothing timed")
start()
rest()
AppBlocker.shared.setEnabled(false)
expect(allOpen && !Phone.websiteBlocked && Phone.nothingTimed, "monitoring off: nothing blocked or timed")
AppBlocker.shared.setEnabled(true)
expect(allBlocked, "monitoring on again: blocked")
Phone.wait(15 * minute + 2)
expect(allOpen && AskFirst.isResting, "for 15 minutes")
var other = FamilyActivitySelection()
other.applicationTokens = [Phone.chat]
AppBlocker.shared.choose(other)
expect(allOpen && Phone.isLive(AskFirst.watch), "other apps chosen at rest: still open and watched")
Phone.automation = false
Phone.open(Phone.video)
Phone.wait(10 * minute)
expect(!Phone.isBlocked(Phone.chat), "an app no longer chosen doesn't count")
Phone.open(Phone.chat)
Phone.wait(62)
expect(Phone.isBlocked(Phone.chat), "one just chosen does")

// Killed while sharing: the share's own backstop blocks, and that ends after 15 minutes too.
start()
Phone.shares = true
Phone.open(Phone.video)
Phone.wait(5 * minute)
Sunshine.kill()
Phone.wait(4 * minute)
expect(allBlocked, "killed while sharing: blocked")
Phone.leave()
Phone.wait(15 * minute + 60)
expect(allOpen && AskFirst.isResting, "for 15 minutes")
Sunshine.relaunch()

// iOS refuses the watch: nothing would notice a missing automation, so the apps stay blocked until it takes one.
start()
DeviceActivityCenter.refused = [AskFirst.watch]
Phone.open(Phone.video)
Phone.leave()
Phone.wait(60 * minute)
expect(allBlocked && !AskFirst.isResting, "no watch, no rest")
DeviceActivityCenter.refused = []
Phone.wait(15 * minute + 2)
expect(allOpen && AskFirst.isResting, "a watch, and rest")

let refusedAbove = consoleLog().components(separatedBy: "arm-failed").count - 1

// iOS forgets its monitors: blocked stays blocked, and the next time Sunshine runs it puts them back.
Phone.forgetMonitors()
DeviceActivityCenter().stopMonitoring()
AppBlocker.shared.apply(sharingActive: false)
expect(allOpen && Phone.isLive(AskFirst.watch), "at rest: watched again")
Phone.open(Phone.video)
Phone.leave()
Phone.forgetMonitors()
Phone.wait(60 * minute)
expect(allBlocked, "blocked: an end that never comes leaves it so")
AppBlocker.shared.apply(sharingActive: false)
expect(allBlocked, "and Sunshine opened an hour later doesn't open the apps")
Phone.wait(2 * minute + 2)
expect(allOpen && AskFirst.isResting, "but 2 minutes on they are")

// Developer's reset: as on a new phone.
start()
Phone.countsBlockScreen = true
Phone.open(Phone.video)
Phone.wait(62)
AskFirst.setOn(false)
AppBlocker.shared.reset()
expect(AskFirst.isOn && AskFirst.shortcutSeenAt == nil && !AskFirst.countsBlockScreen && Phone.nothingTimed, "a reset forgets the switch and what the phone has shown")
expect(AskFirst.blockMinutes == AskFirst.defaultBlockMinutes, "and the block's length")

// Around midnight a Screen Time window can't start the day before, so the block lasts until 00:15.
start(at: "2026-12-22T23:50:00Z")
Phone.open(Phone.video)
Phone.leave()
Phone.wait(24 * minute)
expect(allBlocked, "23:50: blocked until 00:15")
Phone.wait(3 * minute)
expect(allOpen && AskFirst.isResting, "and not longer")

// The block screen's Start leaves its press for the app, once, and not for long.
ShieldStart.press()
Phone.wait(2)
expect(ShieldStart.takePress() == 2000 && ShieldStart.takePress() == nil, "a press counts once")
ShieldStart.press()
Phone.wait(20)
expect(ShieldStart.takePress() == nil, "and not after 20 s")

// Anything in any order, on 60 phones for about half a day each.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var mostUnasked = 0
for phone in 1...60 where failures == 0 {
    var dice = Dice(state: UInt64(phone))
    var did: [String] = []
    start()
    Phone.wakesWhileLocked = phone % 3 != 0
    Phone.countsAudio = phone % 7 == 0
    Phone.countsBlockScreen = .random(using: &dice)
    Phone.shortEvents = Phone.ShortEvents.allCases.randomElement(using: &dice)!
    Phone.countsOlderUse = [.never, .atArm, .always].randomElement(using: &dice)!
    Phone.sunshineAwake = Bool.random(using: &dice) ? 29 : 0
    Phone.audio = .random(using: &dice)
    let punctual = phone % 2 == 0
    Phone.lateness = { punctual ? 0 : Int.random(in: 0...3, using: &dice) }
    Phone.latenessLocked = { punctual ? 0 : Int.random(in: 0...97, using: &dice) }
    // What a lock does with the apps (Developer): open, and on some phones blocked, or open but for one.
    LockGrace.mode = phone % 5 == 1 ? .off : phone % 5 == 2 ? .picked : .all
    var picked = FamilyActivitySelection()
    picked.applicationTokens = [Phone.video]
    LockGrace.pickedApps = picked
    AskFirst.blockMinutes = AskFirst.blockChoices[phone % AskFirst.blockChoices.count]
    Phone.everyStep = {
        guard failures == 0 else { return }
        var what: String { "phone \(phone) after \(did.suffix(12).joined(separator: ", "))" }
        // 45 s until the checks after an unlock block, twice, and a minute at rest. Each can come late, but not the
        // minute of use after an unlock.
        mostUnasked = max(mostUnasked, Phone.unasked)
        expect(Phone.unasked <= (punctual ? 150 : 200), "\(what): \(Phone.unasked) s of use nobody asked about")
        guard AskFirst.isOn, !Sunshine.killed else { return }
        if Sunshine.sharing {
            expect(allOpen && !AskFirst.isResting && AskFirst.blockEndsAt == nil, "\(what): sharing, so ask first has nothing to do")
        } else if AskFirst.isResting {
            expect(allOpen && Phone.isLive(AskFirst.watch), "\(what): at rest, open and watched")
        } else if AskFirst.shortcutSeenAt != nil, !LockGrace.isActive, AppBlocker.shared.enabled {
            expect(allBlocked && AskFirst.blockEndsAt != nil, "\(what): blocked, with an end")
        }
    }
    for _ in 0..<60 where failures == 0 {
        let action = Int.random(in: 0..<18, using: &dice)
        switch action {
        case 0, 1: Phone.shares = true; if !Phone.locked { did.append("share"); Phone.open(apps.randomElement(using: &dice)!) }
        case 2, 3, 4: Phone.shares = false; if !Phone.locked { did.append("skip"); Phone.open(apps.randomElement(using: &dice)!) }
        case 5: Phone.automation = false; if !Phone.locked { did.append("open unasked"); Phone.open(apps.randomElement(using: &dice)!) }; Phone.automation = true
        case 6: did.append("leave"); Phone.leave()
        case 7, 8, 9: did.append("lock"); Phone.lock()
        case 10, 11, 12: did.append("unlock"); Phone.unlock()
        case 13: if Sunshine.sharing, !Sunshine.killed { did.append("stop"); Sunshine.endShare() }
        case 14: if Sunshine.sharing, !Sunshine.killed { did.append("stop, frozen"); Sunshine.endShare(lock: true) }
        case 15, 16: if Phone.locked { did.append("glance"); Phone.glance(4) }
        default:
            if Sunshine.killed { did.append("relaunch"); Sunshine.relaunch() } else if Sunshine.sharing { did.append("kill"); Sunshine.kill() }
        }
        let seconds = [3, 20, 45, 100, 400, 1000, 3000].randomElement(using: &dice)!
        did.append("\(seconds) s")
        Phone.wait(seconds)
    }
    // And it always comes back to rest, whatever happened, once a share is skipped.
    if Sunshine.killed { Sunshine.relaunch() }
    Phone.unlock()
    if Sunshine.sharing { Sunshine.endShare() }
    Phone.shares = false
    Phone.open(Phone.video)
    Phone.leave()
    let blockFor = Int(AskFirst.blockEndsAt?.timeIntervalSince(Phone.now) ?? 1_000_000)
    // A Screen Time window can't start the day before, so around midnight a block can last until 00:15:30.
    let clock = Calendar.current.dateComponents([.hour, .minute], from: Phone.now)
    let byMidnight = clock.hour == 23 && clock.minute! >= 45 || clock.hour == 0 && clock.minute! < 16
    expect(blockFor <= (byMidnight ? 31 : AskFirst.blockMinutes) * minute, "phone \(phone): \(blockFor) s")
    Phone.wait(blockFor + (punctual ? 2 : 5))
    expect(AskFirst.isResting && allOpen, "phone \(phone): back at rest after a skipped share")
    Phone.everyStep = {}
}
let refusals = consoleLog().components(separatedBy: "arm-failed").count - 1
expect(refusals == refusedAbove, "iOS refused \(refusals - refusedAbove) monitors it wasn't told to")

try? FileManager.default.removeItem(at: FileManager.appGroupFolder!)
if failures == 0 {
    print("AskFirst tests: all passed (at most \(mostUnasked) s of use nobody asked about)")
} else {
    print("AskFirst tests: \(failures) failed")
    exit(1)
}
