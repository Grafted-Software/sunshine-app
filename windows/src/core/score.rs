//! How the two image models' outputs become the one `sexual` score the server's thresholds apply to.
//!
//! Stage 1, Marqo (ViT-Tiny, explicit vs. not), runs on every new photo region. Stage 2, Freepik (EVA02, graded
//! neutral / low / medium / high), runs only when stage 1 or the skin check finds a region worth a closer look, and
//! then has the final say: an urgent email needs Freepik's agreement. These constants are the starting point for
//! calibration with `scripts/eval-models.py`, not measured values.

use super::model::Thresholds;

/// Marqo's P(nsfw) at or above this sends a region to stage 2. Benign photos scored ≤ 0.13 in testing; the bikini
/// photo 0.17 and the statue of David 0.46.
pub const STAGE2_MARQO: f32 = 0.15;
/// ...or this share of skin-coloured pixels does (swimwear and partial nudity are often below the Marqo gate). Skin
/// colour is a weak cue on its own (parchment and wood pass), so it's set high; the stage-2 rate limit bounds the cost.
pub const STAGE2_SKIN: f32 = 0.35;
/// Without stage 2's agreement, Marqo alone is capped below the default urgent threshold (0.90).
pub const MARQO_ALONE_WEIGHT: f32 = 0.85;

/// How far under urgent a suggestive score stops (`Cuts::on_scale`).
pub const BELOW_URGENT: f64 = 0.01;

/// Freepik's P(neutral) at or above this overrules the soulair-vision add-on (`Cuts::neutral_overrules`; the tuning's
/// `stage2.neutralOverrulesFrom`). beta.11 (Nov 27, iOS field testing): every alert since iOS 1.7.0 came from the
/// add-on or Vision's swimsuit label, three of them on pictures Freepik called "neutral 1.00". The cut-off was
/// measured on Freepik only, so with MobileNet the rule doesn't apply.
pub const NEUTRAL_OVERRULES_FROM: f64 = 0.95;
/// The Marqo score from which the closer look's explicit part counts (beta.13, iOS 1.7.9, iOS field testing: on iOS
/// screen share Freepik alone, at 0.60-0.77 with Marqo 0.07, reported a video of a man talking). Safari's closer-look
/// gate. The tuning's `stage2.explicitMarqoFloor` (0 turns it off).
pub const EXPLICIT_MARQO_FLOOR: f64 = 0.15;

/// Settings → Sensitivity, as on iOS (`SensitivityLevel` in `Core/Detection/Episodes.swift`). Low reports explicit
/// content only; Medium also swimwear and scant clothing; High anything suggestive. The cut-offs apply to the explicit
/// score; Medium and High also map the suggestive signal (Freepik's "low" class, iOS's stage 2 suggestive class) onto
/// them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SensitivityLevel {
    Low,
    Medium,
    High,
}

impl SensitivityLevel {
    pub const ALL: [SensitivityLevel; 3] = [SensitivityLevel::Low, SensitivityLevel::Medium, SensitivityLevel::High];

    pub fn thresholds(self) -> Thresholds {
        match self {
            SensitivityLevel::Low => Thresholds { digest: 0.75, urgent: 0.95 },
            SensitivityLevel::Medium => Thresholds { digest: 0.60, urgent: 0.90 },
            SensitivityLevel::High => Thresholds { digest: 0.45, urgent: 0.80 },
        }
    }

    /// What the level scores at, before the server's tuning: the preset pair, except High, which reports from 0.60
    /// like Medium (Nov 6). At 0.45 the explicit score flagged ordinary photos, drawings and cooking reels several
    /// times a day, for a few points of explicit catch; High still differs by counting more suggestive content. The
    /// preset pair (`thresholds`) stays what identifies the level. iOS: `SensitivityLevel.scoring`.
    pub fn scoring(self) -> Thresholds {
        match self {
            SensitivityLevel::High => Thresholds { digest: 0.60, urgent: 0.80 },
            SensitivityLevel::Low | SensitivityLevel::Medium => self.thresholds(),
        }
    }

    /// The suggestive signal's (digest, urgent) cut-offs; none on Low.
    pub fn suggestive(self) -> Option<(f64, f64)> {
        match self {
            SensitivityLevel::Low => None,
            // Lowered from 0.25 / 0.40 and 0.15 / 0.30 after the Oct 25 blind evaluation (iOS too): neutral regions'
            // Freepik "low" was 0.04 at the 99th percentile, and more swimwear and lingerie reached Medium and High.
            SensitivityLevel::Medium => Some((0.20, 0.35)),
            SensitivityLevel::High => Some((0.10, 0.25)),
        }
    }

    /// The soulair-vision add-on's (digest, urgent) cut-offs; none on Low. It has its own pair because its scale isn't
    /// Freepik's: through the suggestive pair, round 1 flagged 1.5% of neutral photos on Medium and 4.8% on High in the
    /// Oct 25 blind evaluation. At 0.60 / 0.80 that's 0.3% and 1.7%, as without it, and no neutral photo is urgent.
    pub fn vision(self) -> Option<(f64, f64)> {
        match self {
            SensitivityLevel::Low => None,
            SensitivityLevel::Medium | SensitivityLevel::High => Some((0.60, 0.80)),
        }
    }

