// Run by check.sh with Core/Detection/CaptureConfirm.swift (Foundation only): screen share's
// "a report needs two captures" (iOS 1.7.11), as Windows' `core::confirm` tests.
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

// Medium's cut-offs, the 5 s interval's window (5 × 2.5 + 1).
let window: TimeInterval = 13.5
let t0 = Date(timeIntervalSince1970: 0)
func judge(_ c: inout CaptureConfirm, _ score: Double, _ seconds: Double, rules: CaptureConfirm.Rules = .init())
    -> CaptureConfirm.Judged {
    c.judge(score, at: t0.addingTimeInterval(seconds), digest: 0.60, urgent: 0.90, rules: rules, window: window)
}

// A lone capture at review level is held; the next, clean, reports nothing.
var c = CaptureConfirm()
let held = judge(&c, 0.74, 0)
expect(held.score == 0 && held.held == "held review" && held.looks == nil, "a lone review capture is held (\(held))")
expect(judge(&c, 0.05, 5).score == 0.05, "a clean capture reports as scored")

// Two in a row report as scored.
c = CaptureConfirm()
_ = judge(&c, 0.74, 0)
let pair = judge(&c, 0.70, 5)
expect(pair == .init(score: 0.70, note: " review=confirmed", held: nil, looks: 2), "two in a row confirm (\(pair))")

// Dec 18 (a shirtless man about 4 s): the second look must be 5 s after the first. One sooner
// neither confirms nor starts a new hold; the look at 5 s does.
c = CaptureConfirm()
_ = judge(&c, 0.89, 0)
let soon = judge(&c, 0.89, 4.1)
expect(soon.score == 0 && soon.held == "held review", "4.1 s later is too soon (\(soon))")
expect(judge(&c, 0.89, 5).note == " review=confirmed", "5 s after the first confirms")
c = CaptureConfirm()
_ = judge(&c, 0.89, 0)
_ = judge(&c, 0.89, 4.1)
expect(judge(&c, 0.00, 5).score == 0, "gone at 5 s: nothing")
expect(judge(&c, 0.89, 9).held == "held review", "and a new run starts over")
c = CaptureConfirm()
_ = judge(&c, 0.89, 0)
expect(judge(&c, 0.89, 4.8).note == " review=confirmed", "a recheck timed on another clock may land a little early")

// field testing (Dec 3, a cartoon gun in a YouTube Short): 0.74, then 0.05, then 0.85 4 s after the first.
c = CaptureConfirm()
_ = judge(&c, 0.74, 0)
_ = judge(&c, 0.05, 5)
let log22 = judge(&c, 0.85, 10)
expect(log22.score == 0 && log22.held == "held review", "flagged, clean, flagged is held again (\(log22))")
expect(judge(&c, 0.00, 15).score == 0, "and gone by the next capture: nothing")
// Before 1.7.11 (the rule off): they paired.
c = CaptureConfirm()
let off = CaptureConfirm.Rules(next: false)
_ = judge(&c, 0.74, 0, rules: off)
_ = judge(&c, 0.05, 5, rules: off)
expect(judge(&c, 0.85, 10, rules: off).note == " review=confirmed", "with the rule off, any two in the window pair")

// The window still bounds a pair when captures in between were skipped (an unchanged screen).
c = CaptureConfirm()
_ = judge(&c, 0.74, 0)
expect(judge(&c, 0.74, 14).held == "held review", "too far apart: held again")

// Urgent: a lone one is held; two in a row confirm; a clean one between drops it.
c = CaptureConfirm()
let urgentHeld = judge(&c, 0.95, 0)
expect(urgentHeld.score == 0 && urgentHeld.held == "held urgent" && urgentHeld.looks == 1, "a lone urgent is held (\(urgentHeld))")
let urgentPair = judge(&c, 0.92, 5)
expect(urgentPair == .init(score: 0.92, note: " urgent=confirmed", held: nil, looks: 2), "two urgent in a row (\(urgentPair))")
c = CaptureConfirm()
_ = judge(&c, 0.95, 0)
_ = judge(&c, 0.10, 5)
expect(judge(&c, 0.95, 10).held == "held urgent", "urgent, clean, urgent is held again")

// A held urgent followed by one at review level reports at review.
c = CaptureConfirm()
_ = judge(&c, 0.95, 0)
let review = judge(&c, 0.70, 5)
expect(review.score == 0.70 && review.note == " review=confirmed", "urgent then review reports review (\(review))")

// A review-level run that rises to Urgent at the 5 s look reports at review now, held for Urgent;
// Urgent again 5 s later raises it; gone by then, the review report stands.
c = CaptureConfirm()
_ = judge(&c, 0.70, 0)
let rose = judge(&c, 0.95, 5)
expect(rose.score == 0.89 && rose.note == " review=confirmed" && rose.held == "held urgent" && rose.looks == 2,
       "review then urgent reports review, held for urgent (\(rose))")
expect(judge(&c, 0.95, 10).note == " urgent=confirmed", "urgent again 5 s later confirms urgent")
c = CaptureConfirm()
_ = judge(&c, 0.95, 0)
expect(judge(&c, 0.95, 4).score == 0, "two urgent 4 s apart: still held")

// The rules switch off.
c = CaptureConfirm()
let none = CaptureConfirm.Rules(urgent: false, review: false, next: false)
expect(judge(&c, 0.95, 0, rules: none).score == 0.95, "urgent rule off: a lone urgent reports")
expect(judge(&c, 0.70, 100, rules: none).score == 0.70, "review rule off: a lone review reports")

// A new share forgets what was held.
c = CaptureConfirm()
_ = judge(&c, 0.74, 0)
c.reset()
expect(judge(&c, 0.74, 5).held == "held review", "reset: nothing to pair with")

if failures == 0 {
    print("CaptureConfirm tests: all passed")
} else {
    print("CaptureConfirm tests: \(failures) failed")
    exit(1)
}
