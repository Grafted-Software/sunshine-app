//! One scan tick over every screen, shared by Windows (`win::scan`: every monitor, OCR for text) and Android (one
//! screen, a screenshot and the accessibility service's text). Cheap checks run first, so a still screen costs almost nothing:
//! 1. per output, did anything present since the last tick (`Capture::grab`)? If not, skip it (but finish any
//!    closer looks owed to regions still on that screen);
//! 2. photo regions (`core::vision`, ~2 ms): UI, text and gradients have none, so most work screens cost no
//!    inference. Each region not in the recent cache (by its own dHash) is read at full detail and scored by Marqo;
//!    regions Marqo or the skin check find suspicious are kept as a 448 px copy for Freepik, and an urgent score needs
//!    its agreement (`core::score`). Freepik works through the copies within its budget, so a region that has left
//!    the screen still gets its closer look, and such a region counts only once it has. A whole-frame hash is
//!    deliberately *not* used to skip this: one photo appearing or changing on a static page moves it by only a few
//!    bits. Moving content (video, games) is a new region every tick; a spot that Freepik keeps calling neutral on
//!    the skin cue alone, or has already confirmed urgent, waits longer between looks (`core::slots`), so a video
//!    costs one Marqo run a tick instead of the whole stage-2 budget. From beta.11 (Nov 27, iOS field testing) a
//!    Freepik closer look that calls a region neutral overrules the soulair-vision add-on (`Cuts::scored`), so the
//!    add-on reaching its review cut-off is a cue of its own, which no back-off holds back; on a tick whose look the
//!    budget skips, the spot's last overruling verdict stands in for the add-on (`Slots::stands_in`);
//! 3. keywords in the foreground window title (every tick), and in OCR text when the frame really changed and OCR
//!    is due. Listed words count in a browser's address-bar domain, explicit ones in a search, and a pair of words
//!    anywhere when the tick's image score reaches `KEYWORD_SUPPORT_SCORE` (`core::text`, as on iOS). A new title makes OCR due once it has
//!    stayed for a tick, and no sooner than `Pipeline::ocr_title_ms` after
//!    the last run: a terminal or player that rewrites its title every second never settles, and would otherwise
//!    cost a full-resolution read and OCR every tick. Every monitor is read (Dec 7; before, only the foreground
//!    window's): each on its own `Pipeline::ocr_interval_ms` cadence when its frame changed, the foreground one also
//!    brought forward by a settled title.
//!
//! Titles, OCR text and pixels are scored and dropped.

use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::marker::PhantomData;
use std::time::Instant;

use serde::Serialize;
use serde_json::{Map, Value, json};

use crate::core::confirm::{self, Confirm};
use crate::core::dhash::{UNCHANGED_DISTANCE, dhash_bgra, distance};
use crate::core::episodes::EpisodeTracker;
use crate::core::flagged;
use crate::core::head::{self, Head, LevelRule, Outcome, RUNGS, Verdict};
use crate::core::image::{model_level, ocr_level};
use crate::core::model::{OutgoingEvent, Thresholds};
use crate::core::score::{Context, Cuts, Scored, Stage1};
use crate::core::seen::{self, Hit, Seen, Skip};
use crate::core::slots::Slots;
use crate::core::text::{
    KEYWORD_SCORE, KeywordLists, KeywordMatch, TEST_TEXT_SCORE, deciding, domain, is_browser, keyword_match,
    test_text_hit, title_match,
};
use crate::core::time::{iso, now_ms};
use crate::core::tuning::{Effective, FlagCue, Pipeline, Stage2Mode};
use crate::core::vision::{Rect, photo_regions, rect_at_level, region_level, skin_fraction, squash_bgra};

use crate::core::kind::Kind;
use crate::core::screen::{Classifier, Foreground, Frame, Grab, Line, Platform, Reader, Screen};

/// Marqo is released after this long without a new region. (The closer-look model's idle time is
/// `Pipeline::keep_loaded_ms`.)
const MODEL_IDLE_MS: i64 = 3 * 60_000;
/// At most this many new regions are scored per tick (largest first); the rest wait for the next change.
const STAGE1_PER_TICK: usize = 3;
/// Closer looks per tick, at least: the per-minute budget (`Pipeline::per_minute`) spread over the ticks of a minute,
/// and never fewer than this.
const STAGE2_PER_TICK: usize = 2;
/// Copies waiting for a closer look, at most (0.8 MB each). Past this the least suspicious one counts at its Marqo
/// score, as it would with no closer look.
const CLOSER_MAX: usize = 8;
/// Re-enumerating monitors and GPUs at most this often while capture is failing (no outputs, or every duplication
/// refused: a UAC prompt, some full-screen games).
const REBUILD_BACKOFF_MS: i64 = 60_000;
/// Ticks in a row with no working duplication before it counts as "can't see the screen" (one unlock or UAC prompt
/// shouldn't open a gap).
const UNHEALTHY_TICKS: u32 = 3;
/// The address bar is in the top fifth of a browser window.
const SOURCE_TOP_FRACTION: f64 = 0.20;

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct Stats {
    pub outputs: usize,
    pub healthy: usize,
    pub last_scan_at: Option<String>,
    pub last_change_at: Option<String>,
    pub frames_analyzed: u64,
    pub regions_scored: u64,
    pub stage2_runs: u64,
    pub ocr_runs: u64,
    pub model: String,
    pub ocr: String,
    /// The last scan that looked at something: its score and what produced it (scores only, as in the log), for
    /// Settings → Developer → Now.
    pub last_scored: Option<String>,
    // Since the agent started, for the per-minute `stats` line and the Developer page. Times in ms of wall clock on
    // the scan thread (one ONNX thread, so close to CPU time).
    pub ticks: u64,
    /// Ticks where some monitor presented a new frame.
    pub changed_ticks: u64,
    /// Readback, dHash, photo regions and skin checks.
    pub frame_ms: f64,
    pub marqo_ms: f64,
    pub marqo_loads: u64,
    pub marqo_load_ms: f64,
    pub stage2_ms: f64,
    pub stage2_loads: u64,
    pub stage2_load_ms: f64,
    pub ocr_ms: f64,
    pub window_passes: u64,
    /// What sent each closer look that ran: Marqo's score, the skin share, a window pass, or Always mode.
    pub cue_marqo: u64,
    pub cue_skin: u64,
    pub cue_window: u64,
    pub cue_always: u64,
    /// ...or the soulair-vision add-on reaching its review cut-off (beta.11).
    pub cue_vision: u64,
    /// Closer looks whose Freepik neutral removed the add-on's flag, and new regions without a look of their own
    /// (scored at once, or dropped from a full queue) whose flag the spot's live verdict removed (beta.11).
    pub overruled: u64,
    pub stand_ins: u64,
    /// Freepik's neutral rule in force: `0.95`, or `off` (also when the closer look isn't Freepik).
    pub neutral_rule: String,
    /// The head: its version and what its verdict does, or why there's none (`Scanner::head_status`).
    pub head: String,
    /// Closer looks owed that didn't run (over budget, queue full, model missing): scored on Marqo alone.
    pub closer_skipped: u64,
    /// Regions found in the recent cache (scrolled past again), which cost no model run.
    pub seen_hits: u64,
    /// The pipeline in force (`Pipeline::label`).
    pub pipeline: String,
}

/// What sent a region for a closer look, for the stats.
#[derive(Clone, Copy, PartialEq)]
enum Cue {
    Marqo,
    Skin,
    Window,
    Always,
    /// The soulair-vision add-on would put the region at or above concerning, and Freepik's neutral could overrule
    /// it (`Cuts::asks_closer_look`, beta.11). Only when Marqo's and the skin cue didn't send it.
    Vision,
}

impl Cue {
    fn key(self) -> &'static str {
        match self {
            Cue::Marqo => "marqo",
            Cue::Skin => "skin",
            Cue::Window => "window",
            Cue::Always => "always",
            Cue::Vision => "soulair-vision",
        }
    }
}

