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

    private(set) var lastUrgent: Date?
    private(set) var lastFlagged: Date?

    /// A new share starts with nothing to pair with.
    mutating func reset() {
        lastUrgent = nil
        lastFlagged = nil
    }

    /// The capture at `date` that scored `score`. `window`: `sampleIntervalSeconds * 2.5 + 1`.
    mutating func judge(
        _ score: Double, at date: Date, digest: Double, urgent: Double, rules: Rules, window: TimeInterval
    ) -> Judged {
        let recent = { (last: Date?) in last.map { date.timeIntervalSince($0) <= window } ?? false }
        var judged = Judged(score: score, note: "", held: nil, looks: nil)
        if rules.urgent, score >= urgent {
            let confirmed = recent(lastUrgent)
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
            let flaggedBefore = recent(lastFlagged)
            lastFlagged = date
            if rules.review, score < urgent {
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
