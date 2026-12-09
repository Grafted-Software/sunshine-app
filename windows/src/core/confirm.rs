//! "A report needs two captures", as on iOS (`ScreenCaptureManager.detect`). Sunshine trains people to look away: a
//! frame that's gone by the next capture shouldn't reach a report. And every false flag so far was one frame between
//! clean ones (a cooking video frame at review level on Oct 25, the next capture at 0.03).
//!   - Urgent needs two: a capture at Urgent with no other capture at Urgent within the window isn't reported. Until
//!     beta.11 it went in for review; since then something gone by the second look (four seconds from Dec 6, three before) stays off the report at any level.
//!   - Review needs two: a capture at review level with no other flagged capture within the window isn't reported.
//!   - Two flagged captures within the window report as scored: a held urgent capture followed by one at review level
//!     reports that one, at review level.
//!   - The next capture confirms (beta.14, iOS 1.7.11, field testing): a scan that looked and scored under review level
//!     drops what was held, so flagged, clean, flagged isn't a pair. Before, any two flagged captures within the window
//!     paired. A scan that didn't look (the capture lost, or a closer look still queued) leaves the hold as it is.
//!
//! A held capture asks the scan to look again in `RECHECK_MS`, so content still on screen four seconds later confirms
//! itself; a still image does at once, since the scan carries its score.

use super::model::Thresholds;

/// How soon the scan looks again after holding a capture: the time to look away, as Safari's second look (`HOLD_MS`;
/// Dec 6: 4 s, was 3). iOS screen share's next capture comes at its 2 s interval (ROADMAP parity gap).
pub const RECHECK_MS: i64 = 4_000;

/// The rules (server tuning `urgentNeedsTwoCaptures`, `reviewNeedsTwoCaptures`, `nextCaptureConfirms`; Developer
/// overrides). On by default.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rules {
    pub urgent: bool,
    pub review: bool,
    /// Only the next scan confirms a held one: a clean scan between drops the hold.
    pub next: bool,
}

impl Default for Rules {
    fn default() -> Rules {
        Rules { urgent: true, review: true, next: true }
    }
}

/// Within this long of the last flagged capture, a capture confirms it: about two scan intervals and a second, as on
/// iOS (`sampleIntervalSeconds * 2.5 + 1`). 13.5 s at the default 5 s.
pub fn window_ms(interval_ms: i64) -> i64 {
    interval_ms.max(0) * 5 / 2 + 1_000
}

/// What a capture reports: `score` (lowered when held), a note for the flag line, and whether to look again soon.
#[derive(Clone, Debug, PartialEq)]
pub struct Judged {
    pub score: f64,
    pub note: String,
    pub recheck: bool,
    /// For the reports: 2 when another capture confirmed it, 1 when it stood alone, none when the rule is off or
    /// nothing was flagged.
    pub looks: Option<u8>,
}

#[derive(Default)]
pub struct Confirm {
    last_urgent: Option<i64>,
    last_flagged: Option<i64>,
}

