//! Backing off the closer look on moving content (video, games). A photo region at the same place on the same
//! output tick after tick, with content that keeps changing, is one "slot". Two kinds of slot wait between closer
//! looks instead of getting one every tick:
//! - **neutral** (waits 10, 20, 40, then 60 s): only the weak skin cue keeps sending it and Freepik keeps calling it
//!   neutral. A Marqo hit (the strong cue) never waits on a neutral slot and any non-neutral result resets it, so a
//!   scene turning explicit is still caught at once; only re-confirming the same benign video is skipped;
//! - **confirmed** (waits 60 s): its last look scored at or above the urgent threshold. Episodes emit nothing more
//!   for 120 s after a flag, so confirming it again changes nothing that's reported. Marqo still runs on it every
//!   tick, and the wait is under the episode window, so a continuing scene stays one episode.
//!
//! A slot also remembers when a closer look last overruled the soulair-vision add-on there: the add-on was flagging
//! and Freepik's neutral reached the cut-off (beta.11, Nov 27, iOS field testing). For `STAND_IN_MS` after it, whatever
//! the back-off says, that verdict stands in for the add-on's part of a region at the spot with no verdict of its own
//! (`stands_in`, `core::seen`): the add-on's cue doesn't queue another look, and a copy dropped from a full queue or a
//! cache hit at the spot (where the region is now) counts the add-on 0. A region scored that way is asked about once
//! when it's seen again where no stand-in is live (`core::seen::on_hit`). So a video whose add-on flag Freepik keeps overruling costs about two looks a minute
//! at that spot and isn't reported on the ticks in between. Scoring a stand-in never changes the back-off.

use super::vision::Rect;

/// First wait after a neutral or confirmed closer look, doubled after each one up to `BACKOFF_MAX_MS` (kept under
/// `episodes::WINDOW_MS`).
pub const BACKOFF_MIN_MS: i64 = 10_000;
pub const BACKOFF_MAX_MS: i64 = 60_000;
const _: () = assert!(BACKOFF_MAX_MS < super::episodes::WINDOW_MS, "a confirmed spot's wait must stay in its episode");
/// How long a spot's overruling verdict stands in for the add-on: fixed, from the look that overruled it. iOS carries
/// a stage 2 verdict as long (`Stage2Classifier.verdictCarrySeconds`).
pub const STAND_IN_MS: i64 = 30_000;
/// A combined score below this counts as "neutral": under every preset's digest threshold (High is 0.45).
pub const NEUTRAL_BELOW: f64 = 0.30;
/// Two rectangles are the same slot when their intersection covers at least this share (percent) of their union.
const SAME_SLOT_IOU_PCT: u64 = 50;
/// Slots not seen for this long are forgotten, and at most this many are kept.
const SLOT_TTL_MS: i64 = 2 * 60_000;
const MAX_SLOTS: usize = 16;

struct Slot {
    output: usize,
    rect: Rect,
    /// When a closer look was last queued for it, and whether that look is still owed.
    queued_at: i64,
    pending: bool,
    /// How long closer looks wait after the last one; 0 after a result that was neither neutral nor confirmed.
    backoff_ms: i64,
    /// The last look scored at or above the urgent threshold, so even the strong cue waits.
    confirmed: bool,
    /// When a closer look last overruled the add-on here; `None` once a look where it flagged didn't.
    overruled_at: Option<i64>,
    seen_at: i64,
}

#[derive(Default)]
pub struct Slots {
    slots: Vec<Slot>,
}

/// Intersection over union, in percent.
fn iou_pct(a: Rect, b: Rect) -> u64 {
    let (ax1, ay1) = (a.0 as u64 + a.2 as u64, a.1 as u64 + a.3 as u64);
    let (bx1, by1) = (b.0 as u64 + b.2 as u64, b.1 as u64 + b.3 as u64);
    let iw = ax1.min(bx1).saturating_sub((a.0 as u64).max(b.0 as u64));
    let ih = ay1.min(by1).saturating_sub((a.1 as u64).max(b.1 as u64));
    let inter = iw * ih;
    let union = a.2 as u64 * a.3 as u64 + b.2 as u64 * b.3 as u64 - inter;
    (inter * 100).checked_div(union).unwrap_or(0)
}

