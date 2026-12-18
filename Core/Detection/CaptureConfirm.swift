import Foundation

// Foundation only, so `scripts/linux-typecheck/check.sh` can run this file's tests on Linux
// (`scripts/linux-typecheck/tests/CaptureConfirm/main.swift`).

/// "A report needs two captures" on screen share (`ScreenCaptureManager.detect`), as Windows'
/// `core::confirm::Confirm`. Sunshine trains looking away, so a flagged capture is held until
/// another capture agrees:
///   - Urgent needs two: a capture at Urgent with no other capture at Urgent within the window
///     isn't reported (from 1.7.6 at any level).
///   - Review needs two: a capture at review level with no other flagged capture within the
///     window isn't reported. A held urgent capture followed by one at review level reports that
///     one, at review level.
///   - The next capture confirms (1.7.11, field testing): a scored capture under review level
///     drops what was held, so a flagged capture, a clean one and a flagged one aren't a pair.
///     Before, any two flagged captures within the window paired. The window still bounds the
///     pair when frames are skipped (an unchanged screen) or dropped (one in inference).
///   - The second look is at least `secondLookSeconds` (5 s) after the first (Dec 18, 2026, the
///     owner: a shirtless man on screen about 4 s was reported). A flagged capture sooner than that
///     neither confirms nor starts a new hold; a clean one still drops it.
///   - A run that rises to Urgent (Dec 18): a capture at Urgent that confirms a held review-level
///     run but has no Urgent capture of its own 5 s before reports at review level now, just under
///     Urgent, and stays held for Urgent; the next look at Urgent raises it (the episode upgrades).
struct CaptureConfirm {
    struct Rules: Equatable {
        /// `developerUrgentNeedsTwo` (tuning `urgentNeedsTwoCaptures`).
        var urgent = true
        /// `developerReviewNeedsTwo` (tuning `reviewNeedsTwoCaptures`).
        var review = true
        /// `developerNextCaptureConfirms` (tuning `nextCaptureConfirms`).
        var next = true
    }

    struct Judged: Equatable {
        /// What the capture reports: 0 when held.
        var score: Double
        /// For the `flagged` line: " urgent=confirmed", " review=confirmed" or empty.
        var note: String
        /// "held urgent" or "held review" when held (the caller logs it and looks again), else nil.
        var held: String?
        /// For the reports: 2 when another capture confirmed it, 1 when it stood alone, nil when
        /// nothing was flagged or the rule is off.
        var looks: Int?
    }

    /// How long after the first flagged capture of a run the confirming one must come: the time
    /// to look away (Dec 18, 2026; 4 s before). The owner looks again this long after a hold
    /// (`CaptureSampling.recheckAfterHoldSeconds`), as Windows' `confirm::RECHECK_MS` and Safari's
    /// `HOLD_MS`.
    static let secondLookSeconds: TimeInterval = 5
    /// Absorbs the gap between a frame's timestamp and the clock its recheck was timed on.
    static let secondLookSlack: TimeInterval = 0.25
    /// How far under Urgent a confirmed run reports while its Urgent is still held (`Thresholds.belowUrgent`).
    static let belowUrgent = 0.01

    private(set) var lastUrgent: Date?
    private(set) var lastFlagged: Date?
    /// The first capture of the current run at Urgent, and at review level or above.
    private(set) var urgentSince: Date?
    private(set) var flaggedSince: Date?

    /// A new share starts with nothing to pair with.
    mutating func reset() {
        lastUrgent = nil
        lastFlagged = nil
        urgentSince = nil
        flaggedSince = nil
    }

    /// The capture at `date` that scored `score`. `window`: `sampleIntervalSeconds * 2.5 + 1`.
    mutating func judge(
        _ score: Double, at date: Date, digest: Double, urgent: Double, rules: Rules, window: TimeInterval
    ) -> Judged {
        let recent = { (last: Date?) in last.map { date.timeIntervalSince($0) <= window } ?? false }
        // A run continues while each flagged capture is within the window of the one before; it is
        // confirmed once a capture comes `secondLookSeconds` after the run's first.
        let lookedAgain = { (since: Date?) in
            since.map { date.timeIntervalSince($0) >= Self.secondLookSeconds - Self.secondLookSlack } ?? false
        }
        var judged = Judged(score: score, note: "", held: nil, looks: nil)
        if rules.urgent, score >= urgent {
            if !recent(lastUrgent) {
                urgentSince = date
            }
            let confirmed = lookedAgain(urgentSince)
            lastUrgent = date
            judged.looks = confirmed ? 2 : 1
            if confirmed {
                judged.note = " urgent=confirmed"
            } else {
                judged.score = 0
                judged.held = "held urgent"
            }
        }
        if score >= digest {
            if !recent(lastFlagged) {
                flaggedSince = date
            }
            let flaggedBefore = lookedAgain(flaggedSince)
            lastFlagged = date
            if rules.review, score >= urgent, judged.held != nil, flaggedBefore {
                // Two looks agree it's at least concerning; the second Urgent look decides the rest.
                judged.score = urgent - Self.belowUrgent
                judged.note = " review=confirmed"
                judged.looks = 2
            } else if rules.review, score < urgent {
                if flaggedBefore {
                    judged.note = " review=confirmed"
                    judged.looks = 2
                } else {
                    judged.score = 0
                    judged.held = "held review"
                }
            }
        } else if rules.next {
            reset()
        }
        return judged
    }
}
