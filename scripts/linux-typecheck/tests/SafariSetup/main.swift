// Checks for Core/Capture/SafariSetup.swift, on a pretend phone: its three switches, and Safari, which can only see a
// page with the first and the third on. `swiftc Core/Capture/SafariSetup.swift main.swift && ./a.out`.
import Foundation

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAILED: \(what)")
    }
}

struct Phone {
    var allow: Bool
    var inPrivate: Bool
    var everyWebsite: Bool
    /// Whether Safari and the extension can answer (`isEnabled`, `isAllowedIncognitoAccess`).
    var safariAnswers = true
    var extensionAnswers = true
    /// Safari was left in Private, so a page opens there.
    var opensPrivate = false
    var clock = Date(timeIntervalSince1970: 1_000_000)
    var setup = SafariSetup()

    init(_ switches: (Bool, Bool, Bool)) {
        (allow, inPrivate, everyWebsite) = switches
        look()
    }

    var allOn: Bool { allow && inPrivate && everyWebsite }

    mutating func tick() { clock += 1 }

    /// The step reads Safari's answer again, each second.
    mutating func look() { setup.isOn = safariAnswers ? allow : nil }

    mutating func begin() {
        tick()
        setup.startedAt = clock
        look()
    }

    /// Sent to Settings, where the user turns on what they notice.
    mutating func settings(_ change: (inout Phone) -> Void = { _ in }) {
        leave(for: .turnOn)
        change(&self)
        back()
    }

    /// A page in Safari: the extension pings native if it may run there.
    mutating func page() {
        tick()
        guard allow, everyWebsite, inPrivate || !opensPrivate else { return }
        setup.seenAt = clock
        if opensPrivate {
            setup.inPrivate = true
        } else if extensionAnswers {
            setup.inPrivate = inPrivate
        }
    }

    mutating func checkPage() {
        leave(for: .check)
        page()
        back()
    }

    mutating func leave(for step: SafariSetup.Step) {
        tick()
        setup.trip = SafariSetup.Trip(step: step, at: clock)
    }

    /// In front again a while later, which is when the step looks again.
    mutating func back() {
        setup.trip?.hasLeft = true
        check(setup.isAway(inFront: false, now: clock + 60), "away while the app isn't in front")
        clock += 1
        check(!setup.isAway(inFront: true, now: clock), "back")
        setup.comeBack()
        look()
    }
}

let switches = (0..<8).map { ($0 & 1 != 0, $0 & 2 != 0, $0 & 4 != 0) }

// Nothing proves itself, and the first step is right from every start.
for start in switches {
    var phone = Phone(start)
    phone.page() // a page from before the setup
    phone.begin()
    check(phone.setup.next == (start.0 ? .check : .turnOn), "first step from \(start)")
    check(phone.setup.allowInPrivate == .unknown && phone.setup.allWebsites == .unknown, "nothing said yet from \(start)")
}

// Done as asked: Settings turns on whichever switch is still off, one a visit (the slowest user), and the steps end
// after at most four trips each, done only with all three on.
for start in switches {
    for safariAnswers in [true, false] {
        for opensPrivate in [true, false] {
            var phone = Phone(start)
            phone.safariAnswers = safariAnswers
            phone.opensPrivate = opensPrivate
            phone.begin()
            var trips = 0
            while phone.setup.next != .done && trips < 9 {
                trips += 1
                if phone.setup.next == .turnOn {
                    phone.settings {
                        if !$0.allow { $0.allow = true } else if !$0.everyWebsite { $0.everyWebsite = true } else { $0.inPrivate = true }
                    }
                } else {
                    phone.checkPage()
                }
            }
            let what = "from \(start), Safari answers \(safariAnswers), opens in Private \(opensPrivate)"
            check(phone.setup.next == .done, "done \(what)")
            check(phone.allOn, "all on when done \(what)")
            check(trips <= 7, "\(trips) trips \(what)")
            check([phone.setup.allowExtension, phone.setup.allowInPrivate, phone.setup.allWebsites] == [.on, .on, .on],
                  "all three marked on \(what)")
        }
    }
}

// All three turned on at once: Settings, one check, done.
do {
    var phone = Phone((false, false, false))
    phone.begin()
    phone.settings { ($0.allow, $0.inPrivate, $0.everyWebsite) = (true, true, true) }
    check(phone.setup.next == .check, "on: check next")
    check(phone.setup.allowExtension == .on, "Allow Extension ticks by itself")
    phone.checkPage()
    check(phone.setup.next == .done, "one check is enough")
}

