//! Recently seen photo regions, by dHash, and what one counts as without a closer look of its own (`win::scan`).
//! Scrolling past the same images again costs no model run: a region found here is scored from its remembered model
//! outputs at the cut-offs in force, so a sensitivity change applies to what's already on screen.
//!
//! beta.11 (Nov 27, iOS field testing): Freepik's neutral overrules the soulair-vision add-on (`Cuts::scored`). A region
//! with no verdict of its own counts the add-on 0 while its spot's overruling verdict is live (`Slots::stands_in`, a
//! fixed 30 s). That's asked of the spot the region is at when it's scored, never stored here, so nothing in this
//! cache outlives the window. A region whose add-on flag was stood in for, scored without a look of its own, is asked
//! about again when it's seen after the window (`on_hit`), once.

use super::dhash::{UNCHANGED_DISTANCE, distance};
use super::head::RUNGS;
use super::score::{Cuts, Scored, Stage1};
use super::slots::Slots;
use super::vision::Rect;

/// At most this many regions are remembered, each for this long after it was last seen.
pub const SEEN_CAPACITY: usize = 64;
pub const SEEN_TTL_MS: i64 = 10 * 60_000;

/// A region's model outputs. `final_` is false while its closer look is queued; until then it doesn't count.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Entry {
    pub hash: u64,
    pub at: i64,
    pub stage1: Stage1,
    /// The closer look's [neutral, low, medium, high], from whichever model ran.
    pub closer: Option<[f32; 4]>,
    /// The head's six probabilities for that look, when it ran (`core::head`).
    pub rungs: Option<[f32; RUNGS]>,
    pub final_: bool,
    /// It has had its one re-ask (`on_hit`): if that look was dropped too, it counts as without one.
    pub reasked: bool,
}

/// What a cache hit does (`on_hit`).
#[derive(Clone, Debug, PartialEq)]
pub enum Hit {
    /// Its closer look is still owed: it reports nothing yet.
    Wait,
    /// It counts as this.
    Count(Scored),
    /// Ask about it again: it goes through the fresh path, so a look is queued (`Seen::reask`).
    Reask,
    /// To be asked about again, but no fresh look can start this tick (`win::scan`'s per-tick limit): it reports
    /// nothing, and the scan reads the frame again so it's asked about on a later tick.
    Later,
}

/// What a cache hit on `e` does, at the spot it is at now. `live`: that spot's stand-in (`live`); `can_look`: a closer
/// look can be had (`Scanner::closer_available`). A final entry with no verdict whose add-on would flag it
/// (`Cuts::asks_closer_look`: the rule in force) and no live stand-in where it is now is asked about again, once:
/// it was scored without a look while a stand-in covered it (or its look was dropped), and nothing else would ever
/// ask Freepik about it. That's any final entry with no verdict whose add-on flags: one scored under a stand-in, a copy
/// dropped from a full queue, one settled for want of a model once the model is back, one whose copy couldn't be read.
/// `room`: a fresh look can start this tick; without it the re-ask waits (`Later`) rather than count the add-on.
/// Otherwise it counts as a region without a verdict there (`counts`), or as its verdict says.
pub fn on_hit(cuts: &Cuts, e: &Entry, live: bool, can_look: bool, room: bool) -> Hit {
    if !e.final_ {
        Hit::Wait
    } else if e.closer.is_none() && !e.reasked && !live && can_look && cuts.asks_closer_look(e.stage1) {
        if room { Hit::Reask } else { Hit::Later }
    } else {
        Hit::Count(counts(cuts, e.stage1, e.closer, live))
    }
}

/// Why a queued closer look didn't run (`win::scan::Scanner::settle`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Skip {
    /// The queue was full (the budget fell behind): the least suspicious copy goes.
    QueueFull,
    /// The model can't load or run, or the closer look was switched off: there's no verdict to trust, and the add-on
    /// counts as it did before beta.11.
    NoModel,
}

/// What a region without a verdict of its own counts as: Marqo alone, as without a closer look, and the add-on's part
/// 0 while its spot's overruling verdict is live (`live`: `Slots::stands_in`, with the closer look available). With a
/// verdict of its own, that verdict.
pub fn counts(cuts: &Cuts, stage1: Stage1, closer: Option<[f32; 4]>, live: bool) -> Scored {
    cuts.scored(stage1, closer, closer.is_none() && live)
}