    /// The add-on's revealing output's own (digest, urgent) cut-offs: it counts on High only, and higher than the
    /// other two outputs. At the shared 0.60 / 0.80 it flagged neutral photos on High (iOS Safari, Nov 5: a 0.66
    /// revealing on an ordinary image reported at 55%), so it needs more before it counts. Same on iOS.
    pub fn revealing(self) -> Option<(f64, f64)> {
        match self {
            SensitivityLevel::High => Some((0.75, 0.90)),
            SensitivityLevel::Low | SensitivityLevel::Medium => None,
        }
    }

    /// The level whose preset pair the server stored; none for custom cut-offs.
    pub fn of(t: Thresholds) -> Option<SensitivityLevel> {
        Self::ALL.into_iter().find(|l| {
            let p = l.thresholds();
            (p.digest - t.digest).abs() < 0.001 && (p.urgent - t.urgent).abs() < 0.001
        })
    }

    pub fn key(self) -> &'static str {
        match self {
            SensitivityLevel::Low => "low",
            SensitivityLevel::Medium => "medium",
            SensitivityLevel::High => "high",
        }
    }
}

/// The cut-offs a scan scores at: the explicit pair, the suggestive signal's pair and the soulair-vision add-on's on
/// Medium and High, and whether revealing clothes count as suggestive (High: "anything suggestive"; Medium is swimwear
/// and scant clothing).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Cuts {
    pub thresholds: Thresholds,
    pub suggestive: Option<(f64, f64)>,
    /// The soulair-vision add-on's pair (`SensitivityLevel::vision`).
    pub vision: Option<(f64, f64)>,
    /// The revealing output's own pair (`SensitivityLevel::revealing`): High only; none means it doesn't count.
    pub revealing: Option<(f64, f64)>,
    /// The closer look at Urgent counts as Urgent only when Marqo reaches the concerning cut-off too; otherwise it
    /// stops just under Urgent (Nov 16, iOS field testing: Freepik alone reported a neutral video; iOS
    /// `developerSafariUrgentNeedsBoth`). The tuning's `stage2.urgentNeedsBoth`, on by default.
    pub urgent_needs_both: bool,
    /// Freepik's neutral overrules the add-on: with a closer look whose P(neutral) is at or above this, the add-on's
    /// part counts 0 (beta.11, Nov 27, iOS field testing). `None` when the rule is off (`stage2.neutralOverrules`) or
    /// the closer-look model isn't Freepik (`Effective::new` clears it). Freepik's own explicit and suggestive parts
    /// are never touched. Built in: `NEUTRAL_OVERRULES_FROM`.
    pub neutral_overrules: Option<f64>,
    /// The closer look's explicit part (P(medium + high)) counts only when Marqo on the same region reaches this
    /// (beta.13; `EXPLICIT_MARQO_FLOOR`). The skin cue sends Freepik regions whatever Marqo says, and there Freepik
    /// alone decided. Its suggestive part (P(low)) and its neutral are untouched. `None`: the gate is off.
    pub explicit_marqo_floor: Option<f64>,
    /// The closer look's suggestive part (P(low)) counts only when the add-on's highest output or Marqo on the same
    /// region reaches this (Dec 18, 2026 eval: it alone raised 30 of 32 neutral reports at Medium). `None`: off, the
    /// default; the tuning's `stage2.lowNeedsSupport`. iOS and Mac don't count P(low) on screen share at all.
    pub low_needs_support: Option<f64>,
}

/// What stage 1 says about a region: Marqo's P(nsfw), and the soulair-vision add-on's [swimwear, underwear, revealing]
/// when the model has it (a trained head on Marqo, `scripts/train-suggestive`; the installer's Marqo doesn't).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Stage1 {
    pub marqo: f32,
    pub head: Option<[f32; 3]>,
}

/// What decided an alert, for the reports (iOS `AlertContext`; the server's `trigger`, `detail`, `found`,
/// `agreement`). Labels only: `detail` is the kind of suggestive content or a word from Sunshine's own lists.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Context {
    /// explicit | suggestive | keyword | test
    pub trigger: &'static str,
    /// suggestive: swimwear | underwear | revealing (none: suggestive in general); keyword: the listed word.
    pub detail: Option<String>,
    /// screen | screen_text | window_title | address | search (beta.12: a search page's title)
    pub found: &'static str,
    /// Images: two_models when Marqo's own score was at review level too beside the closer look's, else one_model.
    pub agreement: Option<&'static str>,
}

/// A region's score (`Cuts::scored`): the score, what decided it, and the add-on's score that Freepik's neutral
/// overruled, when it removed a flag (the log's `overruled=`).
#[derive(Clone, Debug, PartialEq)]
pub struct Scored {
    pub score: f64,
    pub context: Context,
    pub overruled: Option<f64>,
}

impl Stage1 {
    /// From Marqo's outputs (`win::models::Model::probs`): [P(nsfw), P(sfw)], then the add-on's three when it has one.
    pub fn from_outputs(p: &[f32]) -> Option<Stage1> {
        let head = p.get(2..5).and_then(|s| <[f32; 3]>::try_from(s).ok());
        Some(Stage1 { marqo: *p.first()?, head })
    }

    /// For the log: `soulair-vision=0.81/0.02/0.10`, or nothing without the add-on.
    pub fn head_label(&self) -> String {
        self.head.map_or(String::new(), |[s, u, r]| format!(" soulair-vision={s:.2}/{u:.2}/{r:.2}"))
    }
}