impl Slots {
    /// The slot `rect` belongs to, created if new; `rect` becomes its current box.
    fn slot(&mut self, output: usize, rect: Rect, now: i64) -> &mut Slot {
        let i = match self.slots.iter().position(|s| s.output == output && iou_pct(s.rect, rect) >= SAME_SLOT_IOU_PCT) {
            Some(i) => i,
            None => {
                if self.slots.len() == MAX_SLOTS {
                    self.slots.remove(0);
                }
                self.slots.push(Slot {
                    output,
                    rect,
                    queued_at: 0,
                    pending: false,
                    backoff_ms: 0,
                    confirmed: false,
                    overruled_at: None,
                    seen_at: now,
                });
                self.slots.len() - 1
            }
        };
        let s = &mut self.slots[i];
        s.rect = rect;
        s.seen_at = now;
        s
    }

    /// Whether a closer look at `rect` should run now. `strong` (Marqo asked for it) waits only on a confirmed slot:
    /// a scene turning explicit must not wait on a look still owed to a benign frame of it, or on a backoff. The skin
    /// cue alone waits while a look is owed and for the slot's backoff.
    pub fn allow(&mut self, output: usize, rect: Rect, strong: bool, now: i64) -> bool {
        let s = self.slot(output, rect, now);
        if strong && !s.confirmed {
            return true;
        }
        !s.pending && now - s.queued_at >= s.backoff_ms
    }

    /// A closer look at `rect` was queued (for either cue).
    pub fn queued(&mut self, output: usize, rect: Rect, now: i64) {
        let s = self.slot(output, rect, now);
        s.queued_at = now;
        s.pending = true;
    }

    /// A closer look at `rect` finished with `score` (or was skipped for budget, scored on Marqo alone). A neutral
    /// result lengthens the wait before the next look, one at or above `urgent` sets the longest wait, and anything
    /// in between (digest tier, which could still escalate) clears it.
    pub fn record(&mut self, output: usize, rect: Rect, score: f64, urgent: f64, now: i64) {
        let s = self.slot(output, rect, now);
        s.pending = false;
        s.confirmed = score >= urgent;
        s.backoff_ms = if s.confirmed {
            BACKOFF_MAX_MS
        } else if score < NEUTRAL_BELOW {
            (s.backoff_ms * 2).clamp(BACKOFF_MIN_MS, BACKOFF_MAX_MS)
        } else {
            0
        };
    }

    /// A closer look at `rect` ran. `flagging`: the add-on's part was above 0 on that look; `overruled`: Freepik's
    /// neutral reached the cut-off (`core::score::Cuts::overrules`). Flagging and overruled starts the spot's stand-in;
    /// flagging and not overruled ends it at once; with the add-on quiet the look says nothing about it, and the
    /// stand-in stays as it was. Only a look that ran calls this.
    pub fn verdict(&mut self, output: usize, rect: Rect, flagging: bool, overruled: bool, now: i64) {
        if flagging {
            self.slot(output, rect, now).overruled_at = overruled.then_some(now);
        }
    }

    /// Whether the spot's last overruling verdict is live: at most `STAND_IN_MS` old, whatever the back-off. Another
    /// spot's verdict never is. Doesn't create a slot.
    pub fn stands_in(&self, output: usize, rect: Rect, now: i64) -> bool {
        self.slots
            .iter()
            .find(|s| s.output == output && iou_pct(s.rect, rect) >= SAME_SLOT_IOU_PCT)
            .is_some_and(|s| s.overruled_at.is_some_and(|at| now - at <= STAND_IN_MS))
    }

    /// A look owed to `rect` was settled with the spot's stand-in: it's no longer owed, and the back-off and
    /// confirmation stay as the last look that ran left them.
    pub fn settled(&mut self, output: usize, rect: Rect, now: i64) {
        self.slot(output, rect, now).pending = false;
    }

