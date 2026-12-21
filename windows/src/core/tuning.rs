//! The detection tuning the server sends this client (`GET /v1/config?client=windows`: the server's
//! `config/tuning-windows.json`, or the shared `tuning.json` without one), so it changes without a release. Each client
//! has its own file, so Windows is tuned separately from iOS; the fields share iOS's names and meaning
//! (`Core/Capture/RemoteTuning.swift`) where they apply here: each level's cut-offs, the keyword lists, the episode
//! window and the scan interval. Other fields are ignored. Every field is optional: what's missing or out of range keeps
//! the built-in default; a file that doesn't decode leaves the last good one in force, as on iOS.

use serde::{Deserialize, Serialize};

use super::confirm::Rules;
use super::episodes::WINDOW_MS;
use super::head;
use super::model::Thresholds;
use super::score::{
    self, Cuts, EXPLICIT_MARQO_FLOOR, NEUTRAL_OVERRULES_FROM, STAGE2_MARQO, STAGE2_SKIN, SensitivityLevel,
};
use super::state::Developer;
use super::text::KeywordLists;

pub const MAX_KEYWORDS: usize = 200;
/// The scan interval without tuning.
pub const SAMPLE_INTERVAL_MS: i64 = 5_000;

/// One level's cut-offs.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Level {
    pub digest: Option<f64>,
    pub urgent: Option<f64>,
    pub suggestive_digest: Option<f64>,
    pub suggestive_urgent: Option<f64>,
    /// The soulair-vision add-on's own pair (Windows only; iOS has no add-on).
    pub soulair_vision_digest: Option<f64>,
    pub soulair_vision_urgent: Option<f64>,
    /// The add-on's revealing output's own pair, High only (iOS reads it too).
    pub soulair_vision_revealing_digest: Option<f64>,
    pub soulair_vision_revealing_urgent: Option<f64>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq)]