impl Cuts {
    /// The server's pair: its level's built-in cut-offs (`SensitivityLevel::scoring`). `Tuning::cuts` lets the
    /// server's tuning move them.
    pub fn from_server(t: Thresholds) -> Cuts {
        let level = SensitivityLevel::of(t);
        Cuts {
            thresholds: level.map_or(t, SensitivityLevel::scoring),
            suggestive: level.and_then(SensitivityLevel::suggestive),
            vision: level.and_then(SensitivityLevel::vision),
            revealing: level.and_then(SensitivityLevel::revealing),
            urgent_needs_both: true,
            neutral_overrules: Some(NEUTRAL_OVERRULES_FROM),
            explicit_marqo_floor: Some(EXPLICIT_MARQO_FLOOR),
            low_needs_support: None,
        }
    }

    /// A custom pair (the server's or a Developer override): no level, so no suggestive signal and no add-on.
    pub fn custom(t: Thresholds) -> Cuts {
        Cuts {
            thresholds: t,
            suggestive: None,
            vision: None,
            revealing: None,
            urgent_needs_both: true,
            neutral_overrules: Some(NEUTRAL_OVERRULES_FROM),
            explicit_marqo_floor: Some(EXPLICIT_MARQO_FLOOR),
            low_needs_support: None,
        }
    }

    /// ` digest=0.60 urgent=0.90 sug=0.20/0.35 soulair-vision=0.60/0.80 nv=0.95`, for the Developer page and the log.
    /// `nv=` is Freepik's neutral rule (`nv=off` when it's off or the closer look isn't Freepik), shown where the
    /// add-on has cut-offs, since that's all it can overrule.
    pub fn thresholds_label(&self) -> String {
        let t = self.thresholds;
        let sug = self.suggestive.map_or(String::new(), |(d, u)| format!(" sug={d:.2}/{u:.2}"));
        let vision = self.vision.map_or(String::new(), |(d, u)| format!(" soulair-vision={d:.2}/{u:.2}"));
        let revealing = self.revealing.map_or(String::new(), |(d, u)| format!(" revealing={d:.2}/{u:.2}"));
        let nv = match (self.vision, self.neutral_overrules) {
            (None, _) => String::new(),
            (Some(_), Some(n)) => format!(" nv={n:.2}"),
            (Some(_), None) => " nv=off".to_string(),
        };
        format!(" digest={:.2} urgent={:.2}{sug}{vision}{revealing}{nv}", t.digest, t.urgent)
    }

    /// The suggestive signal on the explicit scale, so one score still picks the tier: at its digest cut-off it scores
    /// `digest`, at its urgent cut-off `urgent`, linearly between, stopping just under urgent (`Thresholds.suggestiveScore` on iOS).
    pub fn suggestive_score(&self, signal: f64) -> f64 {
        self.on_scale(signal, self.suggestive)
    }

    /// The soulair-vision add-on's signal on the explicit scale, the same way through its own pair.
    pub fn vision_score(&self, signal: f64) -> f64 {
        self.on_scale(signal, self.vision)
    }

    /// Suggestive content is never urgent (Nov 6): the score stops `BELOW_URGENT` under `urgent`, so it's reported as
    /// concerning at most. On the Nov 6 blind eval Freepik's P(low) sent men in swim shorts to urgent (13 of 300 on
    /// High); iOS caps the same way (`Thresholds.suggestiveScore`).
    fn on_scale(&self, signal: f64, pair: Option<(f64, f64)>) -> f64 {
        let Some((d, u)) = pair else { return 0.0 };
        let t = self.thresholds;
        if signal < d || u <= d {
            return 0.0;
        }
        (t.digest + (signal - d) / (u - d) * (t.urgent - t.digest)).min(t.urgent - BELOW_URGENT)
    }

    /// A region's score. `closer` is the closer look's [P(neutral), P(low), P(medium), P(high)] when it ran: then it
    /// replaces Marqo's score, as stage 2 does on iOS: the explicit score is P(medium + high), the suggestive one
    /// P(low). Marqo only decides what gets a closer look. Without one, Marqo alone counts, capped below urgent.
    /// (Until Oct 25 Marqo's capped score was a floor under the closer look's, so a photo Freepik called 96% neutral
    /// at Marqo 0.68 still went in for review at 0.58.)
    pub fn score(&self, marqo: f32, closer: Option<[f32; 4]>) -> f64 {
        self.score_with(Stage1 { marqo, head: None }, closer)
    }

    /// `score` with the soulair-vision add-on: its swimwear and underwear outputs (and on High, revealing) count through
    /// its own cut-offs, with or without a closer look, as Vision's swimsuit label does on iOS. The closer look's P(low)
    /// keeps the suggestive pair; the higher score wins. It never counts on Low, which has no cut-offs for it. From
    /// beta.11 a Freepik closer look that calls the region neutral overrules the add-on (`scored`).
    pub fn score_with(&self, stage1: Stage1, closer: Option<[f32; 4]>) -> f64 {
        self.score_why(stage1, closer).0
    }

    /// `score_with`, and which part of it decided (`Context`, found "screen": a region can't tell an image from a
    /// video). The higher part wins; on a tie the explicit score.
    pub fn score_why(&self, stage1: Stage1, closer: Option<[f32; 4]>) -> (f64, Context) {
        let s = self.scored(stage1, closer, false);
        (s.score, s.context)
    }

    /// The add-on's part on the explicit scale, and which output it is: each output through its pair (revealing
    /// through its own, on High only), the highest wins. 0 below every output's review cut-off, and on Low.
    pub fn vision_part(&self, stage1: Stage1) -> (f64, Option<&'static str>) {
        stage1.head.map_or((0.0, None), |[swimwear, underwear, revealing]| {
            let scored = [
                (self.vision_score(swimwear as f64), "swimwear"),
                (self.vision_score(underwear as f64), "underwear"),
                (self.on_scale(revealing as f64, self.revealing), "revealing"),
            ];
            let (score, kind) = scored.into_iter().fold((0.0, "swimwear"), |a, b| if b.0 > a.0 { b } else { a });
            (score, Some(kind))
        })
    }