/// A closer look owed to a region: its `edge`-square copy at the closer-look model's input size, so it no longer
/// depends on the screen. `hash` is `None` for a window pass, which isn't cached. `slot` is where it was (output, rect
/// at the model level), for the motion backoff. `skin` is its skin share, for the `region` line.
struct Pending {
    hash: Option<u64>,
    slot: (usize, Rect),
    stage1: Stage1,
    input: Vec<u8>,
    edge: u32,
    cue: Cue,
    skin: f32,
}

/// The tick's highest `sexual` score and what produced it: for the log (`why`) and for the reports (`context`).
#[derive(Default, Clone)]
struct Best {
    score: f64,
    why: String,
    context: Option<Context>,
    /// The output (screen) the score came from, for the upload. `None` for a word in a window's title.
    screen: Option<usize>,
    /// The region that decided the score: what the models said, for the upload.
    looked: Option<Looked>,
    /// The highest flag the head dropped this tick (the veto is on): its score before, and what it was.
    dropped: Option<(f64, String, Looked)>,
}

/// One region's model outputs, for the upload's fields.
#[derive(Clone, Copy)]
struct Looked {
    screen: usize,
    stage1: Stage1,
    closer: Option<[f32; 4]>,
    verdict: Option<Verdict>,
}

/// A region's score once the head has had its say (`Scanner::judge`).
struct Judged {
    scored: Scored,
    verdict: Option<Verdict>,
    /// Its score before the head dropped it.
    dropped: Option<f64>,
}

impl Judged {
    /// For the log, after the models' numbers: the head's, and ` dropped=0.72` when it removed the flag.
    fn label(&self) -> String {
        let dropped = self.dropped.map_or(String::new(), |v| format!(" dropped={v:.2}"));
        self.verdict.map_or(String::new(), |v| v.label()) + &dropped
    }
}

impl Best {
    fn raise(&mut self, screen: Option<usize>, score: f64, why: impl FnOnce() -> String, context: Context) {
        if score > self.score {
            self.score = score;
            self.why = why();
            self.context = Some(context);
            self.screen = screen;
            self.looked = None;
        }
    }

    /// `raise` for a region with a closer look, keeping what the models said about it.
    fn raise_looked(&mut self, j: Judged, looked: Looked, why: String) {
        if let Some(score) = j.dropped {
            if self.dropped.as_ref().is_none_or(|d| score > d.0) {
                self.dropped = Some((score, why, looked));
            }
        } else if j.scored.score > self.score {
            self.raise(Some(looked.screen), j.scored.score, || why, j.scored.context);
            self.looked = Some(looked);
        }
    }
}

/// The upload's fields for a region: Marqo, the closer look's four scores, and the head's verdict.
fn looked_meta(l: &Looked) -> Vec<(&'static str, Value)> {
    let mut out = vec![("marqo", json!(l.stage1.marqo))];
    if let Some(q) = l.closer {
        out.push(("stage2", json!(q.map(|p| format!("{p:.3}")).join("/"))));
    }
    if let Some(v) = l.verdict {
        out.extend([
            ("head_rungs", json!(v.rungs_label())),
            ("head_score", json!(v.score)),
            ("head_cut", json!(v.cut)),
            ("head_says", json!(v.outcome.key())),
        ]);
    }
    out
}

/// `image marqo=0.14 soulair-vision=0.81/0.02/0.10 freepik=0.93/0.05/0.01/0.01` (the soulair-vision add-on's three
/// outputs when Marqo has it; the closer look's n/l/m/h, MobileNet's mapped onto that scale), then ` overruled=0.84`
/// when Freepik's neutral removed the add-on's flag: the add-on's score on the level's scale that didn't count
/// (beta.11).
fn image_why(stage1: Stage1, closer: Option<[f32; 4]>, model: Kind, overruled: Option<f64>) -> String {
    let (marqo, head) = (stage1.marqo, stage1.head_label());
    let overruled = overruled.map_or(String::new(), |v| format!(" overruled={v:.2}"));
    match closer {
        Some(q) => format!(
            "image marqo={marqo:.2}{head} {}={:.2}/{:.2}/{:.2}/{:.2}{overruled}",
            model.key(),
            q[0],
            q[1],
            q[2],
            q[3]
        ),
        None => format!("image marqo={marqo:.2}{head}{overruled}"),
    }
}

/// ` stand-in=1` when a region without a verdict of its own had its add-on flag removed by its spot's live verdict.
fn stand_in_note(overruled: Option<f64>, closer: Option<[f32; 4]>) -> &'static str {
    if closer.is_none() && overruled.is_some() { " stand-in=1" } else { "" }
}

/// `region marqo=0.14 soulair-vision=0.81/0.02/0.10 freepik=0.93/0.05/0.01/0.01 skin=0.12 cue=marqo score=0.12`:
/// Developer → Log every region's line for each newly scored photo region, once its score is final (after its closer
/// look when it gets one). Numbers only, as flag lines are. `score` is on the level's explicit scale; `overruled=` sits
/// before `skin=` when Freepik's neutral removed the add-on's flag.
fn region_line(
    stage1: Stage1,
    closer: Option<[f32; 4]>,
    model: Kind,
    skin: f32,
    cue: Option<Cue>,
    scored: &Scored,
) -> String {
    let score = scored.score;
    let why = image_why(stage1, closer, model, scored.overruled);
    let numbers = why.strip_prefix("image ").unwrap_or(&why);
    format!("region {numbers} skin={skin:.2} cue={} score={score:.2}", cue.map_or("none", Cue::key))
}

pub struct Scanner<P: Platform> {
    capture: Option<P::Screen>,
    /// Forced (displays changed or resumed); a failing capture is rebuilt on `REBUILD_BACKOFF_MS` instead.
    rebuild: bool,
    last_rebuild: i64,
    unhealthy_ticks: u32,
    hashes: Vec<Option<u64>>,
    /// Per output: photo regions were left unscored last time (more than `STAGE1_PER_TICK` new ones), so the next
    /// tick scores the next ones even if the screen hasn't changed. Without it a still gallery page kept only its
    /// largest few scored until something on screen moved.
    owed: Vec<bool>,
    ocr: Option<P::Reader>,
    marqo: Option<P::Model>,
    /// The closer-look model (`stage2_kind`: Freepik or MobileNet).
    stage2: Option<P::Model>,
    stage2_kind: Kind,
    /// How the scan spends its effort this tick (`core::tuning::Pipeline`).
    pipeline: Pipeline,
    /// Where each model's file is (`Agent::model_path`, by `Kind`): a server download, or the installer's copy.
    model_paths: [std::path::PathBuf; 3],
    /// Why a model couldn't load (missing file, no onnxruntime.dll); not retried until the file or model changes.
    marqo_failed: Option<String>,
    stage2_failed: Option<String>,
    /// The head on Freepik's features (`core::head`), its rule at the level in force, and what was asked of it.
    head: Option<Head>,
    head_rule: Option<LevelRule>,
    head_settings: head::Settings,
    last_marqo_use: i64,
    last_stage2_use: i64,
    stage2_times: Vec<i64>,
    stage2_this_tick: usize,
    stage2_per_tick: usize,
    pending: Vec<Pending>,
    slots: Slots,
    /// The cut-offs in force this tick; a spot scored at or above urgent is "confirmed" for the slot backoff.
    cuts: Cuts,
    last_window_pass: i64,
    /// Recently seen regions, by dHash, so scrolling past the same images costs nothing (`core::seen`).
    seen: Seen,
    last_title: u64,
    /// The title at the last OCR run. OCR comes forward once the title has *settled* on something else: the same as
    /// last tick and different from that. A title that changes every tick is a counter or spinner, not a new page,
    /// and gets the 30 s cadence.
    ocr_title: u64,
    title_settled: bool,
    /// When each output was last read (OCR), by output index.
    last_ocr: Vec<i64>,
    keywords: KeywordLists,
    /// The image score (and why) of the last tick a monitor changed. Nothing changed since means it's still on screen,
    /// so it counts again: the warning keeps going up while explicit content stays, as iOS's still-screen recheck
    /// does. (With several monitors, a tick where only one changed rescans that one only, as before.)
    still: Option<Best>,
    /// "A report needs two captures": what the last flagged captures were (`core::confirm`).
    confirm: Confirm,
    episodes: EpisodeTracker,
    pub stats: Stats,
    /// What produced the last tick's `sexual` score ("image marqo=… freepik=…", "title keyword"), for the flag log.
    pub flag_why: String,
    /// Settings → Developer → Upload flagged captures (`core::flagged`): keep each output's last readback, and hand
    /// a flagged scan's to the platform in `Tick::shots`, one scan every `flagged::SPACING_MS` at most.
    pub keep_frames: bool,
    kept: Vec<Option<Frame>>,
    shot_throttle: flagged::Throttle,
    platform: PhantomData<fn() -> P>,
}