/// What a queued copy that won't get its closer look counts as: a copy dropped from a full queue as any region
/// without a verdict (`counts`); one skipped for want of a model as it did before beta.11, whatever the spot says.
pub fn settled(cuts: &Cuts, stage1: Stage1, why: Skip, live: bool) -> Scored {
    counts(cuts, stage1, None, why == Skip::QueueFull && live)
}

/// Whether a region's spot stands in for its add-on now: the closer look is available (`available`: mode not off,
/// the model not failed) and the spot's last overruling verdict is live.
pub fn live(slots: &Slots, slot: (usize, Rect), available: bool, now: i64) -> bool {
    available && slots.stands_in(slot.0, slot.1, now)
}

#[derive(Default)]
pub struct Seen {
    entries: Vec<Entry>,
    /// The closer-look model whose verdicts are cached (`win::models::Kind::key`).
    model: Option<&'static str>,
}

impl Seen {
    /// The cached region matching `hash`, marked seen now.
    pub fn hit(&mut self, hash: u64, now: i64) -> Option<&mut Entry> {
        let e = self.entries.iter_mut().find(|e| distance(e.hash, hash) <= UNCHANGED_DISTANCE)?;
        e.at = now;
        Some(e)
    }

    /// `on_hit` said `Reask`, and the fresh path ran: the entry has had its re-ask, and while the look it queued is
    /// owed (`owed`) it's a placeholder that reports nothing, so it isn't queued again on every tick. Without a look
    /// queued (no copy could be read) it stays final.
    pub fn reask(&mut self, hash: u64, owed: bool) {
        if let Some(e) = self.entries.iter_mut().find(|e| distance(e.hash, hash) <= UNCHANGED_DISTANCE) {
            e.reasked = true;
            e.final_ &= !owed;
        }
    }

    /// Keeps a region's outputs. A final result always replaces a placeholder (a copy still queued), whatever the
    /// order the scan learns them in; a placeholder never replaces a final result. Between two of a kind,
    /// `Cuts::replaces` decides: a closer look's verdict over outputs without one, else the higher-scoring.
    pub fn remember(
        &mut self,
        cuts: &Cuts,
        hash: u64,
        stage1: Stage1,
        closer: Option<[f32; 4]>,
        final_: bool,
        now: i64,
    ) {
        let new = Entry { hash, at: now, stage1, closer, rungs: None, final_, reasked: false };
        match self.entries.iter_mut().find(|e| distance(e.hash, hash) <= UNCHANGED_DISTANCE) {
            Some(e) => {
                let replace = match (final_, e.final_) {
                    (true, false) => true,
                    (false, true) => false,
                    _ => cuts.replaces((stage1, closer), (e.stage1, e.closer)),
                };
                if replace {
                    *e = Entry { hash: e.hash, reasked: e.reasked, ..new };
                } else {
                    e.at = now;
                }
            }
            None => {
                if self.entries.len() == SEEN_CAPACITY {
                    self.entries.remove(0);
                }
                self.entries.push(new);
            }
        }
    }

    /// The head's view of the closer look just remembered for `hash`: kept with the entry when that look is the one it
    /// holds, so a region seen again gets the same verdict.
    pub fn remember_rungs(&mut self, hash: u64, closer: [f32; 4], rungs: [f32; RUNGS]) {
        if let Some(e) = self.entries.iter_mut().find(|e| distance(e.hash, hash) <= UNCHANGED_DISTANCE)
            && e.closer == Some(closer)
        {
            e.rungs = Some(rungs);
        }
    }

    /// Forgets everything: another head was installed, so the cached views are the old one's.
    pub fn clear(&mut self) {
        self.entries.clear();
    }

    /// Drops regions not seen for `SEEN_TTL_MS`. Call once per tick.
    pub fn expire(&mut self, now: i64) {
        self.entries.retain(|e| now - e.at <= SEEN_TTL_MS);
    }