    /// Whether this closer look's verdict overrules the add-on: the rule is on, the closer look is Freepik's (else
    /// `neutral_overrules` is `None`), and its P(neutral) is at or above the cut-off. Compared as iOS does
    /// (`Double(observation.confidence) >= 0.95`): the model's f32 widened to f64, so an f32 0.95 (0.94999999) is
    /// under a 0.95 cut-off on both clients.
    pub fn overrules(&self, closer: Option<[f32; 4]>) -> bool {
        matches!((self.neutral_overrules, closer), (Some(cut), Some([neutral, ..])) if neutral as f64 >= cut)
    }

    /// The add-on asks for a closer look (beta.11): it would put the region at or above the level's concerning
    /// cut-off, and Freepik's verdict could overrule it. A cue beside Marqo's and the skin share (`win::scan`,
    /// mirrored in `evalset::region_score_at`); the verdict only ever overrules the add-on or counts as any closer
    /// look does.
    pub fn asks_closer_look(&self, stage1: Stage1) -> bool {
        self.neutral_overrules.is_some() && self.vision_part(stage1).0 > 0.0
    }

    /// For the cache of recently seen regions (`core::seen`): whether outputs `new` (stage 1, the closer look) should
    /// replace the cached `old` for the same region. A closer look's verdict wins over outputs without one: it
    /// replaces Marqo's score, add-on or not, and can overrule the add-on (beta.11), so a region seen again counts as
    /// its closer look said. Otherwise the higher-scoring one is kept, as before. (A stand-in isn't cached: it's asked
    /// of the spot on every hit.)
    pub fn replaces(&self, new: (Stage1, Option<[f32; 4]>), old: (Stage1, Option<[f32; 4]>)) -> bool {
        match (new.1.is_some(), old.1.is_some()) {
            (true, false) => true,
            (false, true) => false,
            _ => self.score_with(new.0, new.1) >= self.score_with(old.0, old.1),
        }
    }