fn title_key(s: &str) -> u64 {
    let mut h = DefaultHasher::new();
    s.hash(&mut h);
    h.finish()
}

impl<P: Platform> Scanner<P> {
    pub fn new() -> Scanner<P> {
        let ocr = P::reader();
        let stats = Stats {
            ocr: ocr.as_ref().map_or(P::NO_READER.into(), |o| format!("on ({})", o.language())),
            model: "not loaded yet".into(),
            // Named from the start: the first change of settings may never come.
            pipeline: Pipeline::default().label(),
            ..Default::default()
        };
        P::log(format!("scanner-ready ocr={}", stats.ocr));
        Scanner {
            capture: None,
            rebuild: true,
            last_rebuild: 0,
            unhealthy_ticks: 0,
            hashes: Vec::new(),
            owed: Vec::new(),
            ocr,
            marqo: None,
            stage2: None,
            stage2_kind: Kind::Freepik,
            pipeline: Pipeline::default(),
            model_paths: Kind::ALL.map(P::bundled),
            marqo_failed: None,
            stage2_failed: None,
            head: None,
            head_rule: None,
            head_settings: head::Settings::default(),
            last_marqo_use: 0,
            last_stage2_use: 0,
            stage2_times: Vec::new(),
            stage2_this_tick: 0,
            stage2_per_tick: STAGE2_PER_TICK,
            pending: Vec::new(),
            slots: Slots::default(),
            cuts: Cuts::from_server(Thresholds::default()),
            last_window_pass: 0,
            seen: Seen::default(),
            last_title: 0,
            ocr_title: 0,
            title_settled: false,
            last_ocr: Vec::new(),
            keywords: KeywordLists::bundled(),
            still: None,
            confirm: Confirm::default(),
            episodes: EpisodeTracker::default(),
            stats,
            flag_why: String::new(),
            keep_frames: false,
            kept: Vec::new(),
            shot_throttle: flagged::Throttle::default(),
            platform: PhantomData,
        }
    }

    /// The server's tuning sent new lists.
    pub fn set_keywords(&mut self, keywords: KeywordLists) {
        if keywords != self.keywords {
            P::log(format!("keywords explicit={} context={}", keywords.explicit.len(), keywords.context.len()));
            self.keywords = keywords;
        }
    }

    /// A model was downloaded: drop the loaded copy, so the next use loads the new file, and forget a failed load.
    pub fn set_model_paths(&mut self, paths: [std::path::PathBuf; 3]) {
        if paths != self.model_paths {
            P::log(format!(
                "models-path {}",
                paths.iter().map(|p| p.file_name().unwrap_or_default().to_string_lossy()).collect::<Vec<_>>().join(" ")
            ));
            self.model_paths = paths;
            (self.marqo, self.stage2) = (None, None);
            (self.marqo_failed, self.stage2_failed) = (None, None);
        }
    }

    /// The installed head's file, or none. A file that isn't one is logged, and there's no verdict.
    pub fn set_head(&mut self, path: Option<std::path::PathBuf>) {
        let head = path.and_then(|p| Head::load(&p).map_err(|e| P::log(format!("head-load-failed {e}"))).ok());
        if head.as_ref().map(|h| &h.version) != self.head.as_ref().map(|h| &h.version) {
            // The cached views are the old head's.
            self.seen.clear();
        }
        self.head = head;
        self.apply_head(self.head_settings);
    }

    fn apply_head(&mut self, settings: head::Settings) {
        self.head_settings = settings;
        self.head_rule = self.head.as_ref().and_then(|h| h.rule(settings));
        let status = self.head_status();
        if status != self.stats.head {
            P::log(format!("head {status}"));
            self.stats.head = status;
        }
    }

    /// `v2 cut=0.219 veto=0`; `none` without a head, `v2 no rule` on Low or with custom cut-offs.
    fn head_status(&self) -> String {
        match (&self.head, self.head_rule) {
            (None, _) => "none".into(),
            (Some(h), None) => format!("{} no rule at this level", h.version),
            (Some(h), Some(r)) => format!("{} cut={:.3} veto={}", h.version, r.cut, self.head_settings.veto as u8),
        }
    }

    /// A region's score with the head's view of it. With the veto on, a flag it would drop counts 0.
    fn judge(&self, stage1: Stage1, rungs: Option<[f32; RUNGS]>, mut scored: Scored) -> Judged {
        let t = self.cuts.thresholds;
        let verdict = rungs
            .zip(self.head_rule)
            .map(|(p, rule)| rule.judge(p, scored.score, stage1.marqo as f64, t.digest, t.urgent));
        let drop = self.head_settings.veto && verdict.is_some_and(|v| v.outcome == Outcome::Drop);
        let dropped = drop.then(|| std::mem::replace(&mut scored.score, 0.0));
        Judged { scored, verdict, dropped }
    }

    /// Settings → Developer → Reset episodes: the next flag sends an event.
    pub fn reset_episodes(&mut self) {
        self.episodes = EpisodeTracker::default();
        self.confirm = Confirm::default();
        P::log("episodes-reset");
    }

    /// Monitors were added, removed or changed mode.
    pub fn displays_changed(&mut self) {
        self.rebuild = true;
    }

    /// Paused (locked, display off, signed out): give back GPU and CPU buffers and the models. Closer looks still owed
    /// are kept (at most `CLOSER_MAX` copies) and done after the pause.
    pub fn release(&mut self) {
        if let Some(c) = &mut self.capture {
            c.release_buffers();
        }
        self.marqo = None;
        self.stage2 = None;
        self.still = None;
        self.hashes.iter_mut().for_each(|h| *h = None);
        self.owed.iter_mut().for_each(|o| *o = false);
    }

    /// False once no monitor has been captured for `UNHEALTHY_TICKS` ticks in a row. Sent as the heartbeat's `sharing`.
    pub fn capturing(&self) -> bool {
        self.unhealthy_ticks < UNHEALTHY_TICKS
    }

    fn ensure_capture(&mut self, now: i64) {
        let missing = self.capture.as_ref().is_none_or(|c| c.len() == 0);
        let stuck = self.unhealthy_ticks >= 2 * UNHEALTHY_TICKS;
        let due = now - self.last_rebuild >= REBUILD_BACKOFF_MS;
        if !(self.rebuild || ((missing || stuck) && due)) {
            return;
        }
        self.rebuild = false;
        self.last_rebuild = now;
        self.capture = match P::screen() {
            Ok(c) => Some(c),
            Err(e) => {
                P::log(format!("capture-init-failed {e}"));
                None
            }
        };
        let n = self.capture.as_ref().map_or(0, |c| c.len());
        self.hashes = vec![None; n];
        self.last_ocr = vec![0; n];
        self.owed = vec![false; n];
        self.stats.outputs = n;
        P::log(format!("capture-ready outputs={n}"));
    }

    /// Loads a model on first use. A failure is remembered (and shown in Diagnostics) rather than retried every tick;
    /// text detection keeps running without it.
    fn model(&mut self, kind: Kind) -> Option<&mut P::Model> {
        let stage1 = kind == Kind::Marqo;
        if !stage1 && kind != self.stage2_kind {
            return None;
        }
        let (slot, failed) = if stage1 {
            (&mut self.marqo, &mut self.marqo_failed)
        } else {
            (&mut self.stage2, &mut self.stage2_failed)
        };
        let path = &self.model_paths[kind as usize];
        if slot.is_none() && failed.is_none() {
            let started = Instant::now();
            match P::load(kind, path) {
                Ok(m) => {
                    *slot = Some(m);
                    let ms = started.elapsed().as_secs_f64() * 1000.0;
                    if stage1 {
                        (self.stats.marqo_loads, self.stats.marqo_load_ms) =
                            (self.stats.marqo_loads + 1, self.stats.marqo_load_ms + ms);
                    } else {
                        (self.stats.stage2_loads, self.stats.stage2_load_ms) =
                            (self.stats.stage2_loads + 1, self.stats.stage2_load_ms + ms);
                    }
                    P::log(format!("model-loaded {} ms={ms:.0}", kind.key()));
                }
                Err(e) => {
                    P::log(format!("model-load-failed {}", kind.key()));
                    *failed = Some(e);
                }
            }
        }
        if stage1 {
            self.last_marqo_use = now_ms();
        } else {
            self.last_stage2_use = now_ms();
        }
        slot.as_mut()
    }