pub struct Levels {
    pub low: Option<Level>,
    pub medium: Option<Level>,
    pub high: Option<Level>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct Keywords {
    pub explicit: Option<Vec<String>>,
    pub context: Option<Vec<String>>,
    /// beta.12 (iOS 1.7.7): a listed word in text counts only in the address, an explicit word in a search, or with
    /// an image's support. Default true; false counts an explicit word anywhere, as before (`KeywordLists`).
    #[serde(rename = "needSupport", skip_serializing_if = "Option::is_none", default)]
    pub need_support: Option<bool>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Tuning {
    /// Free text naming this revision, for the log and Diagnostics.
    pub version: Option<String>,
    /// 0 to 600: groups what partners are sent, not the warning on this PC.
    pub episode_window_seconds: Option<f64>,
    /// 2 to 30: time between scans (doubled with Battery Saver on).
    pub sample_interval_seconds: Option<f64>,
    pub levels: Option<Levels>,
    pub keywords: Option<Keywords>,
    /// Stage 1: whether the soulair-vision add-on counts (when Marqo has it).
    pub stage1: Option<Stage1>,
    /// The closer look: which model, when it runs, its budget (iOS shares `stage2.mode` and `stage2.model`).
    pub stage2: Option<Stage2>,
    pub ocr: Option<Ocr>,
    /// 0 (never) to 300: with no photo on screen, the foreground window is scored this often.
    pub window_check_seconds: Option<f64>,
    /// "A report needs two captures" (`core::confirm`), as on iOS: a lone urgent capture goes in for review; a lone
    /// review-level capture isn't reported. Both on by default.
    pub urgent_needs_two_captures: Option<bool>,
    pub review_needs_two_captures: Option<bool>,
    /// Only the next capture confirms a held one: a clean capture between drops the hold (beta.14, iOS 1.7.11). On by
    /// default.
    pub next_capture_confirms: Option<bool>,
    /// 0 to 120: Sunshine Shield doesn't go up again for this long after it was closed, and what's seen meanwhile is
    /// reported as usual (the owner, Dec 17). 5 by default.
    pub shield_window_minutes: Option<f64>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Stage1 {
    /// The soulair-vision add-on's outputs count (on by default). Off is the way back without a build if they misbehave.
    /// `suggestiveHead` was its name before the add-on had one.
    #[serde(rename = "soulairVision", alias = "suggestiveHead")]
    pub suggestive_head: Option<bool>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Stage2 {
    /// "off", "flags" or "always".
    pub mode: Option<String>,
    /// "freepik" or "mobilenet".
    pub model: Option<String>,
    /// 0.05 to 1: Marqo's score that sends a photo for a closer look.
    pub marqo_gate: Option<f64>,
    /// 0.05 to 1: the share of skin-coloured pixels that does.
    pub skin_gate: Option<f64>,
    /// 1 to 60 closer looks a minute.
    pub per_minute: Option<f64>,
    /// 10 to 600: the closer-look model stays loaded this long after its last use.
    pub keep_loaded_seconds: Option<f64>,
    /// A Marqo hit also waits out a spot's back-off (otherwise only the skin cue does).
    pub backoff_marqo_hits: Option<bool>,
    /// The closer look at Urgent needs Marqo at concerning, else just under Urgent (on by default, Nov 16; iOS reads
    /// `safari.urgentNeedsBoth`).
    pub urgent_needs_both: Option<bool>,
    /// Freepik's neutral overrules the soulair-vision add-on (on by default; beta.11, Nov 27, iOS field testing), from
    /// this P(neutral), 0 to 1 (0.95 by default). Freepik only. iOS reads the same names here for screen share, and
    /// `safari.neutralOverrules` / `safari.neutralOverrulesFrom` for Safari.
    pub neutral_overrules: Option<bool>,
    pub neutral_overrules_from: Option<f64>,
    /// The closer look's explicit part counts only from this Marqo score on the same region, 0 to 1 (0.15 by default;
    /// 0 turns it off). beta.13, iOS field testing; iOS reads the same field for screen share.
    pub explicit_marqo_floor: Option<f64>,
    /// The closer look's suggestive part (P(low)) counts only when the add-on's highest output or Marqo on the same
    /// region reaches this, 0 to 1 (off by default, and at 0; Dec 18, 2026 eval). Windows and Android: iOS and Mac
    /// don't count P(low) on screen share.
    pub low_needs_support: Option<f64>,
    /// The head's verdict drops flags (`core::head`; off by default, when it's only logged), and its cuts on Medium
    /// and High, 0 to 1, in place of the ones in the head's file. Clear the cuts when a new head is published: they
    /// belong to one head. iOS and Mac read the same names here for screen share, and in `safari` for Safari.
    pub head_veto: Option<bool>,
    pub head_medium: Option<f64>,
    pub head_high: Option<f64>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Ocr {
    /// 5 to 300: on-screen text is read at most this often.
    pub interval_seconds: Option<f64>,
    /// 0 to 120: a new window title brings the read forward, but no sooner than this after the last.
    pub after_title_seconds: Option<f64>,
}

fn range(v: Option<f64>, r: std::ops::RangeInclusive<f64>) -> Option<f64> {
    v.filter(|v| r.contains(v))
}

fn unit(v: Option<f64>) -> Option<f64> {
    v.filter(|v| (0.0..=1.0).contains(v))
}

fn level(l: Option<Level>) -> Option<Level> {
    let mut l = l?;
    l.digest = unit(l.digest);
    l.urgent = unit(l.urgent);
    if let (Some(d), Some(u)) = (l.digest, l.urgent)
        && d > u
    {
        (l.digest, l.urgent) = (None, None);
    }
    l.suggestive_digest = unit(l.suggestive_digest);
    l.suggestive_urgent = unit(l.suggestive_urgent);
    if let (Some(d), Some(u)) = (l.suggestive_digest, l.suggestive_urgent)
        && d >= u
    {
        (l.suggestive_digest, l.suggestive_urgent) = (None, None);
    }
    l.soulair_vision_digest = unit(l.soulair_vision_digest);
    l.soulair_vision_urgent = unit(l.soulair_vision_urgent);
    if let (Some(d), Some(u)) = (l.soulair_vision_digest, l.soulair_vision_urgent)
        && d >= u
    {
        (l.soulair_vision_digest, l.soulair_vision_urgent) = (None, None);
    }
    l.soulair_vision_revealing_digest = unit(l.soulair_vision_revealing_digest);
    l.soulair_vision_revealing_urgent = unit(l.soulair_vision_revealing_urgent);
    if let (Some(d), Some(u)) = (l.soulair_vision_revealing_digest, l.soulair_vision_revealing_urgent)
        && d >= u
    {
        (l.soulair_vision_revealing_digest, l.soulair_vision_revealing_urgent) = (None, None);
    }
    Some(l)
}

fn words(list: Option<Vec<String>>) -> Option<Vec<String>> {
    list.map(|w| {
        w.into_iter()
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty() && s.chars().count() <= 40 && !s.starts_with('#'))
            .take(MAX_KEYWORDS)
            .collect()
    })
}

impl Tuning {
    /// Decodes and validates a `GET /v1/config` body; `None` when it doesn't decode.
    pub fn parse(data: &[u8]) -> Option<Tuning> {
        serde_json::from_slice::<Tuning>(data).ok().map(Tuning::validated)
    }

    /// A copy with every unusable value dropped (`RemoteTuning.validated()`).
    pub fn validated(mut self) -> Tuning {
        self.version = self.version.map(|v| v.chars().take(80).collect());
        self.episode_window_seconds = self.episode_window_seconds.filter(|v| (0.0..=600.0).contains(v));
        self.shield_window_minutes = self.shield_window_minutes.filter(|v| (0.0..=120.0).contains(v));
        self.sample_interval_seconds = self.sample_interval_seconds.filter(|v| (2.0..=30.0).contains(v));
        self.levels = self.levels.map(|l| Levels { low: level(l.low), medium: level(l.medium), high: level(l.high) });
        self.keywords = self.keywords.map(|k| Keywords {
            explicit: words(k.explicit),
            context: words(k.context),
            need_support: k.need_support,
        });
        self.stage2 = self.stage2.map(|s| Stage2 {
            mode: s.mode.filter(|m| Stage2Mode::parse(m).is_some()),
            model: s.model.filter(|m| Stage2Model::parse(m).is_some()),
            marqo_gate: range(s.marqo_gate, 0.05..=1.0),
            skin_gate: range(s.skin_gate, 0.05..=1.0),
            per_minute: range(s.per_minute, 1.0..=60.0),
            keep_loaded_seconds: range(s.keep_loaded_seconds, 10.0..=600.0),
            backoff_marqo_hits: s.backoff_marqo_hits,
            urgent_needs_both: s.urgent_needs_both,
            neutral_overrules: s.neutral_overrules,
            neutral_overrules_from: unit(s.neutral_overrules_from),
            explicit_marqo_floor: unit(s.explicit_marqo_floor),
            low_needs_support: unit(s.low_needs_support),
            head_veto: s.head_veto,
            head_medium: unit(s.head_medium),
            head_high: unit(s.head_high),
        });
        self.ocr = self.ocr.map(|o| Ocr {
            interval_seconds: range(o.interval_seconds, 5.0..=300.0),
            after_title_seconds: range(o.after_title_seconds, 0.0..=120.0),
        });
        self.window_check_seconds = range(self.window_check_seconds, 0.0..=300.0);
        self
    }

    fn level(&self, l: SensitivityLevel) -> Option<Level> {
        let levels = self.levels?;
        match l {
            SensitivityLevel::Low => levels.low,
            SensitivityLevel::Medium => levels.medium,
            SensitivityLevel::High => levels.high,
        }
    }

    /// What the server's pair scores at (`CaptureDefaults.effectiveThresholds` and `suggestiveScore`): the user's
    /// level is the preset pair the server stores for them, and the tuning can move that level's cut-offs. A custom
    /// pair is used as is, with no suggestive signal and no soulair-vision add-on. Freepik's neutral rule comes from
    /// the tuning here; `Effective::new` applies the Developer overrides and clears it for another closer-look model.
    pub fn cuts(&self, server: Thresholds) -> Cuts {
        let urgent_needs_both = self.stage2.as_ref().and_then(|s| s.urgent_needs_both).unwrap_or(true);
        let neutral_overrules = self.neutral_overrules(None, None);
        let floor = self.stage2.as_ref().and_then(|s| s.explicit_marqo_floor).unwrap_or(EXPLICIT_MARQO_FLOOR);
        let explicit_marqo_floor = (floor > 0.0).then_some(floor);
        let low_needs_support = self.stage2.as_ref().and_then(|s| s.low_needs_support).filter(|&c| c > 0.0);
        let Some(l) = SensitivityLevel::of(server) else {
            return Cuts {
                urgent_needs_both,
                neutral_overrules,
                explicit_marqo_floor,
                low_needs_support,
                ..Cuts::custom(server)
            };
        };
        let tuned = self.level(l).unwrap_or_default();
        let thresholds = match (tuned.digest, tuned.urgent) {
            (Some(digest), Some(urgent)) => Thresholds { digest, urgent },
            _ => l.scoring(),
        };
        let suggestive = match (tuned.suggestive_digest, tuned.suggestive_urgent) {
            (Some(d), Some(u)) => Some((d, u)),
            _ => l.suggestive(),
        };
        // Only where the level has the add-on: Low reports explicit content only.
        let vision = l.vision().map(|built_in| match (tuned.soulair_vision_digest, tuned.soulair_vision_urgent) {
            (Some(d), Some(u)) => (d, u),
            _ => built_in,
        });
        // Only where the level counts revealing at all: High.
        let revealing = l.revealing().map(|built_in| {
            match (tuned.soulair_vision_revealing_digest, tuned.soulair_vision_revealing_urgent) {
                (Some(d), Some(u)) => (d, u),
                _ => built_in,
            }
        });
        Cuts {
            thresholds,
            suggestive,
            vision,
            revealing,
            urgent_needs_both,
            neutral_overrules,
            explicit_marqo_floor,
            low_needs_support,
        }
    }

    /// Freepik's neutral rule's cut-off, `None` when it's off: Developer's switch and cut-off (`on`, `from`) where
    /// set, else the tuning's `stage2.neutralOverrules` and `stage2.neutralOverrulesFrom`, else on at
    /// `NEUTRAL_OVERRULES_FROM`.
    fn neutral_overrules(&self, on: Option<bool>, from: Option<f64>) -> Option<f64> {
        let s = self.stage2.as_ref();
        let on = on.or(s.and_then(|s| s.neutral_overrules)).unwrap_or(true);
        on.then(|| from.or(s.and_then(|s| s.neutral_overrules_from)).unwrap_or(NEUTRAL_OVERRULES_FROM))
    }

    /// The server's lists where it sends them, else the bundled ones.
    pub fn keywords(&self) -> KeywordLists {
        let bundled = KeywordLists::bundled();
        let k = self.keywords.clone().unwrap_or_default();
        KeywordLists {
            explicit: k.explicit.unwrap_or(bundled.explicit),
            context: k.context.unwrap_or(bundled.context),
            explicit_alone: k.need_support == Some(false),
        }
    }

    /// Time between scans, 5 s by default.
    pub fn sample_interval_ms(&self) -> i64 {
        self.sample_interval_seconds.map_or(SAMPLE_INTERVAL_MS, |s| (s * 1000.0) as i64)
    }

    pub fn episode_window_ms(&self) -> i64 {
        self.episode_window_seconds.map_or(WINDOW_MS, |s| (s * 1000.0) as i64)
    }

    pub fn version_label(&self) -> &str {
        self.version.as_deref().unwrap_or("unnamed")
    }
}

/// When the closer look runs (`stage2.mode`, as on iOS).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stage2Mode {
    /// Marqo only; it can't reach urgent alone.
    Off,
    /// When Marqo or the skin check flags a photo, within the budget and each spot's back-off, or the soulair-vision
    /// add-on does (beta.11), within the budget only (`Pipeline::flag_cue`). Default.
    Flags,
    /// Every newly scored photo, within the budget.
    Always,
}

impl Stage2Mode {
    pub fn parse(s: &str) -> Option<Stage2Mode> {
        match s {
            "off" => Some(Stage2Mode::Off),
            "flags" => Some(Stage2Mode::Flags),
            "always" => Some(Stage2Mode::Always),
            _ => None,
        }
    }

    pub fn key(self) -> &'static str {
        match self {
            Stage2Mode::Off => "off",
            Stage2Mode::Flags => "flags",
            Stage2Mode::Always => "always",
        }
    }
}

/// The closer-look model (`stage2.model`, as on iOS).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stage2Model {
    /// Freepik's EVA02, 448 px, int8: neutral / low / medium / high, ~2 s a run on a laptop. Default.
    Freepik,
    /// GantMan's MobileNetV2, 224 px: ~10 ms a run; its "sexy" class is weak on swimwear.
    Mobilenet,
}

impl Stage2Model {
    pub fn parse(s: &str) -> Option<Stage2Model> {
        match s {
            "freepik" => Some(Stage2Model::Freepik),
            "mobilenet" => Some(Stage2Model::Mobilenet),
            _ => None,
        }
    }