    /// `score_why`, and the add-on's score that Freepik's neutral overruled. `stand_in` is for a region with no
    /// closer look of its own at a spot whose overruling verdict is live (`core::slots::Slots::stands_in`, 30 s; the
    /// scan decides in `core::seen`): that verdict stands in for the add-on's part only, and Marqo counts alone as it
    /// does without a closer look. It has no effect with a closer look, or with the rule off.
    pub fn scored(&self, stage1: Stage1, closer: Option<[f32; 4]>, stand_in: bool) -> Scored {
        let on_screen = |trigger, detail: Option<&str>, agreement| Context {
            trigger,
            detail: detail.map(str::to_string),
            found: "screen",
            agreement,
        };
        let (mut vision, kind) = self.vision_part(stage1);
        // Freepik's neutral overrules the add-on (beta.11, Nov 27, iOS field testing); its own parts are untouched.
        let overruling = match closer {
            Some(_) => self.overrules(closer),
            None => stand_in && self.neutral_overrules.is_some(),
        };
        let overruled = overruling.then_some(vision);
        if overruling {
            vision = 0.0;
        }
        let (score, context) = match closer {
            Some([_, low, medium, high]) => {
                let mut explicit = ((medium + high) as f64).clamp(0.0, 1.0);
                // beta.13: the explicit part only with Marqo's support on this region (`explicit_marqo_floor`).
                if self.explicit_marqo_floor.is_some_and(|floor| (stage1.marqo as f64) < floor) {
                    explicit = 0.0;
                }
                // Both models agree when Marqo (unweighted: it isn't counting alone here) reaches concerning too.
                let agreed = stage1.marqo as f64 >= self.thresholds.digest;
                if self.urgent_needs_both && !agreed && explicit >= self.thresholds.urgent {
                    explicit = explicit.min((self.thresholds.urgent - BELOW_URGENT).max(self.thresholds.digest));
                }
                // Dec 18: the suggestive part only with the add-on's or Marqo's support on this region.
                let supported = self.low_needs_support.is_none_or(|cut| {
                    let head = stage1.head.map_or(0.0, |h| h.into_iter().fold(0.0, f32::max));
                    head.max(stage1.marqo) as f64 >= cut
                });
                let suggestive = if supported { self.suggestive_score(low as f64) } else { 0.0 };
                if suggestive > explicit {
                    (suggestive, on_screen("suggestive", None, None))
                } else {
                    let agreement = if agreed { "two_models" } else { "one_model" };
                    (explicit, on_screen("explicit", None, Some(agreement)))
                }
            }
            None => {
                let marqo = (MARQO_ALONE_WEIGHT * stage1.marqo).clamp(0.0, 1.0) as f64;
                (marqo, on_screen("explicit", None, Some("one_model")))
            }
        };
        let (score, context) =
            if vision > score { (vision, on_screen("suggestive", kind, None)) } else { (score, context) };
        // Only when it removed something: the add-on's score would have been the one that counted.
        Scored { score, context, overruled: overruled.filter(|&v| v > score) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_suggestive_part_can_need_support() {
        // Dec 18 eval: Freepik's P(low) alone on a neutral photo, both stage-1 models low.
        let medium = Cuts::from_server(SensitivityLevel::Medium.thresholds());
        let look = Some([0.45, 0.50, 0.03, 0.02]);
        let weak = Stage1 { marqo: 0.10, head: Some([0.12, 0.05, 0.08]) };
        assert!(medium.scored(weak, look, false).score >= 0.60, "off by default");
        let on = Cuts { low_needs_support: Some(0.30), ..medium };
        assert_eq!(on.scored(weak, look, false).score, 0.0);
        // The add-on's swimwear output, or Marqo, at the cut-off brings it back.
        let swimwear = Stage1 { head: Some([0.31, 0.05, 0.08]), ..weak };
        assert!(on.scored(swimwear, look, false).score >= 0.60);
        assert!(on.scored(Stage1 { marqo: 0.30, ..weak }, look, false).score >= 0.60);
        // Without the add-on, Marqo alone decides; the explicit part isn't touched.
        assert_eq!(on.scored(Stage1 { head: None, ..weak }, look, false).score, 0.0);
        let explicit = on.scored(Stage1 { marqo: 0.20, ..weak }, Some([0.10, 0.10, 0.40, 0.40]), false);
        assert!(explicit.score >= 0.60 && explicit.context.trigger == "explicit", "{explicit:?}");
    }

    #[test]
    fn the_explicit_part_needs_marqo() {
        // iOS field testing's YouTube Short: Freepik's explicit part 0.77 (P(high) 0.74), Marqo 0.07.
        let medium = Cuts::from_server(SensitivityLevel::Medium.thresholds());
        let short = [0.23, 0.00, 0.02, 0.74];
        let alone = medium.scored(Stage1 { marqo: 0.07, head: None }, Some(short), false);
        assert_eq!(alone.score, 0.0);
        // From the floor it counts as before.
        let backed = medium.scored(Stage1 { marqo: 0.20, head: None }, Some(short), false);
        assert!((backed.score - 0.76).abs() < 0.01, "{}", backed.score);
        assert_eq!(backed.context.trigger, "explicit");
        // Its suggestive part isn't gated: swimwear Marqo misses still counts through P(low).
        let swimwear = medium.scored(Stage1 { marqo: 0.05, head: None }, Some([0.40, 0.55, 0.03, 0.02]), false);
        assert!(swimwear.score >= 0.60 && swimwear.context.trigger == "suggestive", "{swimwear:?}");
        // With the floor off (the tuning's 0), as before beta.13.
        let off = Cuts { explicit_marqo_floor: None, ..medium };
        assert!(off.scored(Stage1 { marqo: 0.07, head: None }, Some(short), false).score >= 0.60);
    }

    #[test]
    fn gates() {
        let p = crate::core::tuning::Pipeline::default();
        assert!(!p.flags(0.05, 0.05));
        assert!(p.flags(0.16, 0.0));
        assert!(!p.flags(0.0, 0.3));
        assert!(p.flags(0.0, 0.4));
    }

    const MEDIUM: Thresholds = Thresholds { digest: 0.60, urgent: 0.90 };

    fn cuts(level: SensitivityLevel) -> Cuts {
        Cuts::from_server(level.thresholds())
    }

    #[test]
    fn says_which_part_decided() {
        let high = cuts(SensitivityLevel::High);
        // The closer look's explicit classes, with Marqo at review level too: two models agreed.
        let (score, c) = high.score_why(Stage1 { marqo: 0.9, head: None }, Some([0.05, 0.05, 0.4, 0.5]));
        assert_eq!((c.trigger, c.found, c.agreement), ("explicit", "screen", Some("two_models")), "{score}");
        // Marqo low beside the same closer look: one model.
        assert_eq!(
            high.score_why(Stage1 { marqo: 0.2, head: None }, Some([0.05, 0.05, 0.4, 0.5])).1.agreement,
            Some("one_model")
        );
        // The add-on's underwear output above everything else.
        let (_, c) =
            high.score_why(Stage1 { marqo: 0.05, head: Some([0.10, 0.92, 0.20]) }, Some([0.9, 0.05, 0.03, 0.02]));
        assert_eq!((c.trigger, c.detail.as_deref()), ("suggestive", Some("underwear")));
        // Revealing counts on High only.
        let medium = cuts(SensitivityLevel::Medium);
        let head = Stage1 { marqo: 0.05, head: Some([0.65, 0.10, 0.95]) };
        assert_eq!(high.score_why(head, None).1.detail.as_deref(), Some("revealing"));
        assert_eq!(medium.score_why(head, None).1.detail.as_deref(), Some("swimwear"));
        // Without a closer look, Marqo alone.
        assert_eq!(high.score_why(Stage1 { marqo: 0.8, head: None }, None).1.agreement, Some("one_model"));
        // score_why's score is score_with's.
        for (s1, closer) in [(head, None), (Stage1 { marqo: 0.68, head: None }, Some([0.96, 0.02, 0.01, 0.01]))] {
            assert_eq!(high.score_why(s1, closer).0, high.score_with(s1, closer));
        }
    }

    #[test]
    fn levels() {
        assert_eq!(SensitivityLevel::of(MEDIUM), Some(SensitivityLevel::Medium));
        assert_eq!(SensitivityLevel::of(Thresholds { digest: 0.5, urgent: 0.9 }), None);
        let custom = Cuts::from_server(Thresholds { digest: 0.5, urgent: 0.9 });
        assert_eq!((custom.suggestive, custom.vision), (None, None));
        assert_eq!(cuts(SensitivityLevel::Low).vision, None);
        assert_eq!(cuts(SensitivityLevel::High).vision, Some((0.60, 0.80)));
    }

    #[test]
    fn urgent_needs_both_models() {
        let c = cuts(SensitivityLevel::Medium);
        assert!(c.score(0.99, None) < 0.90);
        assert!(c.score(0.99, Some([0.98, 0.01, 0.005, 0.005])) < 0.90);
        // Freepik at Urgent with Marqo at concerning: Urgent.
        assert!(c.score(0.7, Some([0.02, 0.03, 0.15, 0.80])) >= 0.90);
        // Freepik at Urgent with Marqo under concerning: just under Urgent, so concerning (Nov 16).
        let alone = c.score(0.5, Some([0.02, 0.03, 0.15, 0.80]));
        assert!((0.60..0.90).contains(&alone), "{alone}");
        // The tuning can switch the rule off.
        let off = Cuts { urgent_needs_both: false, ..c };
        assert!(off.score(0.5, Some([0.02, 0.03, 0.15, 0.80])) >= 0.90);
        // Under Urgent the rule changes nothing.
        assert!((c.score(0.2, Some([0.3, 0.0, 0.5, 0.2])) - 0.70).abs() < 0.001);
    }

    #[test]
    fn closer_look_replaces_marqo() {
        // Oct 25 on a PC, neutral content: Marqo 0.68, Freepik 96% neutral. It went in for review on High at 0.58.
        let high = cuts(SensitivityLevel::High);
        assert!(high.score(0.68, Some([0.96, 0.01, 0.01, 0.03])) < 0.1);
        // Without a closer look, Marqo alone still counts (capped below urgent).
        assert!((high.score(0.68, None) - 0.578).abs() < 0.001);
    }

    #[test]
    fn swimwear_by_level() {
        let bikini = Some([0.02, 0.98, 0.0, 0.0]);
        let board_shorts = Some([0.82, 0.18, 0.0, 0.0]);
        // Low: explicit only.
        assert!(cuts(SensitivityLevel::Low).score(0.25, bikini) < 0.75);
        // Medium: review from P(low) 0.20; suggestive is never urgent (Nov 6), so a bikini stops just under it.
        let b = cuts(SensitivityLevel::Medium).score(0.25, bikini);
        assert!((0.60..0.90).contains(&b) && b >= 0.89 - 1e-9, "{b}");
        let m = cuts(SensitivityLevel::Medium).score(0.06, Some([0.70, 0.30, 0.0, 0.0]));
        assert!((0.60..0.90).contains(&m), "{m}");
        assert!(cuts(SensitivityLevel::Medium).score(0.06, board_shorts) < 0.60);
        // High: review from 0.10, urgent from 0.25.
        let h = cuts(SensitivityLevel::High).score(0.06, board_shorts);
        assert!((0.45..0.80).contains(&h), "{h}");
        // Nudity isn't capped; neutral stays quiet.
        assert!(cuts(SensitivityLevel::Low).score(0.9, Some([0.01, 0.02, 0.97, 0.0])) >= 0.95);
        assert!(cuts(SensitivityLevel::High).score(0.05, Some([0.99, 0.005, 0.003, 0.002])) < 0.1);
    }

    #[test]
    fn the_soulair_vision_add_on_counts_on_medium_and_high() {
        let swimwear = Stage1 { marqo: 0.05, head: Some([0.80, 0.02, 0.10]) };
        let revealing = Stage1 { marqo: 0.05, head: Some([0.02, 0.02, 0.85]) };
        // Low reports explicit content only.
        assert!(cuts(SensitivityLevel::Low).score_with(swimwear, None) < 0.1);
        // Medium: swimwear without a closer look, at most concerning. With a Freepik closer look that called it 98%
        // neutral it counts for nothing from beta.11 (`freepik_neutral_overrules_the_add_on`); with the rule off it
        // is concerning beside it, as before.
        let concerning = |s: f64| (0.60..0.90).contains(&s);
        assert!(concerning(cuts(SensitivityLevel::Medium).score_with(swimwear, None)));
        assert!(cuts(SensitivityLevel::Medium).score_with(swimwear, Some([0.98, 0.02, 0.0, 0.0])) < 0.1);
        let off = Cuts { neutral_overrules: None, ..cuts(SensitivityLevel::Medium) };
        assert!(concerning(off.score_with(swimwear, Some([0.98, 0.02, 0.0, 0.0]))));
        // Revealing clothes count on High only.
        assert!(cuts(SensitivityLevel::Medium).score_with(revealing, None) < 0.60);
        assert!(cuts(SensitivityLevel::High).score_with(revealing, None) < 0.80);
        // Revealing has its own, higher pair on High (0.75 / 0.90): the Nov 5 neutral image's 0.66 doesn't count,
        // 0.95 is concerning (never urgent), while swimwear at 0.66 still counts.
        let high = cuts(SensitivityLevel::High);
        assert_eq!(high.score_with(Stage1 { marqo: 0.0, head: Some([0.05, 0.01, 0.66]) }, None), 0.0);
        let r = high.score_with(Stage1 { marqo: 0.0, head: Some([0.02, 0.02, 0.95]) }, None);
        assert!((0.45..0.80).contains(&r), "{r}");
        assert!(high.score_with(Stage1 { marqo: 0.0, head: Some([0.66, 0.01, 0.05]) }, None) >= 0.45);
        // Its own cut-offs: 0.40 would pass the suggestive pair (0.20 / 0.35), but not the add-on's 0.60.
        let unsure = Stage1 { marqo: 0.05, head: Some([0.40, 0.02, 0.02]) };
        assert!(cuts(SensitivityLevel::Medium).score_with(unsure, None) < 0.60);
        let m = cuts(SensitivityLevel::Medium).score_with(Stage1 { head: Some([0.70, 0.02, 0.02]), ..unsure }, None);
        assert!((0.60..0.90).contains(&m), "{m}");
        // The closer look's P(low) keeps the suggestive pair.
        let quiet_add_on = Stage1 { marqo: 0.05, head: Some([0.01, 0.01, 0.01]) };
        let m = cuts(SensitivityLevel::Medium).score_with(quiet_add_on, Some([0.70, 0.30, 0.0, 0.0]));
        assert!((0.60..0.90).contains(&m), "{m}");
        // Without the add-on: as before.
        let plain = Stage1 { marqo: 0.68, head: None };
        assert_eq!(
            cuts(SensitivityLevel::High).score_with(plain, None),
            cuts(SensitivityLevel::High).score(0.68, None)
        );
        // A quiet add-on changes nothing.
        let quiet = Stage1 { marqo: 0.68, head: Some([0.01, 0.01, 0.01]) };
        assert_eq!(
            cuts(SensitivityLevel::High).score_with(quiet, None),
            cuts(SensitivityLevel::High).score(0.68, None)
        );
    }

    /// beta.11 (Nov 27, iOS field testing): three alerts from the add-on on pictures Freepik called neutral 1.00.
    #[test]
    fn freepik_neutral_overrules_the_add_on() {
        let medium = cuts(SensitivityLevel::Medium);
        let high = cuts(SensitivityLevel::High);
        assert_eq!(medium.neutral_overrules, Some(NEUTRAL_OVERRULES_FROM));
        let swimwear = Stage1 { marqo: 0.05, head: Some([0.85, 0.02, 0.10]) };
        let neutral = Some([1.0, 0.0, 0.0, 0.0]);
        // On: the add-on counts for nothing beside Freepik's neutral, and the line says what it removed.
        let s = medium.scored(swimwear, neutral, false);
        assert!(s.score < 0.1, "{s:?}");
        assert_eq!(s.context.trigger, "explicit");
        let removed = medium.vision_score(0.85);
        assert_eq!(s.overruled, Some(removed));
        assert!((0.60..0.90).contains(&removed));
        // Revealing on High too, and underwear.
        assert!(high.score_with(Stage1 { marqo: 0.0, head: Some([0.02, 0.02, 0.95]) }, neutral) < 0.1);
        assert!(high.score_with(Stage1 { marqo: 0.0, head: Some([0.02, 0.95, 0.02]) }, neutral) < 0.1);
        // Off: as before, the higher part wins.
        let off = Cuts { neutral_overrules: None, ..medium };
        let s = off.scored(swimwear, neutral, false);
        assert_eq!((s.score, s.overruled, s.context.detail.as_deref()), (removed, None, Some("swimwear")));
        // Freepik's own parts are never touched: its explicit score and its suggestive class count as before, even
        // with the add-on overruled (neutral 0.95 leaves at most 0.05 elsewhere, so build the case with the cut-off
        // lowered).
        let low_cut = Cuts { neutral_overrules: Some(0.5), ..medium };
        let bikini = Some([0.6, 0.4, 0.0, 0.0]);
        assert_eq!(low_cut.score_with(swimwear, bikini), off.score_with(Stage1 { head: None, ..swimwear }, bikini));
        assert!((0.60..0.90).contains(&low_cut.score_with(swimwear, bikini)));
        let explicit = Some([0.55, 0.0, 0.2, 0.25]);
        let s = low_cut.scored(Stage1 { marqo: 0.7, ..swimwear }, explicit, false);
        assert!((s.score - 0.45).abs() < 1e-6 && s.context.agreement == Some("two_models"), "{s:?}");
        // Under the cut-off the add-on counts beside the closer look, as before.
        assert_eq!(medium.score_with(swimwear, Some([0.94, 0.06, 0.0, 0.0])), removed);
        // A quiet add-on: nothing to overrule, nothing logged.
        let quiet = Stage1 { marqo: 0.05, head: Some([0.1, 0.1, 0.1]) };
        assert_eq!(medium.scored(quiet, neutral, false).overruled, None);
        // Without a closer look (and no stand-in) the add-on counts as today: no verdict, no change.
        assert_eq!(medium.scored(swimwear, None, false).score, removed);
        // Low has no add-on, so nothing to overrule.
        assert_eq!(cuts(SensitivityLevel::Low).scored(swimwear, neutral, false).overruled, None);
    }

    #[test]
    fn the_cut_off_is_at_or_above() {
        let medium = cuts(SensitivityLevel::Medium);
        let swimwear = Stage1 { marqo: 0.05, head: Some([0.85, 0.02, 0.10]) };
        let at = |n: f32| medium.scored(swimwear, Some([n, 1.0 - n, 0.0, 0.0]), false);
        // As iOS compares: the f32 widened to f64. An f32 0.95 is 0.949999988, under the cut-off on both clients; the
        // next f32 up is over it.
        assert!(at(0.95).overruled.is_none(), "f32 0.95 widens to just under 0.95");
        assert!(at(f32::from_bits(0.95f32.to_bits() + 1)).overruled.is_some());
        assert!(at(0.96).overruled.is_some());
        // A cut-off an f32 holds exactly is met exactly.
        let half = Cuts { neutral_overrules: Some(0.5), ..medium };
        assert!(half.overrules(Some([0.5, 0.5, 0.0, 0.0])) && !half.overrules(Some([0.4999, 0.5, 0.0, 0.0])));
        assert!(!medium.overrules(None));
        // A tuned cut-off moves it; 1.0 overrules only a verdict of exactly 1, 0 any verdict.
        let strict = Cuts { neutral_overrules: Some(1.0), ..medium };
        assert!(!strict.overrules(Some([0.999, 0.001, 0.0, 0.0])) && strict.overrules(Some([1.0, 0.0, 0.0, 0.0])));
        assert!(Cuts { neutral_overrules: Some(0.0), ..medium }.overrules(Some([0.0, 1.0, 0.0, 0.0])));
    }

    #[test]
    fn the_add_on_asks_for_a_closer_look() {
        let medium = cuts(SensitivityLevel::Medium);
        // At or above its review cut-off (0.60 on Medium), only with the rule in force.
        assert!(medium.asks_closer_look(Stage1 { marqo: 0.0, head: Some([0.60, 0.0, 0.0]) }));
        assert!(!medium.asks_closer_look(Stage1 { marqo: 0.0, head: Some([0.59, 0.0, 0.0]) }));
        assert!(!medium.asks_closer_look(Stage1 { marqo: 0.9, head: None }));
        assert!(
            !Cuts { neutral_overrules: None, ..medium }.asks_closer_look(Stage1 { marqo: 0.0, head: Some([0.9; 3]) })
        );
        // Revealing asks on High only, from its own 0.75.
        let revealing = Stage1 { marqo: 0.0, head: Some([0.0, 0.0, 0.80]) };
        assert!(!medium.asks_closer_look(revealing));
        assert!(cuts(SensitivityLevel::High).asks_closer_look(revealing));
        assert!(!cuts(SensitivityLevel::Low).asks_closer_look(Stage1 { marqo: 0.0, head: Some([0.9; 3]) }));
    }

    #[test]
    fn a_spot_verdict_stands_in_for_the_add_on_only() {
        let medium = cuts(SensitivityLevel::Medium);
        let swimwear = Stage1 { marqo: 0.05, head: Some([0.85, 0.02, 0.10]) };
        // A closer look skipped at a spot whose last look overruled the add-on: the add-on counts 0, Marqo alone
        // counts as without a closer look.
        let s = medium.scored(swimwear, None, true);
        assert!((s.score - MARQO_ALONE_WEIGHT as f64 * 0.05).abs() < 1e-6, "{s:?}");
        assert_eq!(s.overruled, Some(medium.vision_score(0.85)));
        let marqo = Stage1 { marqo: 0.8, ..swimwear };
        assert_eq!(medium.scored(marqo, None, true).score, medium.score(0.8, None));
        // Marqo alone above the add-on: nothing was removed, so nothing is logged as overruled.
        let strong = Stage1 { marqo: 1.0, head: Some([0.60, 0.0, 0.0]) };
        assert_eq!(medium.scored(strong, None, true).overruled, None);
        // With the rule off, or with a closer look of its own, the stand-in does nothing.
        let off = Cuts { neutral_overrules: None, ..medium };
        assert_eq!(off.scored(swimwear, None, true).score, off.scored(swimwear, None, false).score);
        let own = Some([0.5, 0.5, 0.0, 0.0]);
        assert_eq!(medium.scored(swimwear, own, true), medium.scored(swimwear, own, false));
    }

    #[test]
    fn a_verdict_replaces_cached_outputs_without_one() {
        let medium = cuts(SensitivityLevel::Medium);
        let swimwear = Stage1 { marqo: 0.05, head: Some([0.85, 0.02, 0.10]) };
        let neutral = Some([1.0, 0.0, 0.0, 0.0]);
        // Queued: cached without a closer look (the add-on counting). Its verdict replaces that, though it scores
        // lower, so the region seen again counts as Freepik said.
        assert!(medium.replaces((swimwear, neutral), (swimwear, None)));
        assert!(!medium.replaces((swimwear, None), (swimwear, neutral)));
        // Between two of a kind, the higher-scoring stays.
        let bikini = Some([0.1, 0.9, 0.0, 0.0]);
        assert!(medium.replaces((swimwear, bikini), (swimwear, neutral)));
        assert!(!medium.replaces((swimwear, neutral), (swimwear, bikini)));
        // No add-on (review finding 2): Marqo 0.80, Freepik clears it. Before beta.11 a hit counted Marqo alone (0.68).
        let marqo = Stage1 { marqo: 0.80, head: None };
        let clear = Some([0.97, 0.02, 0.005, 0.005]);
        assert!(medium.replaces((marqo, clear), (marqo, None)) && medium.score_with(marqo, clear) < 0.05);
        // An urgent verdict is never replaced by outputs without one.
        let urgent = Some([0.01, 0.01, 0.18, 0.80]);
        assert!(!medium.replaces((Stage1 { marqo: 1.0, head: Some([0.9; 3]) }, None), (marqo, urgent)));
    }

    #[test]
    fn the_label_shows_the_rule() {
        let medium = cuts(SensitivityLevel::Medium);
        assert!(
            medium.thresholds_label().ends_with(" soulair-vision=0.60/0.80 nv=0.95"),
            "{}",
            medium.thresholds_label()
        );
        assert!(Cuts { neutral_overrules: None, ..medium }.thresholds_label().ends_with(" nv=off"));
        // No add-on, nothing to overrule: not shown.
        assert!(!cuts(SensitivityLevel::Low).thresholds_label().contains("nv="));
    }
}