    fn model_status(&self) -> String {
        let one = |loaded: bool, failed: &Option<String>| match (loaded, failed) {
            (_, Some(e)) => format!("failed ({e})"),
            (true, _) => "loaded".to_string(),
            (false, _) => "idle".to_string(),
        };
        let closer = match self.pipeline.mode {
            Stage2Mode::Off => "off".to_string(),
            _ => one(self.stage2.is_some(), &self.stage2_failed),
        };
        format!(
            "photos {}, closer look ({}) {closer}",
            one(self.marqo.is_some(), &self.marqo_failed),
            self.stage2_kind.key()
        )
    }

    /// One tick with the cut-offs, episode window and pipeline in `effective`.
    pub fn tick(&mut self, effective: &Effective, test_mode: bool) -> Tick {
        let (cuts, window_ms) = (effective.cuts, effective.window_ms);
        let now = now_ms();
        self.stats.ticks += 1;
        if effective.pipeline != self.pipeline {
            self.pipeline = effective.pipeline;
            self.stats.pipeline = self.pipeline.label();
            P::log(format!("pipeline {}", self.stats.pipeline));
        }
        let kind = Kind::stage2(self.pipeline.model);
        if kind != self.stage2_kind {
            // A different closer-look model: the old one goes, and the new one loads on first use.
            (self.stage2_kind, self.stage2, self.stage2_failed) = (kind, None, None);
        }
        // What's cached was scored by the model in force; another one's is forgotten (`Seen::set_model`).
        self.seen.set_model(kind.key());
        // The per-minute budget spread over this minute's ticks.
        self.stage2_per_tick =
            ((self.pipeline.per_minute as u64 * effective.interval_ms.max(0) as u64).div_ceil(60_000) as usize)
                .max(STAGE2_PER_TICK);
        self.ensure_capture(now);
        if self.marqo.is_some() && now - self.last_marqo_use > MODEL_IDLE_MS {
            self.marqo = None;
        }
        if self.stage2.is_some() && now - self.last_stage2_use > self.pipeline.keep_loaded_ms {
            self.stage2 = None;
        }
        self.seen.expire(now);
        self.slots.expire(now);
        self.cuts = cuts;
        if effective.head != self.head_settings {
            self.apply_head(effective.head);
        }
        self.stats.neutral_rule = cuts.neutral_overrules.map_or("off".into(), |n| format!("{n:.2}"));
        self.stage2_times.retain(|&t| now - t < 60_000);
        self.stage2_this_tick = 0;

        let fg = P::foreground();
        let title = fg.as_ref().map(|f| f.title.to_lowercase()).unwrap_or_default();
        let key = title_key(&title);
        self.title_settled = key == self.last_title && key != self.ocr_title;
        self.last_title = key;

        let mut best = Best::default();
        // Judged after the images, since an ambiguous word needs the tick's image score.
        // A search page's title holds the search (`title_match`, beta.12).
        let mut words: Vec<(KeywordMatch, &'static str)> =
            title_match(&title, &self.keywords).map(|m| (m, "title")).into_iter().collect();
        // The output each word was read on, for the upload; none for the title.
        let mut word_screens: Vec<Option<usize>> = vec![None; words.len()];
        let mut test = if test_mode && test_text_hit(&title) { TEST_TEXT_SCORE } else { 0.0 };
        let mut source: Option<String> = None;

        let n = self.capture.as_ref().map_or(0, |c| c.len());
        let (mut changed, mut lost) = (false, false);
        for i in 0..n {
            match self.capture.as_mut().unwrap().grab(i) {
                // A still screen with photos left unscored: the last frame is read again for the next ones (those
                // already scored are cache hits). It doesn't count as a change.
                Grab::Unchanged if self.owed.get(i).copied().unwrap_or(false) => {}
                Grab::Unchanged => continue,
                Grab::Lost => {
                    lost = true;
                    continue;
                }
                Grab::Changed => {
                    changed = true;
                    self.stats.last_change_at = Some(iso(now));
                }
            }
            let Some(found) = self.analyze(i, fg.as_ref(), now, test_mode, &mut best) else { continue };
            test = test.max(found.test);
            source = source.or(found.source);
            if let Some(m) = found.word {
                words.push((m, "screen text"));
                word_screens.push(Some(i));
            }
        }
        self.work_pending(now, &mut best);
        if changed {
            self.stats.changed_ticks += 1;
            self.still = (best.score > 0.0).then(|| Best { dropped: None, ..best.clone() });
        } else if lost || n == 0 {
            self.still = None;
        } else {
            // A closer look that finished this tick can raise what's carried.
            if let Some(still) = self.still.as_ref().filter(|s| s.score > best.score) {
                let why = format!("{} still=1", still.why);
                best = Best { why, dropped: best.dropped, ..still.clone() };
            }
            if best.score > self.still.as_ref().map_or(0.0, |s| s.score) {
                self.still = Some(Best { dropped: None, ..best.clone() });
            }
        }
        let image = best.score;
        // The first word that counts; else the first, logged as not counted (`core::text::deciding`). From beta.12
        // a word needs support: the address, an explicit word in a search, or for a pair the scan's image score.
        if let Some((m, place, why)) = deciding(&words, image, self.keywords.explicit_alone) {
            if let Some(why) = why {
                let context = Context {
                    trigger: "keyword",
                    detail: Some(m.word.chars().take(32).collect()),
                    found: m.found(place),
                    agreement: None,
                };
                let screen = words.iter().position(|w| std::ptr::eq(&w.0, m)).and_then(|at| word_screens[at]);
                best.raise(screen, KEYWORD_SCORE, || format!("{place} keyword {} by={why}", m.log(true)), context);
            } else {
                best.why.push_str(&format!(" {}", m.log(false)));
            }
        }
        let sexual = best.score;
        // What the scan saw before the two-captures rule holds it: Sunshine Shield goes up on the first sight, before
        // the second look, and only for a picture or video on screen, never for words alone (the owner, Dec 17).
        let raw_urgent = image >= cuts.thresholds.urgent;
        if changed {
            self.stats.last_scored = Some(format!(
                "{} sexual={sexual:.2}{}{} {}",
                iso(now),
                if test > 0.0 { format!(" test={test:.2}") } else { String::new() },
                cuts.thresholds_label(),
                if best.why.is_empty() { "nothing flagged".into() } else { best.why.trim().to_string() }
            ));
        }
        // A report needs two captures: a lone flagged capture is held, and the scan looks again soon. Only a scan that
        // saw the screen, with no closer look still queued, can drop a hold as clean (beta.14).
        let looked = !lost && n > 0 && self.pending.is_empty();
        let judged = self.confirm.judge(
            sexual,
            now,
            looked,
            cuts.thresholds,
            self.pipeline.confirm,
            confirm::window_ms(effective.interval_ms),
        );
        if judged.recheck && judged.score < cuts.thresholds.digest {
            P::log(format!("held category=sexual{} {}", judged.note, best.why.trim()));
        }
        let sexual = judged.score;
        self.flag_why = format!("{}{}", best.why, judged.note);
        self.stats.healthy = self.capture.as_ref().map_or(0, |c| c.healthy());
        self.unhealthy_ticks = if self.stats.healthy > 0 { 0 } else { self.unhealthy_ticks.saturating_add(1) };
        self.stats.last_scan_at = Some(iso(now));
        self.stats.model = self.model_status();

        let source = source
            .or_else(|| fg.as_ref().map(|f| f.app.clone()).filter(|a| !a.is_empty()))
            .unwrap_or_else(|| "unknown".into());
        let t = cuts.thresholds;
        let mut events = Vec::new();
        // What decided it goes with each event, for the reports.
        events.extend(
            self.episodes
                .observe("sexual", sexual, &source, now, t, window_ms)
                .map(|e| e.with(best.context.as_ref(), judged.looks)),
        );
        if test_mode {
            let context = Context { trigger: "test", found: "screen", ..Context::default() };
            events.extend(
                self.episodes.observe("test", test, &source, now, t, window_ms).map(|e| e.with(Some(&context), None)),
            );
        }
        // The warning on this PC goes up on every urgent scan, not once per episode: it's there to deter. Real
        // content outranks a test hit.
        let warn = if sexual >= t.urgent {
            Some(false)
        } else if test_mode && test >= t.urgent {
            Some(true)
        } else {
            None
        };
        let urgent_seen = if raw_urgent {
            Some(false)
        } else if test_mode && test >= t.urgent {
            Some(true)
        } else {
            None
        };
        if !self.keep_frames {
            self.kept.clear();
        }
        let mut shot_meta = Map::new();
        // With the veto on, a scan the head cleared goes too: otherwise a wrong drop would never be seen.
        let dropped = best.dropped.as_ref().filter(|_| best.score < t.digest);
        let flagged = best.score >= t.digest || dropped.is_some();
        let shots: Vec<(usize, Frame)> = if self.keep_frames && flagged && self.shot_throttle.claim(now) {
            for (k, v) in [
                ("raw", json!(best.score)),
                ("score", json!(sexual)),
                ("digest", json!(t.digest)),
                ("urgent", json!(t.urgent)),
                ("held", json!(judged.recheck)),
                ("event", json!(events.iter().any(|e| e.category == "sexual"))),
                ("still", json!(!changed)),
                (
                    "trigger",
                    json!(best.context.as_ref().map_or("-".into(), |c| match &c.detail {
                        Some(d) => format!("{}/{d}", c.trigger),
                        None => c.trigger.to_string(),
                    })),
                ),
                ("summary", json!(self.flag_why.trim())),
                ("pipeline", json!(self.stats.pipeline)),
                ("head", json!(self.stats.head)),
            ] {
                shot_meta.insert(k.into(), v);
            }
            if let Some((score, why, _)) = dropped {
                shot_meta.insert("head_dropped".into(), json!(score));
                shot_meta.insert("summary".into(), json!(why.trim()));
            }
            for (k, v) in dropped.map(|d| &d.2).or(best.looked.as_ref()).map(looked_meta).unwrap_or_default() {
                shot_meta.insert(k.into(), v);
            }
            // Only the screen that was flagged: another one's last frame can be hours old (Dec 26, a monitor that was
            // off). For a word in the title, the screen its window is on.
            let window = fg.as_ref().map(|f| f.rect);
            let on = dropped.map(|d| d.2.screen).or(best.screen).or_else(|| {
                let area = |f: &Frame| window.and_then(|r| f.map_rect(r)).map_or(0, |(_, _, w, h)| w as u64 * h as u64);
                let areas = self.kept.iter().enumerate().filter_map(|(i, f)| Some((i, area(f.as_ref()?))));
                areas.filter(|(_, a)| *a > 0).max_by_key(|(_, a)| *a).map(|(i, _)| i)
            });
            on.and_then(|i| Some((i, self.kept.get(i)?.as_ref()?)))
                .map(|(i, f)| (i, Frame { data: f.data.clone(), ..*f }))
                .into_iter()
                .collect()
        } else {
            Vec::new()
        };
        Tick {
            events,
            warn,
            urgent_seen,
            raw: best.score,
            changed: changed && !lost,
            sexual,
            recheck: judged.recheck,
            shots,
            shot_meta,
        }
    }

    fn analyze(
        &mut self,
        i: usize,
        fg: Option<&Foreground>,
        now: i64,
        test_mode: bool,
        best: &mut Best,
    ) -> Option<Found> {
        let (w, h) = self.capture.as_ref()?.size(i)?;
        // Frame time is this call's, less the model runs and OCR it times itself.
        let (started, marqo0, ocr0) = (Instant::now(), self.stats.marqo_ms, self.stats.ocr_ms);
        let found = self.analyze_frame(i, w, h, fg, now, test_mode, best);
        let own =
            started.elapsed().as_secs_f64() * 1000.0 - (self.stats.marqo_ms - marqo0) - (self.stats.ocr_ms - ocr0);
        self.stats.frame_ms += own.max(0.0);
        found
    }

    #[allow(clippy::too_many_arguments)]
    fn analyze_frame(
        &mut self,
        i: usize,
        w: u32,
        h: u32,
        fg: Option<&Foreground>,
        now: i64,
        test_mode: bool,
        best: &mut Best,
    ) -> Option<Found> {
        let frame = self.capture.as_mut()?.read(i, model_level(w, h), true).ok()?;
        self.stats.frames_analyzed += 1;
        let left = self.image_score(i, &frame, fg, model_level(w, h), now, best);
        if let Some(owed) = self.owed.get_mut(i) {
            *owed = left;
        }
        let mut found = Found { test: 0.0, source: None, word: None };

        // The whole-frame hash gates only OCR (a blinking caret shouldn't cost a read of the screen's text).
        let hash = dhash_bgra(&frame.data, frame.width as usize, frame.height as usize, frame.stride());
        let new_frame = !self.hashes[i].is_some_and(|last| distance(last, hash) <= UNCHANGED_DISTANCE);
        self.hashes[i] = Some(hash);

        // Every output is read when its frame changed and its own OCR is due (Dec 7: before, only the output the
        // foreground window is on). The foreground window's output also reads sooner after a settled title.
        let fg_here = fg.and_then(|f| frame.map_rect(f.rect).map(|r| (f, r)));
        let since = now - self.last_ocr.get(i).copied().unwrap_or(0);
        let (title_ms, every_ms) = (self.pipeline.ocr_title_ms, self.pipeline.ocr_interval_ms);
        let due = new_frame && ((fg_here.is_some() && self.title_settled && since >= title_ms) || since >= every_ms);
        if due && let Some(ocr) = &self.ocr {
            let level = ocr_level(w, h, ocr.max_dimension());
            let started = Instant::now();
            if let Ok(big) = self.capture.as_mut()?.read(i, level, false) {
                if let Some(at) = self.last_ocr.get_mut(i) {
                    *at = now;
                }
                if fg_here.is_some() {
                    self.ocr_title = self.last_title;
                }
                self.stats.ocr_runs += 1;
                let lines = ocr.lines(&big);
                self.stats.ocr_ms += started.elapsed().as_secs_f64() * 1000.0;
                if let Ok(lines) = lines {
                    let text = lines.iter().map(|l| l.text.as_str()).collect::<Vec<_>>().join(" ");
                    // Only a browser's address bar: elsewhere the pattern catches file names and email addresses. Android
                    // reads the bar itself; Windows looks for it in the text near the top of a browser window.
                    if let Some((f, _)) = fg_here {
                        if let Some(address) = &f.address {
                            found.source = domain(&address.to_lowercase()).map(str::to_string);
                        } else if is_browser(&f.app) {
                            found.source = address_bar_domain(&lines, &big, f);
                        }
                    }
                    found.word = keyword_match(&text, found.source.as_deref(), &self.keywords);
                    if test_mode && test_text_hit(&text) {
                        found.test = TEST_TEXT_SCORE;
                    }
                }
            }
        }
        if self.keep_frames {
            if self.kept.len() <= i {
                self.kept.resize_with(i + 1, || None);
            }
            self.kept[i] = Some(frame);
        }
        Some(found)
    }

    /// Scores this output's photo regions into `best` (`frame` is the mip level `ml` readback). A region that needs a
    /// closer look is copied and queued instead, and counts once Freepik has seen it (`work_pending`). True when new
    /// regions were left for a later tick.
    fn image_score(
        &mut self,
        i: usize,
        frame: &Frame,
        fg: Option<&Foreground>,
        ml: u32,
        now: i64,
        best: &mut Best,
    ) -> bool {
        let stride = frame.stride();
        // (region, from the window pass)
        let mut regions: Vec<(Rect, bool)> =
            photo_regions(&frame.data, frame.width, frame.height, stride).into_iter().map(|r| (r, false)).collect();
        let window_ms = self.pipeline.window_check_ms;
        if regions.is_empty()
            && window_ms > 0
            && now - self.last_window_pass >= window_ms
            && let Some(r) = fg.and_then(|f| frame.map_rect(f.rect))
        {
            self.last_window_pass = now;
            self.stats.window_passes += 1;
            regions.push((r, true));
        }

        let mut fresh = 0;
        let mut left = false;
        for (r, window) in regions {
            let hash =
                dhash_bgra(&frame.data[r.1 as usize * stride + r.0 as usize * 4..], r.2 as usize, r.3 as usize, stride);
            // A window pass isn't a photo: flat windows hash alike, so it never uses or fills the cache.
            let available = self.closer_available();
            // The spot the region is at now: its stand-in, if live, applies to a hit as to a fresh region there.
            let live = seen::live(&self.slots, (i, r), available, now);
            // A hit to be asked about again (`seen::on_hit`): what it counts as if that can't happen this tick.
            let mut reask: Option<(Stage1, Scored)> = None;
            if !window && let Some(e) = self.seen.hit(hash, now) {
                let e = *e;
                let model = self.stage2_kind;
                let hit = seen::on_hit(&self.cuts, &e, live, available, fresh < STAGE1_PER_TICK);
                // A re-ask runs Marqo again, so it counts as a scored region, not a hit.
                self.stats.seen_hits += (hit != Hit::Reask) as u64;
                match hit {
                    // Not final: its closer look is queued.
                    Hit::Wait => continue,
                    Hit::Count(s) => {
                        let j = self.judge(e.stage1, e.rungs, s);
                        let overruled = j.scored.overruled;
                        let why = format!(
                            "{}{}{}",
                            image_why(e.stage1, e.closer, model, overruled),
                            stand_in_note(overruled, e.closer),
                            j.label()
                        );
                        let looked = Looked { screen: i, stage1: e.stage1, closer: e.closer, verdict: j.verdict };
                        best.raise_looked(j, looked, why);
                        continue;
                    }
                    // A final entry with no verdict whose add-on flags, with no stand-in where it is now: through the
                    // fresh path, so a look is queued (once, `Seen::reask`).
                    Hit::Reask => reask = Some((e.stage1, seen::counts(&self.cuts, e.stage1, None, live))),
                    // No fresh look can start this tick: it reports nothing, and the frame is read again.
                    Hit::Later => {
                        left = true;
                        continue;
                    }
                }
            }
            if fresh == STAGE1_PER_TICK {
                left = true;
                continue;
            }
            fresh += 1;
            let Some(p) = self.stage1(i, r, ml) else {
                // Marqo can't run: a hit being asked about again counts as it did.
                if let Some((stage1, s)) = reask {
                    let model = self.stage2_kind;
                    best.raise(Some(i), s.score, || image_why(stage1, None, model, s.overruled), s.context);
                }
                continue;
            };
            self.stats.regions_scored += 1;
            let key = (!window).then_some(hash);
            // The spot's overruling verdict, if live, stands in for the add-on: no look for it, and its part counts 0.
            let alone = seen::counts(&self.cuts, p, None, live);
            // On a video every tick is a new region. In Flags mode the skin cue alone (weak: faces, a beach,
            // parchment) waits out the spot's backoff while the closer look keeps finding it neutral; Marqo's cue
            // waits only once the spot has been confirmed urgent (since another confirmation reports nothing new
            // within the episode), or always when `backoff_marqo_hits` is on. Always mode looks at every new region.
            // The add-on's cue (beta.11) never waits on the neutral back-off: its flag counts unless Freepik looks.
            // The budget caps it, and while the spot's overruling verdict is live (30 s) it asks for no look at all.
            let pipe = self.pipeline;
            let skin = if pipe.mode == Stage2Mode::Flags || pipe.log_regions {
                skin_fraction(&frame.data, stride, r)
            } else {
                0.0
            };
            let cue = match pipe.mode {
                _ if self.stage2_failed.is_some() => None,
                Stage2Mode::Off => None,
                Stage2Mode::Always => Some(if window { Cue::Window } else { Cue::Always }),
                Stage2Mode::Flags => {
                    let slots = &mut self.slots;
                    pipe.flag_cue(p, skin, &self.cuts, live, |strong| slots.allow(i, r, strong, now)).map(|c| match c {
                        // The add-on's cue counts as its own, on a window pass too.
                        FlagCue::Vision => Cue::Vision,
                        _ if window => Cue::Window,
                        FlagCue::Marqo => Cue::Marqo,
                        FlagCue::Skin => Cue::Skin,
                    })
                }
            };
            // The copy is read back only when a closer look is wanted.
            let snapshot = if cue.is_some() { self.snapshot(i, r, ml) } else { None };
            // Remembered before it's queued: queueing can settle this very copy (a full queue), and the settled result
            // must be the one the cache keeps (`Seen::remember`: final over a placeholder in either order).
            let kept = matches!((cue, &snapshot), (Some(_), Some(_)));
            if let Some(h) = key {
                if reask.is_some() {
                    self.seen.reask(h, kept);
                }
                self.seen.remember(&self.cuts, h, p, None, !kept, now);
            }
            if let (Some(cue), Some((input, edge))) = (cue, snapshot) {
                self.slots.queued(i, r, now);
                self.queue_closer(Pending { hash: key, slot: (i, r), stage1: p, input, edge, cue, skin }, now, best);
            } else {
                self.stats.stand_ins += alone.overruled.is_some() as u64;
                let model = self.stage2_kind;
                if pipe.log_regions {
                    P::log(format!(
                        "{}{}",
                        region_line(p, None, model, skin, None, &alone),
                        stand_in_note(alone.overruled, None)
                    ));
                }
                let why = || {
                    format!("{}{}", image_why(p, None, model, alone.overruled), stand_in_note(alone.overruled, None))
                };
                best.raise(Some(i), alone.score, why, alone.context);
            }
        }
        left
    }

    /// Region `r` (in the level-`ml` frame) copied at the closer-look model's input size, from the mip level that
    /// leaves it 1–2x that size; with that size.
    fn snapshot(&mut self, i: usize, r: Rect, ml: u32) -> Option<(Vec<u8>, u32)> {
        let n = self.stage2_kind.size();
        let levels = self.capture.as_ref()?.levels(i)?;
        let edge0 = (r.2.max(r.3) as u64) << ml;
        let level = region_level(edge0.min(u32::MAX as u64) as u32, n, levels);
        let detail = self.capture.as_mut()?.read_region(i, level, rect_at_level(r, ml, level)).ok()?;
        Some((squash_bgra(&detail.data, detail.stride(), (0, 0, detail.width, detail.height), n as usize), n))
    }

    fn queue_closer(&mut self, c: Pending, now: i64, best: &mut Best) {
        if c.hash.is_some() && self.pending.iter().any(|p| p.hash == c.hash) {
            return;
        }
        self.pending.push(c);
        if self.pending.len() > CLOSER_MAX
            && let Some(least) = (0..self.pending.len())
                .min_by(|&a, &b| self.pending[a].stage1.marqo.total_cmp(&self.pending[b].stage1.marqo))
        {
            let p = self.pending.remove(least);
            self.settle(&p, Skip::QueueFull, now, best);
        }
    }

    /// A queued region that won't get its closer look counts as one without a verdict (`core::seen::settled`): Marqo
    /// alone, and the add-on as before, except that a copy dropped from a full queue at a spot whose overruling
    /// verdict is live (30 s) counts the add-on 0 (`stand-in=1`). When that removed the add-on's flag the spot's
    /// back-off stays as the last look left it (`Slots::settled`); otherwise the skip is recorded as before.
    fn settle(&mut self, p: &Pending, why: Skip, now: i64, best: &mut Best) {
        let live = seen::live(&self.slots, p.slot, self.closer_available(), now);
        let alone = seen::settled(&self.cuts, p.stage1, why, live);
        if let Some(h) = p.hash {
            self.seen.remember(&self.cuts, h, p.stage1, None, true, now);
        }
        self.stats.closer_skipped += 1;
        let stood_in = alone.overruled.is_some();
        self.stats.stand_ins += stood_in as u64;
        // Only when the add-on's part was actually stood in for does the spot's back-off stay as it was.
        if stood_in {
            self.slots.settled(p.slot.0, p.slot.1, now);
        } else {
            self.slots.record(p.slot.0, p.slot.1, alone.score, self.cuts.thresholds.urgent, now);
        }
        let model = self.stage2_kind;
        let skipped = format!(" closer-look=skipped{}", stand_in_note(alone.overruled, None));
        if self.pipeline.log_regions {
            P::log(format!("{}{skipped}", region_line(p.stage1, None, model, p.skin, Some(p.cue), &alone)));
        }
        best.raise(
            Some(p.slot.0),
            alone.score,
            || format!("{}{skipped}", image_why(p.stage1, None, model, alone.overruled)),
            alone.context,
        );
    }

    /// Whether a closer look can give a verdict now: not switched off, and the model not failed. Without one no
    /// spot's stand-in applies, and the add-on counts as it did before beta.11.
    fn closer_available(&self) -> bool {
        self.pipeline.mode != Stage2Mode::Off && self.stage2_failed.is_none()
    }

    /// Closer looks within the stage-2 budget, most suspicious first; the rest wait for a later tick. If Freepik can't
    /// load, everything queued counts on Marqo alone.
    fn work_pending(&mut self, now: i64, best: &mut Best) {
        self.pending.sort_by(|a, b| b.stage1.marqo.total_cmp(&a.stage1.marqo));
        let on = self.pipeline.mode != Stage2Mode::Off;
        while !self.pending.is_empty() && self.stage2_failed.is_none() && on {
            if self.stage2_this_tick >= self.stage2_per_tick || self.stage2_times.len() >= self.pipeline.per_minute {
                return;
            }
            // Counted as attempted, so a model that keeps failing to run can't use more than the budget.
            self.stage2_this_tick += 1;
            self.stage2_times.push(now);
            let p = self.pending.remove(0);
            match self.closer_look(&p.input, p.edge) {
                Some((q, rungs)) => {
                    self.stats.stage2_runs += 1;
                    match p.cue {
                        Cue::Marqo => self.stats.cue_marqo += 1,
                        Cue::Skin => self.stats.cue_skin += 1,
                        Cue::Window => self.stats.cue_window += 1,
                        Cue::Always => self.stats.cue_always += 1,
                        Cue::Vision => self.stats.cue_vision += 1,
                    }
                    let j = self.judge(p.stage1, rungs, self.cuts.scored(p.stage1, Some(q), false));
                    let s = &j.scored;
                    self.stats.overruled += s.overruled.is_some() as u64;
                    if let Some(h) = p.hash {
                        self.seen.remember(&self.cuts, h, p.stage1, Some(q), true, now);
                        if let Some(rungs) = rungs {
                            self.seen.remember_rungs(h, q, rungs);
                        }
                    }
                    self.slots.record(p.slot.0, p.slot.1, s.score, self.cuts.thresholds.urgent, now);
                    // With the add-on flagging, Freepik's verdict starts or ends the spot's 30 s stand-in; with it quiet
                    // the look says nothing about it (`Slots::verdict`).
                    let flagging = self.cuts.vision_part(p.stage1).0 > 0.0;
                    self.slots.verdict(p.slot.0, p.slot.1, flagging, self.cuts.overrules(Some(q)), now);
                    let model = self.stage2_kind;
                    if self.pipeline.log_regions {
                        P::log(region_line(p.stage1, Some(q), model, p.skin, Some(p.cue), s) + &j.label());
                    }
                    let why = image_why(p.stage1, Some(q), model, s.overruled) + &j.label();
                    if j.dropped.is_some() {
                        P::log(format!("head-dropped {why}"));
                    }
                    let looked = Looked { screen: p.slot.0, stage1: p.stage1, closer: Some(q), verdict: j.verdict };
                    best.raise_looked(j, looked, why);
                }
                None => self.settle(&p, Skip::NoModel, now, best),
            }
        }
        for p in std::mem::take(&mut self.pending) {
            self.settle(&p, Skip::NoModel, now, best);
        }
    }

    /// Freepik's [neutral, low, medium, high] for a queued copy, and the head's six probabilities when there is a head
    /// and this Freepik outputs its features (after the four). `None` when it can't load or run.
    fn closer_look(&mut self, input: &[u8], edge: u32) -> Option<([f32; 4], Option<[f32; RUNGS]>)> {
        let kind = self.stage2_kind;
        // Load (or learn it can't load) before timing the run.
        self.model(kind)?;
        let started = Instant::now();
        let out = self.model(kind)?.probs(input, edge as usize * 4, (0, 0, edge, edge));
        self.stats.stage2_ms += started.elapsed().as_secs_f64() * 1000.0;
        match out {
            Ok(p) => {
                let head = self.head.as_ref().filter(|_| kind == Kind::Freepik);
                let rungs = head.and_then(|h| h.rungs(p.get(4..)?));
                Some((kind.quad(&p)?, rungs))
            }
            Err(e) => {
                P::log(format!("model-run-failed {} {}", kind.key(), e.chars().take(120).collect::<String>()));
                None
            }
        }
    }

    /// Marqo's P(nsfw) for region `r` (in the level-`ml` frame), and its soulair-vision add-on's outputs when the model
    /// has it and the pipeline uses it, read from the mip level that leaves it 1–2x the model's input. Nothing is read
    /// back when the model can't run.
    fn stage1(&mut self, i: usize, r: Rect, ml: u32) -> Option<Stage1> {
        if self.marqo_failed.is_some() {
            return None;
        }
        let levels = self.capture.as_ref()?.levels(i)?;
        let edge0 = (r.2.max(r.3) as u64) << ml;
        let level = region_level(edge0.min(u32::MAX as u64) as u32, Kind::Marqo.size(), levels);
        let rect = rect_at_level(r, ml, level);
        // Load (or learn it can't load) before reading anything back.
        self.model(Kind::Marqo)?;
        let started = Instant::now();
        let detail = self.capture.as_mut()?.read_region(i, level, rect).ok()?;
        let crop = (0, 0, detail.width, detail.height);
        let out = self.model(Kind::Marqo)?.probs(&detail.data, detail.stride(), crop);
        self.stats.marqo_ms += started.elapsed().as_secs_f64() * 1000.0;
        match out {
            Ok(p) => {
                Stage1::from_outputs(&p).map(|s| Stage1 { head: s.head.filter(|_| self.pipeline.suggestive_head), ..s })
            }
            Err(e) => {
                P::log(format!("model-run-failed Marqo {}", e.chars().take(120).collect::<String>()));
                None
            }
        }
    }
}

struct Found {
    test: f64,
    source: Option<String>,
    word: Option<KeywordMatch>,
}

/// What one tick found.
pub struct Tick {
    pub events: Vec<OutgoingEvent>,
    /// Put up the warning: `Some(false)` for real content at or above urgent, `Some(true)` for a test hit.
    pub warn: Option<bool>,
    /// A picture or video at or above urgent on this scan, before the two-captures rule (`Some(true)`: a test hit),
    /// for Sunshine Shield, which goes up before the second look. Keywords alone never set it.
    pub urgent_seen: Option<bool>,
    /// The score before the two-captures rule, and whether the screen changed: Sunshine Shield watches both behind its
    /// cover to tell when the content has passed.
    pub raw: f64,
    pub changed: bool,
    pub sexual: f64,
    /// A capture was held for a second one: scan again in `confirm::RECHECK_MS`, not at the next interval.
    pub recheck: bool,
    /// Upload flagged captures (`Scanner::keep_frames`): the last readback of the output that was flagged, with its
    /// index, when the scan reached the review level, and its scores. Empty otherwise.
    pub shots: Vec<(usize, Frame)>,
    pub shot_meta: Map<String, Value>,
}

/// A domain on a line in the top fifth of the foreground window: the address bar of a browser.
fn address_bar_domain(lines: &[Line], frame: &Frame, fg: &Foreground) -> Option<String> {
    let (x, y, w, h) = frame.map_rect(fg.rect)?;
    let bottom = y as f32 + h as f32 * SOURCE_TOP_FRACTION as f32;
    lines
        .iter()
        .filter(|l| l.y >= y as f32 && l.y <= bottom && l.x >= x as f32 && l.x <= (x + w) as f32)
        .find_map(|l| domain(&l.text).map(str::to_string))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scored(score: f64, overruled: Option<f64>) -> Scored {
        Scored { score, context: Context::default(), overruled }
    }

    #[test]
    fn a_region_line_holds_numbers_only() {
        let s = Stage1 { marqo: 0.14, head: Some([0.81, 0.02, 0.10]) };
        assert_eq!(
            region_line(s, Some([0.93, 0.05, 0.01, 0.01]), Kind::Freepik, 0.12, Some(Cue::Marqo), &scored(0.123, None)),
            "region marqo=0.14 soulair-vision=0.81/0.02/0.10 freepik=0.93/0.05/0.01/0.01 skin=0.12 cue=marqo score=0.12"
        );
        let plain = Stage1 { marqo: 0.05, head: None };
        assert_eq!(
            region_line(plain, None, Kind::Freepik, 0.0, None, &scored(0.04, None)),
            "region marqo=0.05 skin=0.00 cue=none score=0.04"
        );
        // beta.11: what Freepik's neutral removed, and the add-on's own cue.
        let neutral = Some([0.99, 0.01, 0.0, 0.0]);
        assert_eq!(
            region_line(s, neutral, Kind::Freepik, 0.1, Some(Cue::Vision), &scored(0.0, Some(0.811))),
            "region marqo=0.14 soulair-vision=0.81/0.02/0.10 freepik=0.99/0.01/0.00/0.00 overruled=0.81 skin=0.10 \
             cue=soulair-vision score=0.00"
        );
        assert_eq!(
            image_why(s, None, Kind::Freepik, Some(0.8)),
            "image marqo=0.14 soulair-vision=0.81/0.02/0.10 overruled=0.80"
        );
    }

    /// One screen that always shows the same photo, a Marqo at 0.70 and a Freepik at 0.85 that outputs two features.
    struct Fake;
    thread_local! {
        /// The photo is on a second screen; the first is blank.
        static TWO_SCREENS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    }
    impl Screen for Fake {
        fn len(&self) -> usize {
            1 + TWO_SCREENS.get() as usize
        }
        fn healthy(&self) -> usize {
            self.len()
        }
        fn grab(&mut self, _: usize) -> Grab {
            Grab::Changed
        }
        fn size(&self, _: usize) -> Option<(u32, u32)> {
            Some((480, 360))
        }
        fn levels(&self, _: usize) -> Option<u32> {
            Some(1)
        }
        fn read(&mut self, i: usize, _: u32, _: bool) -> Result<Frame, String> {
            let (w, h, mut seed) = (480u32, 360u32, 7u32);
            let mut data = vec![255u8; (w * h * 4) as usize];
            let desktop = crate::core::screen::Bounds { left: 0, top: 0, right: w as i32, bottom: h as i32 };
            if i + 1 < self.len() {
                return Ok(Frame { width: w, height: h, data, desktop });
            }
            for (i, b) in data.iter_mut().enumerate().filter(|(i, _)| i % 4 != 3) {
                let (x, y) = (i as u32 / 4 % w, i as u32 / 4 / w);
                if (180..420).contains(&x) && (40..300).contains(&y) {
                    seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12345);
                    *b = (seed >> 16) as u8;
                }
            }
            Ok(Frame { width: w, height: h, data, desktop })
        }
        fn read_region(&mut self, i: usize, level: u32, r: Rect) -> Result<Frame, String> {
            let f = self.read(i, level, false)?;
            Ok(Frame { width: r.2, height: r.3, data: f.data[..(r.2 * r.3 * 4) as usize].to_vec(), desktop: f.desktop })
        }
        fn release_buffers(&mut self) {}
    }
    impl Reader for Fake {
        fn max_dimension(&self) -> u32 {
            1000
        }
        fn language(&self) -> String {
            String::new()
        }
        fn lines(&self, _: &Frame) -> Result<Vec<Line>, String> {
            Ok(Vec::new())
        }
    }
    struct FakeModel(Kind);
    impl Classifier for FakeModel {
        fn probs(&mut self, _: &[u8], _: usize, _: Rect) -> Result<Vec<f32>, String> {
            Ok(if self.0 == Kind::Marqo { vec![0.7, 0.3] } else { vec![0.1, 0.05, 0.35, 0.5, 1.5, 0.25] })
        }
    }
    impl Platform for Fake {
        type Screen = Fake;
        type Reader = Fake;
        type Model = FakeModel;
        const NO_READER: &'static str = "off";
        fn screen() -> Result<Fake, String> {
            Ok(Fake)
        }
        fn reader() -> Option<Fake> {
            None
        }
        fn foreground() -> Option<Foreground> {
            None
        }
        fn load(kind: Kind, _: &std::path::Path) -> Result<FakeModel, String> {
            Ok(FakeModel(kind))
        }
        fn bundled(kind: Kind) -> std::path::PathBuf {
            kind.file().into()
        }
        fn log(_: impl AsRef<str>) {}
    }