    /// Drops slots not seen for `SLOT_TTL_MS`. Call once per tick.
    pub fn expire(&mut self, now: i64) {
        self.slots.retain(|s| now - s.seen_at <= SLOT_TTL_MS);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const R: Rect = (100, 100, 400, 300);
    const URGENT: f64 = 0.90;

    #[test]
    fn iou() {
        assert_eq!(iou_pct(R, R), 100);
        assert_eq!(iou_pct(R, (500, 100, 400, 300)), 0);
        // Shifted by one 8 px cell: still the same slot.
        assert!(iou_pct(R, (108, 100, 400, 300)) > 90);
        assert!(iou_pct(R, (300, 250, 400, 300)) < SAME_SLOT_IOU_PCT);
    }

    #[test]
    fn neutral_results_back_off_and_a_hit_resets() {
        let mut s = Slots::default();
        // First look at a new slot runs at once.
        assert!(s.allow(0, R, false, 0));
        s.queued(0, R, 0);
        s.record(0, R, 0.05, URGENT, 2_000);
        // Neutral: the next skin-only look waits 10 s from when the last was queued...
        assert!(!s.allow(0, R, false, 5_000));
        // ...but Marqo's cue doesn't wait on a neutral slot.
        assert!(s.allow(0, R, true, 5_000));
        assert!(s.allow(0, R, false, 10_000));
        s.queued(0, R, 10_000);
        s.record(0, R, 0.05, URGENT, 12_000);
        // ...then 20 s.
        assert!(!s.allow(0, R, false, 25_000));
        assert!(s.allow(0, R, false, 30_000));
        s.record(0, R, 0.05, URGENT, 32_000);
        s.record(0, R, 0.05, URGENT, 33_000);
        s.record(0, R, 0.05, URGENT, 34_000);
        assert_eq!(s.slots[0].backoff_ms, BACKOFF_MAX_MS);
        // A suggestive result clears the wait.
        s.record(0, R, 0.5, URGENT, 35_000);
        assert!(s.allow(0, R, false, 36_000));
    }

    #[test]
    fn a_confirmed_slot_waits_even_for_the_strong_cue() {
        let mut s = Slots::default();
        s.queued(0, R, 0);
        s.record(0, R, 0.94, URGENT, 2_000);
        assert!(!s.allow(0, R, true, 5_000));
        assert!(!s.allow(0, R, false, 5_000));
        assert!(!s.allow(0, R, true, 30_000));
        assert!(s.allow(0, R, true, BACKOFF_MAX_MS));
        s.queued(0, R, BACKOFF_MAX_MS);
        s.record(0, R, 0.94, URGENT, BACKOFF_MAX_MS + 2_000);
        assert!(!s.allow(0, R, true, BACKOFF_MAX_MS + 30_000));
        // Digest-tier (not urgent): no longer confirmed, strong cue runs at once again.
        s.record(0, R, 0.7, URGENT, BACKOFF_MAX_MS + 31_000);
        assert!(s.allow(0, R, true, BACKOFF_MAX_MS + 32_000));
    }

    #[test]
    fn an_owed_skin_only_look_is_not_queued_twice_but_never_blocks_marqo() {
        let mut s = Slots::default();
        assert!(s.allow(0, R, false, 0));
        s.queued(0, R, 0);
        // Budget-starved: no result yet, so the next ticks don't pile on more skin-only copies of the same slot...
        assert!(!s.allow(0, R, false, 5_000));
        assert!(!s.allow(0, R, false, 60_000));
        // ...but a frame Marqo flags goes ahead of the owed benign look (pending is sorted by Marqo score).
        assert!(s.allow(0, R, true, 5_000));
        s.record(0, R, 0.5, URGENT, 61_000);
        assert!(s.allow(0, R, false, 61_000));
    }

    /// The question that matters: a benign video for a long time, then one explicit minute.
    #[test]
    fn a_long_benign_video_turning_explicit_is_looked_at_on_its_first_marqo_hit() {
        let mut s = Slots::default();
        let mut t = 0;
        // Thirty minutes of skin-only looks, every one neutral: the wait sits at its cap.
        while t < 30 * 60_000 {
            if s.allow(0, R, false, t) {
                s.queued(0, R, t);
                s.record(0, R, 0.05, URGENT, t + 2_000);
            }
            t += 5_000;
        }
        assert_eq!(s.slots[0].backoff_ms, BACKOFF_MAX_MS);
        // The very next tick Marqo fires: no waiting, whatever the skin-only wait was.
        assert!(s.allow(0, R, true, t));
        s.queued(0, R, t);
        s.record(0, R, 0.94, URGENT, t + 2_000);
        // Confirmed now: the next ticks of the same scene don't re-run Freepik, which reports nothing new.
        assert!(!s.allow(0, R, true, t + 5_000));
        assert!(!s.allow(0, R, true, t + 55_000));
        assert!(s.allow(0, R, true, t + BACKOFF_MAX_MS));
    }

    #[test]
    fn a_strong_cue_look_still_counts_for_the_slot() {
        let mut s = Slots::default();
        // Queued because Marqo fired (no allow call), found neutral: skin-only looks then wait too.
        s.queued(0, R, 0);
        s.record(0, R, 0.1, URGENT, 2_000);
        assert!(!s.allow(0, (104, 100, 400, 300), false, 6_000));
        assert!(s.allow(0, R, false, 10_000));
    }

    #[test]
    fn an_overruling_verdict_stands_in_for_a_fixed_window() {
        let mut s = Slots::default();
        assert!(!s.stands_in(0, R, 0), "no verdict yet");
        s.queued(0, R, 0);
        s.record(0, R, 0.02, URGENT, 2_000);
        s.verdict(0, R, true, true, 2_000);
        assert!(s.stands_in(0, (104, 100, 400, 300), 2_000 + STAND_IN_MS));
        assert!(!s.stands_in(0, R, 2_001 + STAND_IN_MS));
        assert!(!s.stands_in(1, R, 3_000), "another monitor's spot");
        assert!(!s.stands_in(0, (900, 900, 50, 50), 3_000), "another spot");
        // The back-off growing doesn't stretch it.
        for t in [10_000, 20_000, 30_000] {
            s.record(0, R, 0.02, URGENT, t);
        }
        assert_eq!(s.slots[0].backoff_ms, BACKOFF_MAX_MS);
        assert!(!s.stands_in(0, R, 2_001 + STAND_IN_MS));
    }

    /// Review finding 3: only a look where the add-on flagged says anything about it.
    #[test]
    fn a_look_with_the_add_on_quiet_leaves_the_stand_in_alone() {
        let mut s = Slots::default();
        // A neutral product photo, the add-on quiet: no stand-in for whatever lands there next.
        s.verdict(0, R, false, true, 0);
        assert!(!s.stands_in(0, R, 1_000));
        // The add-on flagging and overruled: live. A quiet neutral look (Marqo's cue) leaves it as it was.
        s.verdict(0, R, true, true, 1_000);
        s.verdict(0, R, false, true, 5_000);
        assert!(s.stands_in(0, R, 1_000 + STAND_IN_MS));
        // The add-on flagging and not overruled (a real bikini photo): it ends at once.
        s.verdict(0, R, true, false, 6_000);
        assert!(!s.stands_in(0, R, 6_000));
    }

    /// Review finding 4: settling copies with the stand-in neither stretches the window nor moves the back-off.
    #[test]
    fn stand_in_settles_change_nothing_at_the_spot() {
        let mut s = Slots::default();
        s.queued(0, R, 0);
        s.record(0, R, 0.0, URGENT, 0);
        s.verdict(0, R, true, true, 0);
        let backoff = s.slots[0].backoff_ms;
        let mut t = 0;
        while s.stands_in(0, R, t + 5_000) {
            t += 5_000;
            s.queued(0, R, t);
            s.settled(0, R, t);
        }
        assert_eq!(t, STAND_IN_MS);
        assert_eq!((s.slots[0].backoff_ms, s.slots[0].confirmed, s.slots[0].pending), (backoff, false, false));
    }

    #[test]
    fn slots_are_per_output_and_expire() {
        let mut s = Slots::default();
        s.queued(0, R, 0);
        s.record(0, R, 0.0, URGENT, 0);
        assert!(s.allow(1, R, false, 1_000), "same rect on another monitor is another slot");
        assert!(!s.allow(0, R, false, 1_000));
        assert!(s.allow(0, (900, 900, 50, 50), false, 1_000), "elsewhere on the same monitor is another slot");
        s.expire(SLOT_TTL_MS + 2_000);
        assert!(s.slots.is_empty());
        assert!(s.allow(0, R, false, SLOT_TTL_MS + 3_000));
    }
}