    pub fn key(self) -> &'static str {
        match self {
            Stage2Model::Freepik => "freepik",
            Stage2Model::Mobilenet => "mobilenet",
        }
    }
}

/// How the scan spends its effort: the closer look's model, mode, gates and budget, and the OCR and window-check
/// timers. Built-in values are what the scanner always used.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Pipeline {
    pub mode: Stage2Mode,
    pub model: Stage2Model,
    pub marqo_gate: f32,
    pub skin_gate: f32,
    pub per_minute: usize,
    pub keep_loaded_ms: i64,
    pub backoff_marqo_hits: bool,
    pub ocr_interval_ms: i64,
    pub ocr_title_ms: i64,
    /// 0: never.
    pub window_check_ms: i64,
    /// The soulair-vision add-on counts, when Marqo has it.
    pub suggestive_head: bool,
    /// A `region` log line for every newly scored photo region (Developer only, never from the server's tuning).
    pub log_regions: bool,
    /// Which captures need a second one before they're reported (`core::confirm`).
    pub confirm: Rules,
}

impl Default for Pipeline {
    fn default() -> Pipeline {
        Pipeline {
            mode: Stage2Mode::Flags,
            model: Stage2Model::Freepik,
            marqo_gate: STAGE2_MARQO,
            skin_gate: STAGE2_SKIN,
            per_minute: 6,
            // Dec 7: 150 s, above the per-spot back-off's longest wait (60 s), so a backed-off spot's next look
            // doesn't pay a reload (ROADMAP's CPU plan; was 60 s).
            keep_loaded_ms: 150_000,
            backoff_marqo_hits: false,
            ocr_interval_ms: 30_000,
            ocr_title_ms: 10_000,
            window_check_ms: 30_000,
            suggestive_head: true,
            log_regions: false,
            confirm: Rules::default(),
        }
    }
}