    /// Two ticks (the second finds the photo in the cache), with the head at `cut` and its veto on or off.
    fn run(cut: Option<f64>, veto: bool) -> (Scanner<Fake>, Tick, Tick) {
        let mut s = Scanner::<Fake>::new();
        s.keep_frames = true;
        if let Some(cut) = cut {
            let path = std::env::temp_dir().join(format!("sunshine-{}-{cut}-{veto}.head", std::process::id()));
            std::fs::write(&path, crate::core::head::tests::sample(cut)).unwrap();
            s.set_head(Some(path.clone()));
            let _ = std::fs::remove_file(path);
        }
        let medium = Thresholds { digest: 0.60, urgent: 0.90 };
        let developer = crate::core::state::Developer { head_veto: Some(veto), ..Default::default() };
        let e = Effective::new(None, medium, &developer);
        let first = s.tick(&e, false);
        let second = s.tick(&e, false);
        (s, first, second)
    }

    #[test]
    fn only_the_flagged_screen_is_uploaded() {
        TWO_SCREENS.set(true);
        // A flag, and one the head dropped: the photo's screen alone, though both were read.
        for (cut, veto) in [(None, false), (Some(0.5), true)] {
            let (s, first, _) = run(cut, veto);
            assert_eq!(s.kept.iter().flatten().count(), 2);
            assert_eq!(first.shots.iter().map(|(i, _)| *i).collect::<Vec<_>>(), [1]);
            assert!(first.shots[0].1.data.iter().any(|&b| b != 255), "the photo, not the blank screen");
        }
    }