// Already on: one check, no Settings.
do {
    var phone = Phone((true, true, true))
    phone.begin()
    check(phone.setup.next == .check, "already on: check first")
    phone.checkPage()
    check(phone.setup.next == .done, "already on: done after the check")
}

// What a check finds off is said, until Settings has been open again.
do {
    var phone = Phone((true, true, false))
    phone.begin()
    phone.checkPage()
    check(phone.setup.next == .turnOn && phone.setup.allWebsites == .off, "All Websites found off")
    check(phone.setup.allowExtension == .on && phone.setup.allowInPrivate == .unknown, "the others as known")
    phone.settings()
    check(phone.setup.next == .check && phone.setup.allWebsites == .unknown, "after Settings: check again")
    phone.checkPage()
    check(phone.setup.next == .turnOn && phone.setup.allWebsites == .off, "still off")

    phone = Phone((true, false, true))
    phone.begin()
    phone.checkPage()
    check(phone.setup.next == .turnOn && phone.setup.allowInPrivate == .off, "Private Browsing found off")
    check(phone.setup.allWebsites == .on, "All Websites on")
    phone.settings { $0.inPrivate = true }
    check(phone.setup.next == .check && phone.setup.allowInPrivate == .unknown, "Private Browsing: check again")
    phone.checkPage()
    check(phone.setup.next == .done, "Private Browsing on: done")
}

// The step stays as it was left until the user is back: Settings can take seconds to open, with the app still in front.
do {
    var phone = Phone((false, true, true))
    phone.begin()
    check(!phone.setup.isAway(inFront: true, now: phone.clock) && !phone.setup.isAway(inFront: false, now: phone.clock), "no trip yet")
    phone.leave(for: .turnOn)
    check(phone.setup.next == .turnOn, "Settings opening: still the first step")
    check(phone.setup.isAway(inFront: true, now: phone.clock + 9.9), "Settings opening")
    check(!phone.setup.isAway(inFront: true, now: phone.clock + 10), "Settings beside the app, or never opened")
    phone.allow = true
    phone.back()
    check(phone.setup.next == .check && phone.setup.trip == nil, "back from Settings: the check")
    phone.leave(for: .check)
    check(phone.setup.next == .check && phone.setup.allWebsites == .unknown, "the check page opening: nothing found off yet")
    phone.back()
    check(phone.setup.next == .turnOn && phone.setup.allWebsites == .off, "back from a check that saw no page")
}

// Any page proves it, not only the check page. The extension switched off since shows as off.
do {
    var phone = Phone((true, true, true))
    phone.begin()
    phone.page()
    check(phone.setup.next == .done, "a page of the user's own")
    phone = Phone((true, true, true))
    phone.begin()
    phone.allow = false
    phone.look()
    check(phone.setup.next == .turnOn && phone.setup.allowExtension == .unknown, "switched off before any page")
}

// Neither answer holds setup up: Safari that can't say (Settings first, then the check), the extension that can't
// (done, with Private Browsing left unmarked).
do {
    var phone = Phone((true, true, true))
    phone.safariAnswers = false
    phone.begin()
    check(phone.setup.next == .turnOn, "Safari can't say: Settings first")
    phone.settings()
    check(phone.setup.next == .check, "Safari can't say: then the check")
    phone.extensionAnswers = false
    phone.checkPage()
    check(phone.setup.next == .done && phone.setup.allowInPrivate == .unknown, "the extension can't say: done")
    // A page in a Private tab says it.
    phone.opensPrivate = true
    phone.page()
    check(phone.setup.allowInPrivate == .on, "a Private tab's page")
}

// The check page is the signed-in server's alone.
let server = URL(string: "https://sunshine.example.com")!
for (origin, server, same) in [
    ("https://sunshine.example.com", server, true),
    ("https://sunshine.example.com:443", server, true),
    ("https://SUNSHINE.example.com", server, true),
    ("http://sunshine.example.com", server, false),
    ("https://example.com", server, false),
    ("https://sunshine.example.com.evil.example", server, false),
    ("https://sunshine.example.com:8443", server, false),
    ("http://100.64.0.10:8092", URL(string: "http://100.64.0.10:8092/")!, true),
    ("http://100.64.0.10", URL(string: "http://100.64.0.10:8092")!, false),
    ("http://100.64.0.10", URL(string: "http://100.64.0.10:80/base")!, true),
    ("null", server, false),
    ("", server, false),
] as [(String, URL, Bool)] {
    check(SafariSetup.isCheckPage(origin: origin, server: server) == same, "\(origin) on \(server)")
}

print(failures == 0 ? "SafariSetup tests: \(checks) passed" : "SafariSetup tests: \(failures) of \(checks) FAILED")
exit(failures == 0 ? 0 : 1)