    /// The closer-look model in force: a different one forgets everything, since what's cached was scored by the old
    /// one, whose "neutral" Freepik's rule may not trust (beta.11).
    pub fn set_model(&mut self, model: &'static str) {
        if self.model != Some(model) {
            self.entries.clear();
            self.model = Some(model);
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::score::SensitivityLevel;

    const R: Rect = (100, 100, 400, 300);
    const SLOT: (usize, Rect) = (0, R);
    const H: u64 = 0xdead_beef;

    fn medium() -> Cuts {
        Cuts::from_server(SensitivityLevel::Medium.thresholds())
    }

    fn swimwear() -> Stage1 {
        Stage1 { marqo: 0.02, head: Some([0.85, 0.02, 0.10]) }
    }

    /// One look at the spot where the add-on flagged and Freepik overruled it, at `t`.
    fn overruled_at(t: i64) -> Slots {
        let mut s = Slots::default();
        s.queued(0, R, t);
        s.record(0, R, 0.0, 0.90, t);
        s.verdict(0, R, true, true, t);
        s
    }

    /// What a cache hit does at `slot`, the way the scan asks (`on_hit`, closer look available).
    fn on(seen: &mut Seen, cuts: &Cuts, slots: &Slots, slot: (usize, Rect), now: i64) -> Hit {
        let e = *seen.hit(H, now).unwrap();
        on_hit(cuts, &e, live(slots, slot, true, now), true, true)
    }

    /// What a cache hit counts as at `SLOT`; panics on anything but a count.
    fn hit(seen: &mut Seen, cuts: &Cuts, slots: &Slots, now: i64) -> f64 {
        match on(seen, cuts, slots, SLOT, now) {
            Hit::Count(s) => s.score,
            other => panic!("{other:?}"),
        }
    }

    /// The scan's fresh path for a region at `slot` (Flags mode, closer look available): whether a look is queued,
    /// and what it counts as if not. `reasking` when `on_hit` said `Reask`.
    fn fresh(
        seen: &mut Seen,
        slots: &mut Slots,
        cuts: &Cuts,
        slot: (usize, Rect),
        s1: Stage1,
        reasking: bool,
        now: i64,
    ) -> (bool, f64) {
        let p = crate::core::tuning::Pipeline::default();
        let live = live(slots, slot, true, now);
        let alone = counts(cuts, s1, None, live);
        let kept = p.flag_cue(s1, 0.0, cuts, live, |strong| slots.allow(slot.0, slot.1, strong, now)).is_some();
        if reasking {
            seen.reask(H, kept);
        }
        seen.remember(cuts, H, s1, None, !kept, now);
        if kept {
            slots.queued(slot.0, slot.1, now);
        }
        (kept, alone.score)
    }

    /// Review finding 1: whichever order the placeholder and the settled copy arrive in, the cache ends final and
    /// a hit within the window counts as the stand-in, and after it as without one.
    #[test]
    fn a_settled_copy_replaces_its_placeholder_in_either_order() {
        let cuts = medium();
        let slots = overruled_at(0);
        let add_on = cuts.vision_score(0.85);
        // (A) the placeholder first (queued), then the copy settled from a full queue.
        let mut a = Seen::default();
        a.remember(&cuts, H, swimwear(), None, false, 1_000);
        a.remember(&cuts, H, swimwear(), None, true, 2_000);
        // (B) the copy settled inside the queueing, then a late placeholder: it must not undo the final result.
        let mut b = Seen::default();
        b.remember(&cuts, H, swimwear(), None, true, 1_000);
        b.remember(&cuts, H, swimwear(), None, false, 1_000);
        for seen in [&mut a, &mut b] {
            assert!(hit(seen, &cuts, &slots, 10_000) < 0.1, "within the window: the add-on counts 0");
            // After it: asked about again (second review, N1); had it been re-asked already, as without a look.
            assert_eq!(on(seen, &cuts, &slots, SLOT, 31_000), Hit::Reask);
            seen.reask(H, false);
            assert_eq!(hit(seen, &cuts, &slots, 31_000), add_on);
        }
    }

    #[test]
    fn a_no_model_skip_never_stands_in() {
        let cuts = medium();
        let add_on = cuts.vision_score(0.85);
        assert_eq!(settled(&cuts, swimwear(), Skip::NoModel, true).score, add_on);
        assert!(settled(&cuts, swimwear(), Skip::QueueFull, true).score < 0.1);
        assert_eq!(settled(&cuts, swimwear(), Skip::QueueFull, false).score, add_on);
        // With the closer look unavailable (model failed, mode off) no spot is live.
        let slots = overruled_at(0);
        assert!(live(&slots, SLOT, true, 5_000) && !live(&slots, SLOT, false, 5_000));
        // A verdict of its own wins over the spot's.
        let bikini = Some([0.1, 0.9, 0.0, 0.0]);
        assert_eq!(counts(&cuts, swimwear(), bikini, true), cuts.scored(swimwear(), bikini, false));
    }

    /// Review finding 2: the closer look's verdict replaces Marqo's score on a cache hit, add-on or not.
    #[test]
    fn a_verdict_is_kept_over_outputs_without_one() {
        let cuts = medium();
        let slots = Slots::default();
        let marqo = Stage1 { marqo: 0.80, head: None };
        let neutral = Some([0.97, 0.02, 0.005, 0.005]);
        let mut seen = Seen::default();
        seen.remember(&cuts, H, marqo, None, false, 0);
        seen.remember(&cuts, H, marqo, neutral, true, 1_000);
        assert!(hit(&mut seen, &cuts, &slots, 2_000) < 0.05, "Freepik's 0.01, not Marqo alone's 0.68");
        // An urgent verdict is never replaced by outputs without a verdict, even scoring the same or higher.
        let explicit = Stage1 { marqo: 0.95, head: None };
        let urgent = Some([0.01, 0.01, 0.18, 0.80]);
        let mut seen = Seen::default();
        seen.remember(&cuts, H, explicit, urgent, true, 0);
        seen.remember(&cuts, H, Stage1 { marqo: 1.0, head: Some([0.9; 3]) }, None, true, 1_000);
        assert!(hit(&mut seen, &cuts, &slots, 2_000) >= 0.90);
        assert_eq!(seen.hit(H, 2_000).unwrap().closer, urgent);
    }

    #[test]
    fn the_cache_forgets_on_a_model_change_and_expires() {
        let cuts = medium();
        let mut seen = Seen::default();
        seen.set_model("freepik");
        seen.remember(&cuts, H, swimwear(), Some([1.0, 0.0, 0.0, 0.0]), true, 0);
        seen.set_model("freepik");
        assert_eq!(seen.len(), 1);
        seen.set_model("mobilenet");
        assert_eq!(seen.len(), 0);
        seen.remember(&cuts, H, swimwear(), None, true, 0);
        seen.expire(SEEN_TTL_MS + 1);
        assert!(seen.hit(H, SEEN_TTL_MS + 1).is_none());
    }

    /// Second review, N1: a paused frame scored at once while a stand-in covered it is asked about after the window.
    #[test]
    fn a_frame_scored_under_a_stand_in_is_asked_about_after_the_window() {
        let cuts = medium();
        let mut slots = overruled_at(0);
        let mut seen = Seen::default();
        // t=5 s: the video pauses on a new frame. The stand-in is live: no look, the add-on counts 0, final.
        let (queued, score) = fresh(&mut seen, &mut slots, &cuts, SLOT, swimwear(), false, 5_000);
        assert!(!queued && score < 0.1);
        // Seen again within the window: still 0, no look.
        assert!(hit(&mut seen, &cuts, &slots, 20_000) < 0.1);
        // After it: asked about again. The fresh path queues a look (the add-on's cue), the entry waits for it.
        assert_eq!(on(&mut seen, &cuts, &slots, SLOT, 31_000), Hit::Reask);
        let (queued, _) = fresh(&mut seen, &mut slots, &cuts, SLOT, swimwear(), true, 31_000);
        assert!(queued);
        assert_eq!(on(&mut seen, &cuts, &slots, SLOT, 36_000), Hit::Wait, "not queued again on every tick");
        // The verdict decides: a real bikini photo is reported; a neutral one isn't.
        let mut bikini = Seen { entries: seen.entries.clone(), model: None };
        bikini.remember(&cuts, H, swimwear(), Some([0.1, 0.9, 0.0, 0.0]), true, 40_000);
        assert!(hit(&mut bikini, &cuts, &slots, 45_000) >= 0.60);
        seen.remember(&cuts, H, swimwear(), Some([1.0, 0.0, 0.0, 0.0]), true, 40_000);
        assert!(hit(&mut seen, &cuts, &slots, 45_000) < 0.1);
    }

    /// One re-ask per entry: if its look is dropped too, it counts as without one, so a full queue can't loop.
    #[test]
    fn an_entry_is_asked_about_again_once() {
        let cuts = medium();
        let slots = Slots::default();
        let mut seen = Seen::default();
        seen.remember(&cuts, H, swimwear(), None, true, 0);
        assert_eq!(on(&mut seen, &cuts, &slots, SLOT, 1_000), Hit::Reask);
        seen.reask(H, true);
        seen.remember(&cuts, H, swimwear(), None, false, 1_000);
        assert_eq!(on(&mut seen, &cuts, &slots, SLOT, 2_000), Hit::Wait);
        // Dropped from a full queue with no stand-in: final, and from now on it counts as today.
        assert_eq!(settled(&cuts, swimwear(), Skip::QueueFull, false).score, cuts.vision_score(0.85));
        seen.remember(&cuts, H, swimwear(), None, true, 3_000);
        assert_eq!(hit(&mut seen, &cuts, &slots, 4_000), cuts.vision_score(0.85));
        assert_eq!(hit(&mut seen, &cuts, &slots, 60_000), cuts.vision_score(0.85));
    }

    #[test]
    fn a_verdict_or_a_quiet_add_on_is_never_asked_about_again() {
        let cuts = medium();
        let slots = Slots::default();
        let mut seen = Seen::default();
        seen.remember(&cuts, H, swimwear(), Some([0.9, 0.1, 0.0, 0.0]), true, 0);
        assert!(matches!(on(&mut seen, &cuts, &slots, SLOT, 1_000), Hit::Count(_)));
        let mut quiet = Seen::default();
        quiet.remember(&cuts, H, Stage1 { marqo: 0.4, head: Some([0.1; 3]) }, None, true, 0);
        assert!(matches!(on(&mut quiet, &cuts, &slots, SLOT, 1_000), Hit::Count(_)));
        // Nor without a closer look to be had, or with the rule off.
        let mut flag = Seen::default();
        flag.remember(&cuts, H, swimwear(), None, true, 0);
        let e = *flag.hit(H, 1_000).unwrap();
        assert!(matches!(on_hit(&cuts, &e, false, false, true), Hit::Count(_)));
        assert!(matches!(on_hit(&Cuts { neutral_overrules: None, ..cuts }, &e, false, true, true), Hit::Count(_)));
    }

    /// Second review, N2: a hit asks the spot the region is at now, not where it was first seen.
    #[test]
    fn a_hit_asks_the_spot_the_region_is_at_now() {
        let cuts = medium();
        let mut slots = overruled_at(0);
        let mut seen = Seen::default();
        // A real bikini photo lands at S1 at 5 s, under S1's stand-in: no look, 0.
        let (queued, _) = fresh(&mut seen, &mut slots, &cuts, SLOT, swimwear(), false, 5_000);
        assert!(!queued);
        // Other photos keep being overruled at S1.
        for t in [25_000, 50_000, 75_000, 100_000] {
            slots.verdict(0, R, true, true, t);
        }
        // Seen again at 110 s elsewhere: S1's stand-in doesn't apply there, so it's asked about.
        let elsewhere = (0, (900, 600, 300, 200));
        assert_eq!(on(&mut seen, &cuts, &slots, elsewhere, 110_000), Hit::Reask);
        // Seen again at S1 itself: S1 is live, so it counts as any region there without a look would.
        assert!(matches!(on(&mut seen, &cuts, &slots, SLOT, 110_000), Hit::Count(s) if s.score < 0.1));
    }

    /// Second review, N4: the scan keeps the spot's back-off only when the add-on's part was actually stood in for
    /// (`overruled` set), not whenever a stand-in is live.
    #[test]
    fn a_settle_stands_in_only_when_it_removes_the_add_on() {
        let cuts = medium();
        assert!(settled(&cuts, swimwear(), Skip::QueueFull, true).overruled.is_some());
        let quiet = Stage1 { marqo: 0.5, head: Some([0.1; 3]) };
        assert_eq!(settled(&cuts, quiet, Skip::QueueFull, true).overruled, None);
        let marqo_above = Stage1 { marqo: 1.0, head: Some([0.60, 0.0, 0.0]) };
        assert_eq!(settled(&cuts, marqo_above, Skip::QueueFull, true).overruled, None);
    }

    /// Third review, R1: a re-ask the per-tick limit holds back reports nothing (not the add-on) until it's asked.
    #[test]
    fn a_re_ask_held_back_by_the_tick_limit_reports_nothing() {
        let cuts = medium();
        let mut seen = Seen::default();
        seen.remember(&cuts, H, swimwear(), None, true, 0);
        let e = *seen.hit(H, 1_000).unwrap();
        assert_eq!(on_hit(&cuts, &e, false, true, false), Hit::Later);
        // Still owed its re-ask on a later tick with room.
        assert_eq!(on_hit(&cuts, &e, false, true, true), Hit::Reask);
        // An entry that counts anyway (a verdict) isn't held back by the limit.
        seen.remember(&cuts, H, swimwear(), Some([0.1, 0.9, 0.0, 0.0]), true, 2_000);
        let e = *seen.hit(H, 3_000).unwrap();
        assert!(matches!(on_hit(&cuts, &e, false, true, false), Hit::Count(s) if s.score >= 0.60));
    }
}