    #[test]
    fn the_head_logs_and_only_the_veto_drops() {
        // No head: as before, and no head fields.
        let (s, plain, again) = run(None, true);
        assert!((plain.raw - 0.85).abs() < 1e-6 && again.raw == plain.raw);
        assert_eq!(s.stats.head, "none");
        assert!(!s.flag_why.contains("head=") && !plain.shot_meta.contains_key("head_says"));
        // It disagrees, but only logs: the same score, with its verdict in the log line and the upload.
        let (s, first, again) = run(Some(0.5), false);
        assert_eq!((first.raw, again.raw), (plain.raw, plain.raw));
        assert!(s.flag_why.contains(" head-says=drop") && !s.flag_why.contains("dropped="), "{}", s.flag_why);
        assert_eq!(first.shot_meta["head_says"], "drop");
        assert_eq!(first.shot_meta["stage2"], "0.100/0.050/0.350/0.500");
        assert!((first.shot_meta["marqo"].as_f64().unwrap() - 0.7).abs() < 1e-6);
        // The veto on: nothing to report, on the cached second look too, and the upload says what was dropped.
        let (_, first, again) = run(Some(0.5), true);
        assert_eq!((first.raw, first.sexual, again.raw), (0.0, 0.0, 0.0));
        assert!(first.events.is_empty() && !first.recheck && !first.shots.is_empty());
        assert!((first.shot_meta["head_dropped"].as_f64().unwrap() - 0.85).abs() < 1e-6);
        // It agrees: the flag stays.
        let (s, first, _) = run(Some(0.25), true);
        assert_eq!(first.raw, plain.raw);
        assert!(s.flag_why.contains(" head-says=keep"));
    }
}