/// What sends a region for a closer look in Flags mode (`Pipeline::flag_cue`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FlagCue {
    /// Marqo's score reached its gate.
    Marqo,
    /// The skin share did (and Marqo's didn't).
    Skin,
    /// Neither, or the spot's back-off held them back, but the soulair-vision add-on would report the region and
    /// Freepik's neutral could overrule it (beta.11).
    Vision,
}

impl Pipeline {
    /// Whether a photo with this Marqo score and skin share is worth a closer look in Flags mode.
    pub fn flags(&self, marqo: f32, skin: f32) -> bool {
        marqo >= self.marqo_gate || skin >= self.skin_gate
    }

    /// Which cue, if any, sends a region for a closer look in Flags mode, for the scan (`win::scan`) and the blind
    /// evaluation (`evalset::region_score_at`) alike. Marqo's gate or the skin share, when `allow` lets it: the
    /// spot's back-off (`core::slots::Slots::allow`, given whether the cue is the strong one that waits only on a
    /// confirmed spot). Else the add-on's own cue (beta.11, Nov 27, iOS field testing: `Cuts::asks_closer_look`),
    /// which the neutral back-off never holds back, since without a look its flag counts. While the spot's
    /// overruling verdict is live (`stand_in`: `core::seen::live`) the add-on's cue asks for nothing: the verdict
    /// already counts its part 0, so the budget is left for Marqo's cue. Marqo's and the skin cue are the same either
    /// way.
    pub fn flag_cue(
        &self,
        stage1: score::Stage1,
        skin: f32,
        cuts: &Cuts,
        stand_in: bool,
        allow: impl FnOnce(bool) -> bool,
    ) -> Option<FlagCue> {
        let strong = stage1.marqo >= self.marqo_gate;
        if self.flags(stage1.marqo, skin) && allow(strong && !self.backoff_marqo_hits) {
            Some(if strong { FlagCue::Marqo } else { FlagCue::Skin })
        } else if !stand_in && cuts.asks_closer_look(stage1) {
            Some(FlagCue::Vision)
        } else {
            None
        }
    }

    /// For the log and the Developer page.
    pub fn label(&self) -> String {
        format!(
            "s2={}:{} gate={:.2}/{:.2} budget={}/min keep={}s backoff-marqo={} ocr={}s/{}s window={}s soulair-vision={} log-regions={} confirm={}/{}{}",
            self.mode.key(),
            self.model.key(),
            self.marqo_gate,
            self.skin_gate,
            self.per_minute,
            self.keep_loaded_ms / 1000,
            self.backoff_marqo_hits as u8,
            self.ocr_interval_ms / 1000,
            self.ocr_title_ms / 1000,
            self.window_check_ms / 1000,
            self.suggestive_head as u8,
            self.log_regions as u8,
            self.confirm.urgent as u8,
            self.confirm.review as u8,
            if self.confirm.next { "" } else { " next=0" }
        )
    }
}

/// What the scanner runs with: Developer overrides, else the server's tuning, else the built-in defaults.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Effective {
    pub cuts: Cuts,
    pub window_ms: i64,
    /// Sunshine Shield's quiet time after it's closed (`shieldWindowMinutes`).
    pub shield_window_ms: i64,
    pub interval_ms: i64,
    pub pipeline: Pipeline,
    pub head: head::Settings,
}

impl Effective {
    pub fn new(tuning: Option<&Tuning>, server: Thresholds, developer: &Developer) -> Effective {
        // Borrowed: this runs every scan, and a tuning with long keyword lists is costly to clone.
        let none = Tuning::default();
        let t = tuning.unwrap_or(&none);
        let pipeline = pipeline(t, developer);
        // An override has no level, so no suggestive signal (`CaptureDefaults.suggestiveScore` on iOS).
        let mut cuts = developer.thresholds.map_or_else(|| t.cuts(server), Cuts::custom);
        // Freepik's neutral rule: Developer over the tuning, and only with Freepik as the closer-look model (its
        // cut-off was measured on Freepik; MobileNet's "neutral" is another scale).
        cuts.neutral_overrules = t
            .neutral_overrules(developer.neutral_overrules, developer.neutral_overrules_from)
            .filter(|_| pipeline.model == Stage2Model::Freepik);
        Effective {
            cuts,
            window_ms: developer.episode_window_seconds.map_or_else(|| t.episode_window_ms(), |s| (s * 1000.0) as i64),
            shield_window_ms: t.shield_window_minutes.map_or(super::shield::WINDOW_MS, |m| (m * 60_000.0) as i64),
            interval_ms: developer
                .sample_interval_seconds
                .map_or_else(|| t.sample_interval_ms(), |s| (s * 1000.0) as i64),
            pipeline,
            head: head_settings(t, server, developer),
        }
    }
}