impl Confirm {
    /// The capture at `at_ms` that scored `score`. `looked`: the scan saw the screen and every closer look it asked
    /// for has answered, so a score under review level means the screen was clean.
    pub fn judge(
        &mut self,
        score: f64,
        at_ms: i64,
        looked: bool,
        t: Thresholds,
        rules: Rules,
        window_ms: i64,
    ) -> Judged {
        let recent = |last: Option<i64>| last.is_some_and(|l| at_ms - l <= window_ms);
        let as_scored = |note: &str| Judged {
            score,
            note: note.to_string(),
            recheck: false,
            looks: note.contains("confirmed").then_some(2),
        };
        if score >= t.urgent {
            let confirmed = recent(self.last_urgent);
            (self.last_urgent, self.last_flagged) = (Some(at_ms), Some(at_ms));
            if !rules.urgent {
                return as_scored("");
            }
            if confirmed {
                return as_scored(" urgent=confirmed");
            }
            return Judged { score: 0.0, note: format!(" urgent=held raw={score:.2}"), recheck: true, looks: Some(1) };
        }
        if score >= t.digest {
            let confirmed = recent(self.last_flagged);
            self.last_flagged = Some(at_ms);
            if !rules.review {
                return as_scored("");
            }
            if confirmed {
                return as_scored(" review=confirmed");
            }
            return Judged { score: 0.0, note: format!(" review=held raw={score:.2}"), recheck: true, looks: Some(1) };
        }
        if rules.next && looked {
            (self.last_urgent, self.last_flagged) = (None, None);
        }
        as_scored("")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HIGH: Thresholds = Thresholds { digest: 0.45, urgent: 0.80 };
    const W: i64 = 13_500;

    #[test]
    fn a_lone_review_capture_isnt_reported() {
        let mut c = Confirm::default();
        // Oct 25: one cooking-video frame at 0.45 on High, the next capture at 0.03.
        let held = c.judge(0.45, 0, true, HIGH, Rules::default(), W);
        assert_eq!((held.score, held.recheck), (0.0, true));
        assert_eq!(held.note, " review=held raw=0.45");
        assert_eq!(c.judge(0.03, 5_000, true, HIGH, Rules::default(), W).score, 0.03);
    }

    #[test]
    fn two_flagged_captures_report_as_scored() {
        let mut c = Confirm::default();
        c.judge(0.50, 0, true, HIGH, Rules::default(), W);
        let second = c.judge(0.55, 1_500, true, HIGH, Rules::default(), W);
        assert_eq!((second.score, second.note.as_str(), second.recheck), (0.55, " review=confirmed", false));
        // Too far apart: the second is held again.
        let mut c = Confirm::default();
        c.judge(0.50, 0, true, HIGH, Rules::default(), W);
        assert!(c.judge(0.50, W + 1, true, HIGH, Rules::default(), W).recheck);
    }

    #[test]
    fn a_lone_urgent_capture_isnt_reported() {
        let mut c = Confirm::default();
        let held = c.judge(0.95, 0, true, HIGH, Rules::default(), W);
        assert_eq!((held.score, held.recheck), (0.0, true));
        assert_eq!(held.note, " urgent=held raw=0.95");
        // Gone by the next look: nothing at all.
        assert_eq!(c.judge(0.03, 3_000, true, HIGH, Rules::default(), W).score, 0.03);
        let mut c = Confirm::default();
        let held = c.judge(0.95, 0, true, HIGH, Rules::default(), W);
        let confirmed = c.judge(0.92, 3_000, true, HIGH, Rules::default(), W);
        assert_eq!((confirmed.score, confirmed.note.as_str(), confirmed.looks), (0.92, " urgent=confirmed", Some(2)));
        assert_eq!(held.looks, Some(1));
        // A review-level capture confirms a held urgent one's review, not its urgency.
        let mut c = Confirm::default();
        c.judge(0.95, 0, true, HIGH, Rules::default(), W);
        let review = c.judge(0.50, 3_000, true, HIGH, Rules::default(), W);
        assert_eq!((review.score, review.note.as_str()), (0.50, " review=confirmed"));
    }

    #[test]
    fn the_rules_switch_off() {
        let off = Rules { urgent: false, review: false, next: true };
        let mut c = Confirm::default();
        assert_eq!(c.judge(0.95, 0, true, HIGH, off, W).score, 0.95);
        assert_eq!(c.judge(0.50, 100_000, true, HIGH, off, W).score, 0.50);
        // Review only: a lone urgent capture is reported urgent.
        let review_only = Rules { urgent: false, review: true, next: true };
        let mut c = Confirm::default();
        assert_eq!(c.judge(0.95, 0, true, HIGH, review_only, W).score, 0.95);
        assert_eq!(c.judge(0.50, 100_000, true, HIGH, review_only, W).score, 0.0);
    }

    #[test]
    fn the_window_follows_the_interval() {
        assert_eq!(window_ms(5_000), 13_500);
        assert_eq!(window_ms(2_000), 6_000);
    }

    #[test]
    fn only_the_next_capture_confirms() {
        const MEDIUM: Thresholds = Thresholds { digest: 0.60, urgent: 0.90 };
        let r = Rules::default();
        // field testing (Dec 3, a cartoon gun in a YouTube Short): 0.74, a clean 0.05, then 0.85 within the window.
        let mut c = Confirm::default();
        assert!(c.judge(0.74, 0, true, MEDIUM, r, W).recheck);
        assert_eq!(c.judge(0.05, 3_000, true, MEDIUM, r, W).score, 0.05);
        let again = c.judge(0.85, 6_000, true, MEDIUM, r, W);
        assert_eq!((again.score, again.recheck), (0.0, true), "flagged, clean, flagged is held again");
        // Urgent too.
        let mut c = Confirm::default();
        c.judge(0.95, 0, true, MEDIUM, r, W);
        c.judge(0.10, 3_000, true, MEDIUM, r, W);
        assert_eq!(c.judge(0.95, 6_000, true, MEDIUM, r, W).note, " urgent=held raw=0.95");
        // A scan that didn't look (lost, or Freepik's look still queued) leaves the hold.
        let mut c = Confirm::default();
        c.judge(0.74, 0, true, MEDIUM, r, W);
        c.judge(0.00, 3_000, false, MEDIUM, r, W);
        assert_eq!(c.judge(0.85, 6_000, true, MEDIUM, r, W).note, " review=confirmed");
        // With the rule off, as before beta.14: any two in the window pair.
        let mut c = Confirm::default();
        let off = Rules { next: false, ..r };
        c.judge(0.74, 0, true, MEDIUM, off, W);
        c.judge(0.05, 3_000, true, MEDIUM, off, W);
        assert_eq!(c.judge(0.85, 6_000, true, MEDIUM, off, W).note, " review=confirmed");
    }
}