/// The head's switch, and the cut for the level in force: the user's, unless Developer's cut-offs replace it.
fn head_settings(t: &Tuning, server: Thresholds, d: &Developer) -> head::Settings {
    let level = if d.thresholds.is_some() { None } else { SensitivityLevel::of(server) };
    let s = t.stage2.as_ref();
    head::Settings {
        veto: d.head_veto.or(s.and_then(|s| s.head_veto)).unwrap_or(false),
        level,
        cut: match level {
            Some(SensitivityLevel::Medium) => s.and_then(|s| s.head_medium),
            Some(SensitivityLevel::High) => s.and_then(|s| s.head_high),
            _ => None,
        },
    }
}

fn pipeline(t: &Tuning, d: &Developer) -> Pipeline {
    let base = Pipeline::default();
    let s = t.stage2.clone().unwrap_or_default();
    let o = t.ocr.unwrap_or_default();
    let ms = |v: f64| (v * 1000.0) as i64;
    Pipeline {
        mode: d.stage2_mode.as_deref().or(s.mode.as_deref()).and_then(Stage2Mode::parse).unwrap_or(base.mode),
        model: d.stage2_model.as_deref().or(s.model.as_deref()).and_then(Stage2Model::parse).unwrap_or(base.model),
        marqo_gate: d.marqo_gate.or(s.marqo_gate).map_or(base.marqo_gate, |v| v as f32),
        skin_gate: d.skin_gate.or(s.skin_gate).map_or(base.skin_gate, |v| v as f32),
        per_minute: d.stage2_per_minute.or(s.per_minute).map_or(base.per_minute, |v| v as usize),
        keep_loaded_ms: d.keep_loaded_seconds.or(s.keep_loaded_seconds).map_or(base.keep_loaded_ms, ms),
        backoff_marqo_hits: d.backoff_marqo_hits.or(s.backoff_marqo_hits).unwrap_or(base.backoff_marqo_hits),
        ocr_interval_ms: d.ocr_interval_seconds.or(o.interval_seconds).map_or(base.ocr_interval_ms, ms),
        ocr_title_ms: d.ocr_title_seconds.or(o.after_title_seconds).map_or(base.ocr_title_ms, ms),
        window_check_ms: d.window_check_seconds.or(t.window_check_seconds).map_or(base.window_check_ms, ms),
        suggestive_head: d.suggestive_head.or(t.stage1.and_then(|s| s.suggestive_head)).unwrap_or(base.suggestive_head),
        log_regions: d.log_regions.unwrap_or(base.log_regions),
        confirm: Rules {
            urgent: d.urgent_needs_two.or(t.urgent_needs_two_captures).unwrap_or(base.confirm.urgent),
            review: d.review_needs_two.or(t.review_needs_two_captures).unwrap_or(base.confirm.review),
            next: d.next_capture_confirms.or(t.next_capture_confirms).unwrap_or(base.confirm.next),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MEDIUM: Thresholds = Thresholds { digest: 0.60, urgent: 0.90 };

    #[test]
    fn defaults_without_tuning() {
        let t = Tuning::default();
        assert_eq!(
            t.cuts(MEDIUM),
            Cuts {
                thresholds: MEDIUM,
                suggestive: Some((0.20, 0.35)),
                vision: Some((0.60, 0.80)),
                revealing: None,
                urgent_needs_both: true,
                neutral_overrules: Some(0.95),
                explicit_marqo_floor: Some(0.15),
                low_needs_support: None,
            }
        );
        assert_eq!(t.episode_window_ms(), WINDOW_MS);
        assert_eq!(t.keywords(), KeywordLists::bundled());
    }

    #[test]
    fn parses_the_example_file() {
        let t = Tuning::parse(include_bytes!("../../tests/tuning-windows.example.json")).expect("decodes");
        assert_eq!(t.episode_window_ms(), 120_000);
        assert_eq!(t.sample_interval_ms(), 5_000);
        assert!(t.version_label().contains("windows"));
        // The example holds the built-in pipeline.
        assert_eq!(Effective::new(Some(&t), MEDIUM, &Developer::default()).pipeline, Pipeline::default());
        assert_eq!(t.cuts(MEDIUM).suggestive, Some((0.20, 0.35)));
        assert_eq!(t.cuts(MEDIUM).vision, Some((0.60, 0.80)));
        assert_eq!(t.cuts(SensitivityLevel::High.thresholds()).revealing, Some((0.75, 0.90)));
        // High reports from 0.60 (Nov 6); its stored pair is still 0.45 / 0.80.
        assert_eq!(t.cuts(SensitivityLevel::High.thresholds()).thresholds, Thresholds { digest: 0.60, urgent: 0.80 });
        assert_eq!(Tuning::default().cuts(SensitivityLevel::High.thresholds()).thresholds.digest, 0.60);
    }

    #[test]
    fn moves_a_level_and_drops_bad_values() {
        let json = br##"{"version":"x","episodeWindowSeconds":900,"sampleIntervalSeconds":1,"unknown":1,
            "levels":{"medium":{"digest":0.55,"urgent":0.85,"suggestiveDigest":0.5,"suggestiveUrgent":0.3}},
            "keywords":{"explicit":[" Porn* ","#c",""]}}"##;
        let t = Tuning::parse(json).unwrap();
        assert_eq!(t.episode_window_ms(), WINDOW_MS);
        assert_eq!(t.sample_interval_ms(), SAMPLE_INTERVAL_MS);
        assert_eq!(Tuning::parse(br#"{"sampleIntervalSeconds":3}"#).unwrap().sample_interval_ms(), 3_000);
        let c = t.cuts(MEDIUM);
        assert_eq!(c.thresholds, Thresholds { digest: 0.55, urgent: 0.85 });
        // Digest at or above urgent: both dropped, the level's built-in pair stays.
        assert_eq!(c.suggestive, Some((0.20, 0.35)));
        assert_eq!(t.keywords().explicit, vec!["porn*".to_string()]);
        assert_eq!(t.keywords().context, KeywordLists::bundled().context);
        // beta.13: the explicit floor from the tuning, 0 turning it off.
        assert_eq!(t.cuts(MEDIUM).explicit_marqo_floor, Some(0.15));
        let floor = Tuning::parse(br#"{"stage2":{"explicitMarqoFloor":0.25}}"#).unwrap();
        assert_eq!(floor.cuts(MEDIUM).explicit_marqo_floor, Some(0.25));
        let off = Tuning::parse(br#"{"stage2":{"explicitMarqoFloor":0}}"#).unwrap();
        assert_eq!(off.cuts(MEDIUM).explicit_marqo_floor, None);
        // Dec 18: Freepik's P(low) needs support only when the tuning asks for it.
        assert_eq!(t.cuts(MEDIUM).low_needs_support, None);
        let support = Tuning::parse(br#"{"stage2":{"lowNeedsSupport":0.3}}"#).unwrap();
        assert_eq!(support.cuts(MEDIUM).low_needs_support, Some(0.3));
        assert_eq!(Tuning::parse(br#"{"stage2":{"lowNeedsSupport":0}}"#).unwrap().cuts(MEDIUM).low_needs_support, None);
        // The support rule is on unless the tuning turns it off.
        assert!(!t.keywords().explicit_alone);
        let off = Tuning::parse(br#"{"keywords":{"needSupport":false}}"#).unwrap();
        assert!(off.keywords().explicit_alone);
        assert_eq!(off.keywords().explicit, KeywordLists::bundled().explicit);
        // A custom pair is used as is.
        let custom = Thresholds { digest: 0.5, urgent: 0.7 };
        assert_eq!(t.cuts(custom), Cuts::custom(custom));
        assert_eq!(t.cuts(custom).vision, None);
    }

    #[test]
    fn soulair_vision_cut_offs() {
        let json = br#"{"levels":{"medium":{"soulairVisionDigest":0.5,"soulairVisionUrgent":0.7},
            "high":{"soulairVisionDigest":0.7,"soulairVisionUrgent":0.7},"low":{"soulairVisionDigest":0.5,"soulairVisionUrgent":0.7}}}"#;
        let t = Tuning::parse(json).unwrap();
        assert_eq!(t.cuts(MEDIUM).vision, Some((0.5, 0.7)));
        // The rest of the level stays built in.
        assert_eq!(t.cuts(MEDIUM).suggestive, Some((0.20, 0.35)));
        // Digest at or above urgent: both dropped, the built-in pair stays.
        assert_eq!(t.cuts(SensitivityLevel::High.thresholds()).vision, Some((0.60, 0.80)));
        // Low never counts the add-on, whatever the tuning says.
        assert_eq!(t.cuts(SensitivityLevel::Low.thresholds()).vision, None);
        let out_of_range =
            Tuning::parse(br#"{"levels":{"medium":{"soulairVisionDigest":-1,"soulairVisionUrgent":0.7}}}"#);
        assert_eq!(out_of_range.unwrap().cuts(MEDIUM).vision, Some((0.60, 0.80)));
    }

    #[test]
    fn revealing_cut_offs() {
        let high = SensitivityLevel::High.thresholds();
        assert_eq!(Tuning::default().cuts(high).revealing, Some((0.75, 0.90)));
        assert_eq!(Tuning::default().cuts(MEDIUM).revealing, None);
        let json = br#"{"levels":{"high":{"soulairVisionRevealingDigest":0.8,"soulairVisionRevealingUrgent":0.95},
            "medium":{"soulairVisionRevealingDigest":0.5,"soulairVisionRevealingUrgent":0.7}}}"#;
        let t = Tuning::parse(json).unwrap();
        assert_eq!(t.cuts(high).revealing, Some((0.8, 0.95)));
        // Medium never counts revealing, whatever the tuning says.
        assert_eq!(t.cuts(MEDIUM).revealing, None);
        let bad = Tuning::parse(
            br#"{"levels":{"high":{"soulairVisionRevealingDigest":0.9,"soulairVisionRevealingUrgent":0.9}}}"#,
        );
        assert_eq!(bad.unwrap().cuts(high).revealing, Some((0.75, 0.90)));
    }

    #[test]
    fn shield_window_comes_from_the_tuning_within_its_range() {
        let e = |json: &[u8]| Effective::new(Some(&Tuning::parse(json).unwrap()), MEDIUM, &Developer::default());
        assert_eq!(e(br#"{"shieldWindowMinutes":2}"#).shield_window_ms, 120_000);
        assert_eq!(e(br#"{"shieldWindowMinutes":500}"#).shield_window_ms, crate::core::shield::WINDOW_MS);
        assert_eq!(e(b"{}").shield_window_ms, crate::core::shield::WINDOW_MS);
    }

    #[test]
    fn developer_overrides_win() {
        let t = Tuning::parse(br#"{"episodeWindowSeconds":30,"sampleIntervalSeconds":3}"#).unwrap();
        let e = Effective::new(Some(&t), MEDIUM, &Developer::default());
        assert_eq!((e.window_ms, e.interval_ms, e.cuts.suggestive), (30_000, 3_000, Some((0.20, 0.35))));
        let o = Thresholds { digest: 0.5, urgent: 0.7 };
        let dev = Developer {
            thresholds: Some(o),
            episode_window_seconds: Some(0.0),
            sample_interval_seconds: Some(10.0),
            ..Default::default()
        };
        let e = Effective::new(Some(&t), MEDIUM, &dev);
        assert_eq!(
            e,
            Effective {
                cuts: Cuts::custom(o),
                window_ms: 0,
                shield_window_ms: crate::core::shield::WINDOW_MS,
                interval_ms: 10_000,
                pipeline: Pipeline::default(),
                head: head::Settings::default(),
            }
        );
        let bad = Developer { thresholds: Some(Thresholds { digest: 0.9, urgent: 0.5 }), ..dev }.validated();
        assert_eq!(bad.thresholds, None);
    }

    #[test]
    fn pipeline_layers() {
        assert_eq!(Effective::new(None, MEDIUM, &Developer::default()).pipeline, Pipeline::default());
        let t = Tuning::parse(
            br#"{"stage2":{"mode":"always","model":"mobilenet","marqoGate":0.3,"perMinute":12,"keepLoadedSeconds":5},
                "ocr":{"intervalSeconds":60},"windowCheckSeconds":0}"#,
        )
        .unwrap();
        let p = Effective::new(Some(&t), MEDIUM, &Developer::default()).pipeline;
        assert_eq!(
            (p.mode, p.model, p.marqo_gate, p.per_minute),
            (Stage2Mode::Always, Stage2Model::Mobilenet, 0.3, 12)
        );
        // Out of range keeps the built-in value.
        assert_eq!(p.keep_loaded_ms, 150_000);
        assert_eq!((p.ocr_interval_ms, p.ocr_title_ms, p.window_check_ms), (60_000, 10_000, 0));
        // Developer wins.
        let d = Developer { stage2_mode: Some("off".into()), marqo_gate: Some(0.5), ..Default::default() };
        let p = Effective::new(Some(&t), MEDIUM, &d).pipeline;
        assert_eq!((p.mode, p.model, p.marqo_gate), (Stage2Mode::Off, Stage2Model::Mobilenet, 0.5));
        assert!(Tuning::parse(br#"{"stage2":{"mode":"sometimes"}}"#).unwrap().stage2.unwrap().mode.is_none());
    }

    #[test]
    fn the_head_only_logs_until_it_is_switched_on() {
        let head = |t: Option<&Tuning>, server, d: &Developer| Effective::new(t, server, d).head;
        let none = Developer::default();
        let level = Some(SensitivityLevel::Medium);
        assert_eq!(head(None, MEDIUM, &none), head::Settings { veto: false, level, cut: None });
        let t = Tuning::parse(br#"{"stage2":{"headVeto":true,"headMedium":0.3,"headHigh":1.5}}"#).unwrap();
        assert_eq!(head(Some(&t), MEDIUM, &none), head::Settings { veto: true, level, cut: Some(0.3) });
        // Out of range keeps the file's cut; Low has none.
        assert_eq!(head(Some(&t), SensitivityLevel::High.thresholds(), &none).cut, None);
        assert_eq!(head(Some(&t), SensitivityLevel::Low.thresholds(), &none).cut, None);
        // Developer wins, and its own cut-offs have no level.
        assert!(!head(Some(&t), MEDIUM, &Developer { head_veto: Some(false), ..none.clone() }).veto);
        assert!(head(None, MEDIUM, &Developer { head_veto: Some(true), ..none.clone() }).veto);
        let custom = Developer { thresholds: Some(Thresholds { digest: 0.5, urgent: 0.7 }), ..none };
        assert_eq!(head(Some(&t), MEDIUM, &custom), head::Settings { veto: true, level: None, cut: None });
    }

    #[test]
    fn wrong_type_rejects_the_file() {
        assert!(Tuning::parse(br#"{"episodeWindowSeconds":"30"}"#).is_none());
        assert!(Tuning::parse(b"not json").is_none());
    }

    #[test]
    fn region_logging_is_developer_only() {
        assert!(!Effective::new(None, MEDIUM, &Developer::default()).pipeline.log_regions);
        let d = Developer { log_regions: Some(true), ..Developer::default() };
        let p = Effective::new(None, MEDIUM, &d).pipeline;
        assert!(p.log_regions && p.label().contains(" log-regions=1 "), "{}", p.label());
    }

    #[test]
    fn two_capture_rules_layer() {
        assert_eq!(Effective::new(None, MEDIUM, &Developer::default()).pipeline.confirm, Rules::default());
        let t = Tuning::parse(br#"{"urgentNeedsTwoCaptures":false,"reviewNeedsTwoCaptures":false}"#).unwrap();
        let p = Effective::new(Some(&t), MEDIUM, &Developer::default()).pipeline;
        assert_eq!(p.confirm, Rules { urgent: false, review: false, next: true });
        assert!(p.label().ends_with(" confirm=0/0"), "{}", p.label());
        let d = Developer { review_needs_two: Some(true), ..Developer::default() };
        assert_eq!(
            Effective::new(Some(&t), MEDIUM, &d).pipeline.confirm,
            Rules { urgent: false, review: true, next: true }
        );
        let t = Tuning::parse(br#"{"nextCaptureConfirms":false}"#).unwrap();
        let p = Effective::new(Some(&t), MEDIUM, &Developer::default()).pipeline;
        assert!(!p.confirm.next && p.label().ends_with(" confirm=1/1 next=0"), "{}", p.label());
        let d = Developer { next_capture_confirms: Some(true), ..Developer::default() };
        assert!(Effective::new(Some(&t), MEDIUM, &d).pipeline.confirm.next);
    }

    #[test]
    fn freepik_neutral_rule_layers() {
        let rule = |t: Option<&Tuning>, d: &Developer| Effective::new(t, MEDIUM, d).cuts.neutral_overrules;
        // Built in: on, from 0.95.
        assert_eq!(rule(None, &Developer::default()), Some(0.95));
        assert_eq!(Tuning::default().cuts(MEDIUM).neutral_overrules, Some(0.95));
        // The tuning moves the cut-off or switches it off.
        let t = Tuning::parse(br#"{"stage2":{"neutralOverrulesFrom":0.9}}"#).unwrap();
        assert_eq!(rule(Some(&t), &Developer::default()), Some(0.9));
        let off = Tuning::parse(br#"{"stage2":{"neutralOverrules":false,"neutralOverrulesFrom":0.9}}"#).unwrap();
        assert_eq!(rule(Some(&off), &Developer::default()), None);
        assert_eq!(off.cuts(MEDIUM).neutral_overrules, None);
        // 0 and 1 are in range; anything outside keeps the built-in cut-off.
        for (json, want) in [
            (&br#"{"stage2":{"neutralOverrulesFrom":0}}"#[..], Some(0.0)),
            (br#"{"stage2":{"neutralOverrulesFrom":1}}"#, Some(1.0)),
            (br#"{"stage2":{"neutralOverrulesFrom":1.2}}"#, Some(0.95)),
            (br#"{"stage2":{"neutralOverrulesFrom":-0.1}}"#, Some(0.95)),
        ] {
            assert_eq!(rule(Some(&Tuning::parse(json).unwrap()), &Developer::default()), want);
        }
        // A wrong type rejects the file, as for every field.
        assert!(Tuning::parse(br#"{"stage2":{"neutralOverrules":"yes"}}"#).is_none());
        // Developer wins over the tuning, both ways.
        let on =
            Developer { neutral_overrules: Some(true), neutral_overrules_from: Some(0.99), ..Developer::default() };
        assert_eq!(rule(Some(&off), &on), Some(0.99));
        let d = Developer { neutral_overrules: Some(false), ..Developer::default() };
        assert_eq!(rule(Some(&t), &d), None);
        // Developer's cut-off runs 0.50 to 1.
        let low = Developer { neutral_overrules_from: Some(0.4), ..Developer::default() }.validated();
        assert_eq!(low.neutral_overrules_from, None);
        // Freepik only: with MobileNet as the closer-look model the rule doesn't apply, whatever is set.
        let mobilenet = Developer { stage2_model: Some("mobilenet".into()), ..on };
        assert_eq!(rule(None, &mobilenet), None);
        let m = Tuning::parse(br#"{"stage2":{"model":"mobilenet","neutralOverrules":true}}"#).unwrap();
        assert_eq!(rule(Some(&m), &Developer::default()), None);
        // A custom pair keeps the rule's state (it has no add-on to overrule, but the log shows the same state).
        let custom = Developer { thresholds: Some(Thresholds { digest: 0.5, urgent: 0.7 }), ..d };
        assert_eq!(rule(None, &custom), None);
    }

    #[test]
    fn the_add_on_is_a_cue_the_back_off_never_holds() {
        let p = Pipeline::default();
        let medium = Cuts::from_server(MEDIUM);
        let s1 = |marqo, head| score::Stage1 { marqo, head };
        let yes = |_| true;
        let no = |_| false;
        // Marqo and skin as before, and the back-off holds them.
        assert_eq!(p.flag_cue(s1(0.2, None), 0.0, &medium, false, yes), Some(FlagCue::Marqo));
        assert_eq!(p.flag_cue(s1(0.0, None), 0.4, &medium, false, yes), Some(FlagCue::Skin));
        assert_eq!(p.flag_cue(s1(0.2, None), 0.4, &medium, false, no), None);
        assert_eq!(p.flag_cue(s1(0.0, Some([0.1; 3])), 0.0, &medium, false, yes), None);
        // The strong cue is told so (it waits only on a confirmed spot), unless backoffMarqoHits is on.
        let mut strong = None;
        p.flag_cue(s1(0.2, None), 0.0, &medium, false, |s| {
            strong = Some(s);
            true
        });
        assert_eq!(strong, Some(true));
        // The add-on at its review cut-off: a cue of its own, whatever the back-off says.
        let swimwear = s1(0.02, Some([0.70, 0.0, 0.0]));
        assert_eq!(p.flag_cue(swimwear, 0.0, &medium, false, yes), Some(FlagCue::Vision));
        assert_eq!(p.flag_cue(swimwear, 0.4, &medium, false, no), Some(FlagCue::Vision));
        // Review finding 5: while the spot's stand-in is live the add-on asks for no look; Marqo and skin still do.
        assert_eq!(p.flag_cue(swimwear, 0.0, &medium, true, yes), None);
        assert_eq!(p.flag_cue(s1(0.5, Some([0.70, 0.0, 0.0])), 0.0, &medium, true, yes), Some(FlagCue::Marqo));
        assert_eq!(p.flag_cue(swimwear, 0.4, &medium, true, yes), Some(FlagCue::Skin));
        // Marqo's cue names it when both would.
        assert_eq!(p.flag_cue(s1(0.5, Some([0.70, 0.0, 0.0])), 0.0, &medium, false, yes), Some(FlagCue::Marqo));
        // Not with the rule off or with MobileNet (no verdict could overrule it), nor on Low (no add-on).
        let off = Cuts { neutral_overrules: None, ..medium };
        assert_eq!(p.flag_cue(swimwear, 0.0, &off, false, yes), None);
        let mobilenet = Developer { stage2_model: Some("mobilenet".into()), ..Developer::default() };
        let cuts = Effective::new(None, MEDIUM, &mobilenet).cuts;
        assert_eq!(p.flag_cue(swimwear, 0.0, &cuts, false, yes), None);
        let low = Cuts::from_server(SensitivityLevel::Low.thresholds());
        assert_eq!(p.flag_cue(swimwear, 0.0, &low, false, yes), None);
    }

    #[test]
    fn the_soulair_vision_switch() {
        let on = Effective::new(None, MEDIUM, &Developer::default());
        assert!(on.pipeline.suggestive_head);
        let t = Tuning::parse(br#"{"stage1":{"soulairVision":false}}"#).unwrap();
        assert!(!Effective::new(Some(&t), MEDIUM, &Developer::default()).pipeline.suggestive_head);
        // Its earlier name still reads.
        let old = Tuning::parse(br#"{"stage1":{"suggestiveHead":false}}"#).unwrap();
        assert!(!Effective::new(Some(&old), MEDIUM, &Developer::default()).pipeline.suggestive_head);
        let d = Developer { suggestive_head: Some(true), ..Developer::default() };
        assert!(Effective::new(Some(&t), MEDIUM, &d).pipeline.suggestive_head);
    }
}
