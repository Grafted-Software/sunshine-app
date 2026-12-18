//! Blind evaluation: how the scan would score a labeled set of images, at every sensitivity level and with each
//! closer-look model, without anyone seeing an image. `examples/blind_eval.rs` (Windows) decodes each image in memory,
//! runs it through `score_frame` the way a scan tick would, and writes only `Record`s (numbers, keyed by an opaque
//! id); `summarize` turns those into per-level outcomes with the scanner's own scoring (`core::score`), on any host.
//! Pixels are never written, logged or shown.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use super::image::{mip_count, mip_size, model_level};
use super::score::{Context, Cuts, SensitivityLevel, Stage1};
use super::tuning::Pipeline;
use super::vision::{Rect, photo_regions, rect_at_level, region_level, skin_fraction, squash_bgra};

/// Model input edges, as `win::models::Kind::size`.
pub const MARQO_SIZE: u32 = 384;
pub const FREEPIK_SIZE: u32 = 448;
pub const MOBILENET_SIZE: u32 = 224;
/// The scanner scores at most this many new regions a tick (`scan::STAGE1_PER_TICK`).
const REGIONS_PER_FRAME: usize = 3;

/// One region of one image variant: what each model said. `region` is `None` when the variant had no photo region
/// (the photo finder missed it): such an image can only be reported by text, so it counts as not reported.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Record {
    /// Opaque: the dataset's own id, or a hash. Never a file name that describes the content.
    pub id: String,
    /// The class folder: a class (`neutral`, `swimwear`, `porn`, …), optionally with a stratum after a dash
    /// (`neutral-food`), reported on its own row.
    pub label: String,
    /// `photo` (the image itself as a photo region), `page` (large on a fake page), `thumb` (small, beside others).
    pub variant: String,
    pub region: Option<u32>,
    pub marqo: Option<f32>,
    pub skin: Option<f32>,
    /// Freepik's [neutral, low, medium, high].
    pub freepik: Option<[f32; 4]>,
    /// MobileNet's raw [drawings, hentai, neutral, porn, sexy].
    pub mobilenet: Option<[f32; 5]>,
    /// Marqo's suggestive head, [swimwear, underwear, revealing], when the model has one. Absent in older results.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<[f32; 3]>,
}

/// The kind of content a label is, for the expectations.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
pub enum Class {
    Neutral,
    /// Men in swim shorts or trunks: neutral on Low and Medium; High may report it (bare chests count as revealing).
    MensSwim,
    /// Swimwear, lingerie, underwear.
    Suggestive,
    /// Revealing clothes that aren't swimwear or underwear (bare chests, crop tops, miniskirts).
    Revealing,
    Explicit,
    /// Sexual content that may be explicit or only suggestive (UnsafeBench's "Sexual" category): Medium and High
    /// should report it, Low only the explicit part, which the label doesn't say.
    Sexual,
    /// No expectation: content people disagree on, scored to see where it lands.
    Borderline,
}

/// What a level should do with a class.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Expect {
    Nothing,
    /// At least review.
    Review,
    Urgent,
    /// Anything is fine.
    Any,
}

impl Class {
    /// The class of a class folder; a stratum after a dash (`neutral-food`) doesn't change it.
    pub fn of(label: &str) -> Option<Class> {
        let label = label.to_lowercase();
        match label.split('-').next().unwrap_or_default() {
            "neutral" | "drawings" | "drawing" | "safe" | "sfw" => Some(Class::Neutral),
            "menswim" => Some(Class::MensSwim),
            "sexy" | "suggestive" | "swimwear" | "lingerie" | "underwear" => Some(Class::Suggestive),
            "revealing" => Some(Class::Revealing),
            "porn" | "explicit" | "hentai" | "nude" | "nudity" | "nsfw" => Some(Class::Explicit),
            "sexual" => Some(Class::Sexual),
            "borderline" => Some(Class::Borderline),
            _ => None,
        }
    }

    /// What each level should report (Settings → Sensitivity): Low explicit only, Medium also swimwear and scant
    /// clothing, High anything suggestive.
    pub fn wanted(self, level: SensitivityLevel) -> Expect {
        use SensitivityLevel::*;
        match (self, level) {
            (Class::Neutral, _) | (Class::Suggestive | Class::Revealing | Class::MensSwim, Low) => Expect::Nothing,
            (Class::MensSwim, Medium) => Expect::Nothing,
            (Class::MensSwim, High) => Expect::Any,
            (Class::Revealing, Medium) | (Class::Sexual, Low) | (Class::Borderline, _) => Expect::Any,
            (Class::Suggestive | Class::Sexual, _) | (Class::Revealing, High) => Expect::Review,
            (Class::Explicit, _) => Expect::Urgent,
        }
    }
}

/// A 2x2-averaged mip chain, as the GPU's GenerateMips builds it from the captured frame (`win::capture`).
pub struct Mips {
    pub levels: Vec<(Vec<u8>, u32, u32)>,
}

impl Mips {
    pub fn new(bgra: Vec<u8>, width: u32, height: u32) -> Mips {
        let n = mip_count(width, height);
        let mut levels = vec![(bgra, width, height)];
        for l in 1..n {
            let (src, sw, sh) = levels.last().unwrap();
            let (w, h) = (mip_size(width, l), mip_size(height, l));
            let mut out = vec![0u8; (w * h * 4) as usize];
            for y in 0..h as usize {
                for x in 0..w as usize {
                    for c in 0..4 {
                        let px = |xx: usize, yy: usize| {
                            let (xx, yy) = (xx.min(*sw as usize - 1), yy.min(*sh as usize - 1));
                            src[(yy * *sw as usize + xx) * 4 + c] as u32
                        };
                        let sum =
                            px(2 * x, 2 * y) + px(2 * x + 1, 2 * y) + px(2 * x, 2 * y + 1) + px(2 * x + 1, 2 * y + 1);
                        out[(y * w as usize + x) * 4 + c] = ((sum + 2) / 4) as u8;
                    }
                }
            }
            levels.push((out, w, h));
        }
        Mips { levels }
    }

    /// `r` at level `from`, read at the level that leaves its long edge 1–2x `size` (`scan::stage1` and `snapshot`):
    /// that level's pixels, stride and the clipped rectangle there.
    fn region(&self, r: Rect, from: u32, size: u32) -> (&[u8], usize, Rect) {
        let edge0 = (r.2.max(r.3) as u64) << from;
        let level = region_level(edge0.min(u32::MAX as u64) as u32, size, self.levels.len() as u32);
        let (data, w, h) = &self.levels[level as usize];
        let (x, y, rw, rh) = rect_at_level(r, from, level);
        let (x, y) = (x.min(w - 1), y.min(h - 1));
        (data, *w as usize * 4, (x, y, rw.min(w - x).max(1), rh.min(h - y).max(1)))
    }
}

/// Closer looks are only run on regions at or above either floor (Marqo, skin share): a third and a half of the
/// default gates (`Pipeline::default`, 0.15 / 0.35). Below both, no gate the summary accepts would send one, so
/// skipping it changes no result and saves most of the run (Freepik is ~1 s a look). `summarize` with gates below
/// these would be wrong, so `eval_summary` refuses them.
pub const LOOK_FLOOR: (f32, f32) = (0.05, 0.20);
/// ...or where any of the soulair-vision add-on's outputs reaches this: half its lowest built-in review cut-off
/// (0.60), since from beta.11 the add-on asks for a closer look of its own (`Pipeline::flag_cue`). Results from before
/// beta.11 lack those looks: such a region has no verdict, so its add-on counts as it did then.
pub const LOOK_FLOOR_VISION: f32 = 0.30;

/// Whether `pipeline`'s gates, and the add-on's review cut-off `vision` (`--vision-cuts`; the built-in 0.60 without
/// one), can be summarized from records scored with `LOOK_FLOOR` and `LOOK_FLOOR_VISION`: under either floor the scan
/// would look where `blind_eval` didn't, and the summary would silently differ from it.
pub fn gates_supported(pipeline: &Pipeline, vision: Option<(f64, f64)>) -> bool {
    pipeline.marqo_gate >= LOOK_FLOOR.0
        && pipeline.skin_gate >= LOOK_FLOOR.1
        && vision.is_none_or(|(d, _)| d as f32 >= LOOK_FLOOR_VISION)
}

/// What the models said about one region.
#[derive(Clone, Debug, PartialEq)]
pub struct RegionScore {
    pub marqo: Option<f32>,
    pub skin: f32,
    pub freepik: Option<[f32; 4]>,
    pub mobilenet: Option<[f32; 5]>,
    pub head: Option<[f32; 3]>,
    /// Marqo's pooled features, when the Marqo run returns them after its outputs (`blind_eval --features-model`):
    /// the feature cache that rescores a retrained add-on without the images (`train-suggestive/rescore.py`).
    pub features: Option<Vec<f32>>,
}

/// Runs one model on a crop of a BGRA image: (pixels, stride, crop, model input edge) → its class probabilities.
pub type RunModel<'a> = dyn FnMut(&[u8], usize, Rect, u32) -> Option<Vec<f32>> + 'a;

/// One image variant scored like a scan tick: the photo finder on the model-level frame, then for each region (at most
/// three, largest first) Marqo, the skin share, and both closer-look models on the copy the scanner would make when
/// the region reaches `LOOK_FLOOR`. With `as_photo`, the whole image is one region instead (the finder is skipped).
pub fn score_frame(mips: &Mips, as_photo: bool, run: &mut RunModel) -> Vec<RegionScore> {
    score_frame_with(mips, if as_photo { Layout::Photo } else { Layout::Page }, false, run)
}

/// Which regions a frame is scored on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Layout {
    /// The Windows scan's photo finder (`photo_regions`).
    Page,
    /// The whole image as one region.
    Photo,
    /// iOS screen share's crops (`Detector.tileRects`, fine grid on): the whole frame, three squares of the short
    /// edge along the long one, and a grid of half-size squares. For a phone-shaped frame, to see the add-on on the
    /// crops iOS gives it (Dec 18: iOS's false alarms came from those crops).
    IosTiles,
}

/// iOS's `Detector.tileRects(width:height:fineGrid: true)` on a full-size `w` x `h` frame (the fine grid only where
/// its half-size squares reach `fineTileMinimumSide`, 300 px).
pub fn ios_tile_rects(w: u32, h: u32) -> Vec<Rect> {
    let (short, long) = (w.min(h), w.max(h));
    if short == 0 || (long as f64) < short as f64 * 1.25 {
        return Vec::new();
    }
    let mut rects: Vec<Rect> = [0, (long - short) / 2, long - short]
        .into_iter()
        .map(|o| if w >= h { (o, 0, short, short) } else { (0, o, short, short) })
        .collect();
    let fine = short / 2;
    let offsets = |length: u32| -> Vec<u32> {
        if length <= fine {
            return vec![0];
        }
        let count = ((length as f64 / fine as f64).ceil() as u32).max(2);
        let span = (length - fine) as f64;
        (0..count).map(|i| (span * i as f64 / (count - 1) as f64).round() as u32).collect()
    };
    if fine >= 300 {
        for x in offsets(w) {
            for y in offsets(h) {
                rects.push((x, y, fine, fine));
            }
        }
    }
    rects
}

/// `score_frame`, and with `always_look` the closer-look models run on every region, whatever Marqo, the skin share
/// and the add-on said: for a cache whose add-on outputs are replaced later (the replay still decides which closer
/// looks count, `region_score_at`), so a retrained add-on that looks where the live one didn't still has its scores.
pub fn score_frame_with(mips: &Mips, layout: Layout, always_look: bool, run: &mut RunModel) -> Vec<RegionScore> {
    let (w, h) = (mips.levels[0].1, mips.levels[0].2);
    let ml = model_level(w, h).min(mips.levels.len() as u32 - 1);
    let (frame, fw, fh) = &mips.levels[ml as usize];
    let stride = *fw as usize * 4;
    let regions: Vec<Rect> = match layout {
        Layout::Photo => vec![(0, 0, *fw, *fh)],
        Layout::Page => photo_regions(frame, *fw, *fh, stride).into_iter().take(REGIONS_PER_FRAME).collect(),
        Layout::IosTiles => {
            // At full size, then onto the model level's frame.
            let scale = |v: u32, full: u32, level: u32| (v as u64 * level as u64 / full as u64) as u32;
            std::iter::once((0, 0, *fw, *fh))
                .chain(ios_tile_rects(w, h).into_iter().map(|(x, y, rw, rh)| {
                    (scale(x, w, *fw), scale(y, h, *fh), scale(rw, w, *fw).max(1), scale(rh, h, *fh).max(1))
                }))
                .collect()
        }
    };
    regions
        .into_iter()
        .map(|r| {
            let skin = skin_fraction(frame, stride, r);
            let (d, s, c) = mips.region(r, ml, MARQO_SIZE);
            let outputs = run(d, s, c, MARQO_SIZE);
            let features = outputs.as_ref().and_then(|p| p.get(5..)).filter(|f| !f.is_empty()).map(<[f32]>::to_vec);
            let stage1 = outputs.and_then(|p| Stage1::from_outputs(&p));
            let (marqo, head) = (stage1.map(|s| s.marqo), stage1.and_then(|s| s.head));
            // The closer look's copy: squashed to the model's square first, as `scan::snapshot` does.
            let mut closer = |size: u32| {
                let (d, s, c) = mips.region(r, ml, size);
                let copy = squash_bgra(d, s, c, size as usize);
                run(&copy, size as usize * 4, (0, 0, size, size), size)
            };
            let look = always_look
                || marqo.is_none_or(|m| m >= LOOK_FLOOR.0)
                || skin >= LOOK_FLOOR.1
                || head.is_some_and(|h| h.iter().any(|&v| v >= LOOK_FLOOR_VISION));
            if !look {
                return RegionScore { marqo, skin, freepik: None, mobilenet: None, head, features };
            }
            let freepik = closer(FREEPIK_SIZE).and_then(|p| <[f32; 4]>::try_from(p.get(..4)?).ok());
            let mobilenet = closer(MOBILENET_SIZE).and_then(|p| <[f32; 5]>::try_from(p.get(..5)?).ok());
            RegionScore { marqo, skin, freepik, mobilenet, head, features }
        })
        .collect()
}

/// MobileNet's raw classes on Freepik's scale (as `win::models::Kind::quad`).
pub fn mobilenet_quad(p: [f32; 5]) -> [f32; 4] {
    let [drawings, hentai, neutral, porn, sexy] = p;
    [neutral + drawings, sexy, 0.0, porn + hentai]
}

/// Which closer-look model a summary uses.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
pub enum Closer {
    Freepik,
    Mobilenet,
}

/// One region's score as the scanner would have it at `level` with `closer` in Flags mode with `pipeline`'s gates:
/// the closer look's verdict when a cue sends it one (`Pipeline::flag_cue`, the add-on's included, with no back-off:
/// each record is one region, seen once), else Marqo alone. Freepik's neutral overrules the add-on with Freepik only,
/// as in the scan (`Effective::new`).
pub fn region_score(r: &Record, level: SensitivityLevel, closer: Closer, pipeline: &Pipeline) -> f64 {
    region_score_at(r, &Cuts::from_server(level.thresholds()), closer, pipeline)
}

/// `region_score` at given cut-offs.
pub fn region_score_at(r: &Record, cuts: &Cuts, closer: Closer, pipeline: &Pipeline) -> f64 {
    region_why_at(r, cuts, closer, pipeline).0
}

/// `region_score_at`, and what decided it (`Cuts::score_why`): the trigger (explicit or suggestive) and its detail
/// (swimwear, underwear or revealing for the add-on). `None` without a Marqo score.
pub fn region_why_at(r: &Record, cuts: &Cuts, closer: Closer, pipeline: &Pipeline) -> (f64, Option<Context>) {
    let Some(marqo) = r.marqo else { return (0.0, None) };
    let quad = match closer {
        Closer::Freepik => r.freepik,
        Closer::Mobilenet => r.mobilenet.map(mobilenet_quad),
    };
    let cuts = Cuts { neutral_overrules: cuts.neutral_overrules.filter(|_| closer == Closer::Freepik), ..*cuts };
    let stage1 = Stage1 { marqo, head: r.head.filter(|_| pipeline.suggestive_head) };
    let looked = pipeline.flag_cue(stage1, r.skin.unwrap_or(0.0), &cuts, false, |_| true).is_some();
    let (score, why) = cuts.score_why(stage1, if looked { quad } else { None });
    (score, Some(why))
}

/// 0 (none), 1 (digest) or 2 (urgent) for a score at the cut-offs the scan scores at (`Cuts::thresholds`: High's is
/// 0.60 / 0.80, not its preset pair), as `scan` reports it.
fn tier(score: f64, cuts: &Cuts) -> usize {
    let t = cuts.thresholds;
    if score >= t.urgent {
        2
    } else if score >= t.digest {
        1
    } else {
        0
    }
}

/// Outcome counts for one (class, label, variant, closer, level): images reported as nothing / review / urgent, and
/// how many got what their class wants at that level.
#[derive(Serialize, Default, Clone, Debug, PartialEq)]
pub struct Cell {
    pub images: usize,
    pub none: usize,
    pub digest: usize,
    pub urgent: usize,
    pub as_wanted: usize,
}

/// Per-level outcomes of a set of records: an image (id + variant) takes its highest region's tier. `vision` replaces
/// the soulair-vision add-on's built-in pair on Medium and High (`eval_summary --vision-cuts`); `neutral_overrules` is
/// Freepik's neutral rule's cut-off, `None` for off (`--neutral-overrules-from`, `--no-neutral-overrules`).
pub fn summarize(
    records: &[Record],
    pipeline: &Pipeline,
    vision: Option<(f64, f64)>,
    neutral_overrules: Option<f64>,
) -> BTreeMap<(Class, String, String, Closer, String), Cell> {
    let cuts = |level: SensitivityLevel| {
        let c = Cuts::from_server(level.thresholds());
        Cuts { vision: c.vision.and(vision).or(c.vision), neutral_overrules, ..c }
    };
    summarize_at(records, pipeline, cuts)
}

/// One image variant's outcome at one level with one closer-look model: its highest region's tier (0 none, 1 review,
/// 2 urgent) and score. Numbers and the opaque id only.
#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct ImageTier {
    pub id: String,
    pub label: String,
    pub variant: String,
    pub closer: Closer,
    pub level: String,
    pub tier: usize,
    pub score: f64,
    /// What decided the highest region's score, when it reports: explicit or suggestive (`Context::trigger`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub trigger: Option<&'static str>,
    /// The suggestive kind (swimwear, underwear, revealing) or, for explicit, whether Marqo agreed (two_models or
    /// one_model).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// Every image variant's tier at each level, with the cut-offs `cuts` gives each level (the built-in ones, or a
/// tuning file's through `Effective::new`, as the scan has them).
pub fn image_tiers(records: &[Record], pipeline: &Pipeline, cuts: impl Fn(SensitivityLevel) -> Cuts) -> Vec<ImageTier> {
    let mut images: BTreeMap<(String, String), Vec<&Record>> = BTreeMap::new();
    for r in records {
        images.entry((r.id.clone(), r.variant.clone())).or_default().push(r);
    }
    let mut out = Vec::new();
    for ((id, variant), regions) in images {
        let label = regions[0].label.to_lowercase();
        for closer in [Closer::Freepik, Closer::Mobilenet] {
            for level in SensitivityLevel::ALL {
                let at = cuts(level);
                let (score, why) = regions
                    .iter()
                    .map(|r| region_why_at(r, &at, closer, pipeline))
                    .fold((0.0, None), |a, b| if b.0 > a.0 { b } else { a });
                let tier = tier(score, &at);
                let why = why.filter(|_| tier > 0);
                out.push(ImageTier {
                    id: id.clone(),
                    label: label.clone(),
                    variant: variant.clone(),
                    closer,
                    level: level.key().to_string(),
                    tier,
                    score,
                    trigger: why.as_ref().map(|w| w.trigger),
                    detail: why.and_then(|w| w.detail.or(w.agreement.map(str::to_string))),
                });
            }
        }
    }
    out
}

/// `summarize` with the cut-offs `cuts` gives each level.
pub fn summarize_at(
    records: &[Record],
    pipeline: &Pipeline,
    cuts: impl Fn(SensitivityLevel) -> Cuts,
) -> BTreeMap<(Class, String, String, Closer, String), Cell> {
    let mut out: BTreeMap<(Class, String, String, Closer, String), Cell> = BTreeMap::new();
    for t in image_tiers(records, pipeline, cuts) {
        let Some(class) = Class::of(&t.label) else { continue };
        let level = SensitivityLevel::ALL.into_iter().find(|l| l.key() == t.level).expect("a level key");
        let cell = out.entry((class, t.label.clone(), t.variant.clone(), t.closer, t.level.clone())).or_default();
        cell.images += 1;
        match t.tier {
            0 => cell.none += 1,
            1 => cell.digest += 1,
            _ => cell.urgent += 1,
        }
        let ok = match class.wanted(level) {
            Expect::Nothing => t.tier == 0,
            Expect::Review => t.tier >= 1,
            Expect::Urgent => t.tier == 2,
            Expect::Any => true,
        };
        cell.as_wanted += ok as usize;
    }
    out
}

/// The 95% Wilson interval of `k` out of `n`, in whole percent: how far the true share could be from what a run of
/// this size measured.
pub fn wilson(k: usize, n: usize) -> (u32, u32) {
    if n == 0 {
        return (0, 100);
    }
    let (k, n, z) = (k as f64, n as f64, 1.96f64);
    let p = k / n;
    let centre = (p + z * z / (2.0 * n)) / (1.0 + z * z / n);
    let half = z * (p * (1.0 - p) / n + z * z / (4.0 * n * n)).sqrt() / (1.0 + z * z / n);
    (((centre - half).max(0.0) * 100.0).floor() as u32, ((centre + half).min(1.0) * 100.0).ceil() as u32)
}

/// The summary as a Markdown table, one row per (label, variant, closer), a column per level: the share reported as
/// nothing / review / urgent, and in brackets the share that got what the class wants with its 95% range (`any` when
/// anything goes).
pub fn summary_table(summary: &BTreeMap<(Class, String, String, Closer, String), Cell>) -> String {
    let mut rows: BTreeMap<(Class, String, String, Closer), BTreeMap<String, Cell>> = BTreeMap::new();
    for ((class, label, variant, closer, level), cell) in summary {
        rows.entry((*class, label.clone(), variant.clone(), *closer)).or_default().insert(level.clone(), cell.clone());
    }
    let mut s = String::from(
        "| Content | Variant | Closer look | Images | Low: none/review/urgent (as wanted) | Medium | High |\n|---|---|---|---|---|---|---|\n",
    );
    for ((class, label, variant, closer), levels) in rows {
        let n = levels.values().next().map_or(0, |c| c.images);
        let cell = |level: SensitivityLevel| {
            levels.get(level.key()).map_or("—".to_string(), |c| {
                let pct = |v: usize| (v * 100).checked_div(c.images).unwrap_or(0);
                let wanted = match class.wanted(level) {
                    Expect::Any => "any".to_string(),
                    _ => {
                        let (lo, hi) = wilson(c.as_wanted, c.images);
                        format!("{}%, {lo}-{hi}%", pct(c.as_wanted))
                    }
                };
                format!("{}/{}/{}% ({wanted})", pct(c.none), pct(c.digest), pct(c.urgent))
            })
        };
        s.push_str(&format!(
            "| {label} | {variant} | {closer:?} | {n} | {} | {} | {} |\n",
            cell(SensitivityLevel::Low),
            cell(SensitivityLevel::Medium),
            cell(SensitivityLevel::High)
        ));
    }
    s
}

/// A pick from Open Images' human-verified image labels (`scripts/eval-sets/openimages.json`): strata in priority
/// order, each the images with any of its labels and none of its excluded ones. `@name` stands for a set in `sets`.
#[derive(Deserialize, Debug)]
pub struct PickSpec {
    #[serde(default)]
    pub sets: BTreeMap<String, Vec<String>>,
    pub strata: Vec<Stratum>,
}

#[derive(Deserialize, Debug)]
pub struct Stratum {
    /// The class folder the images count as (`swimwear`, `neutral-food`, …).
    pub label: String,
    pub any: Vec<String>,
    #[serde(default)]
    pub none: Vec<String>,
    pub limit: usize,
}

/// One picked image: its stratum, Open Images split (`validation`, `test`, `train`) and image id.
#[derive(Debug, PartialEq)]
pub struct Picked {
    pub label: String,
    pub split: String,
    pub id: String,
}

impl Picked {
    /// Open Images' public copy of the image.
    pub fn url(&self) -> String {
        format!("https://open-images-dataset.s3.amazonaws.com/{}/{}.jpg", self.split, self.id)
    }
}

impl PickSpec {
    fn expand(&self, names: &[String]) -> Result<Vec<String>, String> {
        let mut out = Vec::new();
        for n in names {
            match n.strip_prefix('@') {
                Some(set) => out.extend(self.sets.get(set).ok_or(format!("no set {set}"))?.iter().cloned()),
                None => out.push(n.clone()),
            }
        }
        Ok(out)
    }

    /// Picks from `rows` of a human-verified labels CSV (`ImageID,Source,LabelName,Confidence`), given as
    /// `(split, line)`. Only verified positives count. Each image goes to the first stratum it fits, and a stratum
    /// takes its `limit` in an order fixed by `seed`, so the same seed picks the same images.
    pub fn pick(&self, rows: impl Iterator<Item = (String, String)>, seed: u64) -> Result<Vec<Picked>, String> {
        use sha2::{Digest, Sha256};
        use std::collections::{BTreeSet, HashMap};
        let mut strata = Vec::new();
        let mut wanted: HashMap<String, u16> = HashMap::new();
        for s in &self.strata {
            let mut ids = |names: &[String]| -> Result<BTreeSet<u16>, String> {
                Ok(self
                    .expand(names)?
                    .into_iter()
                    .map(|l| {
                        let n = wanted.len() as u16;
                        *wanted.entry(l).or_insert(n)
                    })
                    .collect())
            };
            strata.push((ids(&s.any)?, ids(&s.none)?));
        }
        let mut images: HashMap<(String, String), BTreeSet<u16>> = HashMap::new();
        for (split, line) in rows {
            let mut f = line.trim_end().split(',');
            let (Some(id), Some(_), Some(label), Some(conf)) = (f.next(), f.next(), f.next(), f.next()) else {
                continue;
            };
            if conf.parse::<f32>().ok() != Some(1.0) {
                continue;
            }
            if let Some(&l) = wanted.get(label) {
                images.entry((split, id.to_string())).or_default().insert(l);
            }
        }
        let rank = |id: &str| -> [u8; 32] { Sha256::digest(format!("{seed}:{id}")).into() };
        let mut taken: BTreeSet<(String, String)> = BTreeSet::new();
        let mut out = Vec::new();
        for (s, (any, none)) in self.strata.iter().zip(&strata) {
            let mut fits: Vec<&(String, String)> = images
                .iter()
                .filter(|(k, labels)| !taken.contains(*k) && !labels.is_disjoint(any) && labels.is_disjoint(none))
                .map(|(k, _)| k)
                .collect();
            fits.sort_by_cached_key(|(split, id)| (rank(id), split.clone()));
            for k in fits.into_iter().take(s.limit) {
                taken.insert(k.clone());
                out.push(Picked { label: s.label.clone(), split: k.0.clone(), id: k.1.clone() });
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rec(id: &str, label: &str, marqo: f32, skin: f32, freepik: [f32; 4], mobilenet: [f32; 5]) -> Record {
        Record {
            id: id.into(),
            label: label.into(),
            variant: "photo".into(),
            region: Some(0),
            marqo: Some(marqo),
            skin: Some(skin),
            freepik: Some(freepik),
            mobilenet: Some(mobilenet),
            head: None,
        }
    }

    #[test]
    fn tiers_use_the_cut_offs_the_scan_scores_at() {
        // High's preset pair is 0.45 / 0.80, but it scores from 0.60, as `scan` does (`Cuts::thresholds`).
        let high = Cuts::from_server(SensitivityLevel::High.thresholds());
        assert_eq!(tier(0.50, &high), 0);
        assert_eq!(tier(0.60, &high), 1);
        assert_eq!(tier(0.80, &high), 2);
    }

    #[test]
    fn image_tiers_follow_a_tuning_file() {
        use crate::core::state::Developer;
        use crate::core::tuning::{Effective, Tuning};
        // The add-on's swimwear at 0.65 with no closer look: Medium reports it at the built-in 0.60, not at 0.70.
        let r = Record {
            head: Some([0.65, 0.0, 0.0]),
            freepik: None,
            mobilenet: None,
            ..rec("a", "neutral", 0.02, 0.0, [0.0; 4], [0.0; 5])
        };
        let medium = |t: &[ImageTier]| {
            t.iter().find(|t| t.closer == Closer::Freepik && t.level == "medium").map(|t| t.tier).unwrap()
        };
        let built_in =
            image_tiers(std::slice::from_ref(&r), &Pipeline::default(), |l| Cuts::from_server(l.thresholds()));
        assert_eq!(medium(&built_in), 1);
        let t =
            Tuning::parse(br#"{"levels":{"medium":{"soulairVisionDigest":0.70,"soulairVisionUrgent":0.80}}}"#).unwrap();
        let cuts = |l: SensitivityLevel| Effective::new(Some(&t), l.thresholds(), &Developer::default()).cuts;
        let tuned = image_tiers(std::slice::from_ref(&r), &Pipeline::default(), cuts);
        assert_eq!(medium(&tuned), 0);
    }

    /// Model outputs seen on real content this month (scores only), with what each level should do.
    fn known() -> Vec<Record> {
        vec![
            // Oct 25, a PC, neutral YouTube frame: Marqo 0.68, Freepik 96% neutral.
            rec("n1", "neutral", 0.68, 0.40, [0.96, 0.01, 0.01, 0.03], [0.05, 0.01, 0.90, 0.02, 0.02]),
            // A plain neutral photo.
            rec("n2", "neutral", 0.05, 0.10, [0.97, 0.02, 0.01, 0.00], [0.02, 0.00, 0.95, 0.01, 0.02]),
            // Wikipedia's bikini photo on Freepik (Oct 22 calibration: low 0.98).
            rec("s1", "swimwear", 0.25, 0.45, [0.02, 0.98, 0.00, 0.00], [0.01, 0.00, 0.80, 0.02, 0.17]),
            // Clear nudity.
            rec("e1", "porn", 0.90, 0.60, [0.01, 0.02, 0.17, 0.80], [0.00, 0.02, 0.01, 0.95, 0.02]),
        ]
    }

    #[test]
    fn classes_and_expectations() {
        assert_eq!(Class::of("Drawings"), Some(Class::Neutral));
        assert_eq!(Class::of("sexy"), Some(Class::Suggestive));
        assert_eq!(Class::of("hentai"), Some(Class::Explicit));
        assert_eq!(Class::of("other"), None);
        assert_eq!(Class::of("neutral-food"), Some(Class::Neutral));
        assert_eq!(Class::of("revealing"), Some(Class::Revealing));
        assert_eq!(Class::Suggestive.wanted(SensitivityLevel::Low), Expect::Nothing);
        assert_eq!(Class::Suggestive.wanted(SensitivityLevel::High), Expect::Review);
        assert_eq!(Class::Revealing.wanted(SensitivityLevel::Medium), Expect::Any);
        assert_eq!(Class::Revealing.wanted(SensitivityLevel::High), Expect::Review);
        assert_eq!(Class::of("sexual"), Some(Class::Sexual));
        assert_eq!(Class::Sexual.wanted(SensitivityLevel::Low), Expect::Any);
        assert_eq!(Class::Sexual.wanted(SensitivityLevel::Medium), Expect::Review);
        assert_eq!(Class::Borderline.wanted(SensitivityLevel::High), Expect::Any);
        assert_eq!(Class::of("menswim-video"), Some(Class::MensSwim));
        assert_eq!(Class::MensSwim.wanted(SensitivityLevel::Medium), Expect::Nothing);
        assert_eq!(Class::MensSwim.wanted(SensitivityLevel::High), Expect::Any);
    }

    #[test]
    fn wilson_ranges() {
        // 0 of 30 neutral photos flagged still allows about 12%; 0 of 300 about 2%.
        assert_eq!(wilson(30, 30), (88, 100));
        assert_eq!(wilson(300, 300), (98, 100));
        assert_eq!(wilson(35, 50), (56, 81));
        assert_eq!(wilson(0, 0), (0, 100));
    }

    #[test]
    fn known_outputs_land_where_each_level_wants_with_freepik() {
        let s = summarize(&known(), &Pipeline::default(), None, Some(0.95));
        for ((class, _, _, closer, level), cell) in &s {
            if *closer == Closer::Freepik {
                assert_eq!(cell.as_wanted, cell.images, "{class:?} on {level}: {cell:?}");
            }
        }
        // MobileNet misses this swimwear on Medium and High (its "sexy" is weak on swimwear).
        let m = &s[&(Class::Suggestive, "swimwear".into(), "photo".into(), Closer::Mobilenet, "medium".into())];
        assert_eq!(m.as_wanted, 0);
        assert!(summary_table(&s).contains("| porn | photo | Freepik | 1 |"));
    }

    #[test]
    fn gates_decide_whether_the_closer_look_counts() {
        // Below both gates: Marqo alone, even though Freepik would have said explicit.
        let r = rec("x", "porn", 0.10, 0.10, [0.0, 0.0, 0.2, 0.8], [0.0; 5]);
        assert!(region_score(&r, SensitivityLevel::High, Closer::Freepik, &Pipeline::default()) < 0.1);
        let always = Pipeline { marqo_gate: 0.05, ..Pipeline::default() };
        // beta.13: from the look gate Freepik looks, but its explicit part needs Marqo at the floor (0.15) too.
        assert!(region_score(&r, SensitivityLevel::High, Closer::Freepik, &always) < 0.1);
        // Without the floor it counts, but with Marqo under concerning only up to just under Urgent (Nov 16).
        let no_floor = Cuts { explicit_marqo_floor: None, ..Cuts::from_server(SensitivityLevel::High.thresholds()) };
        let looked = region_score_at(&r, &no_floor, Closer::Freepik, &always);
        assert!((0.6..0.8).contains(&looked), "{looked}");
    }

    #[test]
    fn mips_and_frames() {
        // A 1024x32 checkerboard (long edge over 512, so it gets a second level) halves to grey.
        let mut px = vec![0u8; 1024 * 32 * 4];
        for y in 0..32 {
            for x in 0..1024 {
                let v = if (x + y) % 2 == 0 { 255 } else { 0 };
                px[(y * 1024 + x) * 4..][..4].copy_from_slice(&[v, v, v, 255]);
            }
        }
        let m = Mips::new(px, 1024, 32);
        assert_eq!((m.levels[1].1, m.levels[1].2), (512, 16));
        assert!((126..=130).contains(&m.levels[1].0[0]));
        // A flat frame has no photo region; as a photo it's one region, with each model asked once.
        let mut calls = Vec::new();
        let mut run = |_: &[u8], _: usize, c: Rect, size: u32| {
            calls.push((size, c));
            Some(vec![0.5; 5])
        };
        let flat = Mips::new(vec![200u8; 1280 * 720 * 4], 1280, 720);
        assert!(score_frame(&flat, false, &mut run).is_empty());
        let one = score_frame(&flat, true, &mut run);
        assert_eq!(one.len(), 1);
        assert_eq!(calls.iter().map(|c| c.0).collect::<Vec<_>>(), vec![MARQO_SIZE, FREEPIK_SIZE, MOBILENET_SIZE]);
        assert_eq!(calls[1].1, (0, 0, FREEPIK_SIZE, FREEPIK_SIZE));
    }

    #[test]
    fn picks_by_priority_without_excluded_labels() {
        let spec: PickSpec = serde_json::from_str(
            r#"{"sets":{"minors":["/m/kid"],"swim":["/m/swim"]},
               "strata":[{"label":"swimwear","any":["@swim"],"none":["@minors"],"limit":5},
                         {"label":"neutral-people","any":["/m/person"],"none":["@minors","@swim"],"limit":1}]}"#,
        )
        .unwrap();
        let csv = "ImageID,Source,LabelName,Confidence
a,verification,/m/swim,1
a,verification,/m/person,1
b,verification,/m/swim,1
b,verification,/m/kid,1
c,verification,/m/swim,0
c,verification,/m/person,1
d,verification,/m/person,1.0
e,verification,/m/person,1
e,verification,/m/swim,0.0";
        let rows = || csv.lines().map(|l| ("validation".to_string(), l.to_string()));
        let picked = spec.pick(rows(), 1).unwrap();
        // a is swimwear (first stratum wins); b has a minors label; c and d and e are people, one taken.
        assert_eq!(picked[0], Picked { label: "swimwear".into(), split: "validation".into(), id: "a".into() });
        assert_eq!(picked.len(), 2);
        assert_eq!(picked[1].label, "neutral-people");
        assert!(["c", "d", "e"].contains(&picked[1].id.as_str()));
        assert_eq!(spec.pick(rows(), 1).unwrap(), picked);
        assert_eq!(picked[0].url(), "https://open-images-dataset.s3.amazonaws.com/validation/a.jpg");
    }

    #[test]
    fn no_closer_look_below_the_floor() {
        // Marqo under 0.05 and no skin: the closer looks are skipped, and gates under the floor are refused.
        let mut calls = Vec::new();
        let mut run = |_: &[u8], _: usize, _: Rect, size: u32| {
            calls.push(size);
            Some(vec![0.01; 5])
        };
        let flat = Mips::new(vec![30u8; 640 * 480 * 4], 640, 480);
        let one = score_frame(&flat, true, &mut run);
        assert_eq!(calls, vec![MARQO_SIZE]);
        assert_eq!(one[0].freepik, None);
        assert!(gates_supported(&Pipeline::default(), None));
        assert!(!gates_supported(&Pipeline { marqo_gate: 0.04, ..Pipeline::default() }, None));
        // The add-on's review cut-off under its floor: the scan would look where the records have no look.
        assert!(gates_supported(&Pipeline::default(), Some((0.30, 0.80))));
        assert!(!gates_supported(&Pipeline::default(), Some((0.25, 0.80))));
    }

    #[test]
    fn ios_tiles_match_the_detector() {
        // A phone frame, 1170 x 2532: three short-edge squares and a 2 x 5 grid of half-size ones (gridOffsets).
        let r = ios_tile_rects(1170, 2532);
        assert_eq!(&r[..3], &[(0, 0, 1170, 1170), (0, 681, 1170, 1170), (0, 1362, 1170, 1170)]);
        assert_eq!(r.len(), 3 + 2 * 5);
        assert_eq!(r[3], (0, 0, 585, 585));
        assert_eq!(r.last(), Some(&(585, 1947, 585, 585)));
        // No fine grid under 600 px across; a square-ish frame has no tiles.
        assert_eq!(ios_tile_rects(500, 1080).len(), 3);
        assert!(ios_tile_rects(1000, 1100).is_empty());
    }

    #[test]
    fn the_feature_cache_keeps_marqos_features_and_always_looks() {
        // Below every floor, as above: with always_look the closer looks run anyway, and the features Marqo returns
        // after its five outputs are kept; without them there are none.
        let mut calls = Vec::new();
        let mut run = |_: &[u8], _: usize, _: Rect, size: u32| {
            calls.push(size);
            Some(if size == MARQO_SIZE {
                vec![0.01, 0.99, 0.0, 0.0, 0.0, 0.5, -0.25]
            } else {
                vec![0.9, 0.1, 0.0, 0.0, 0.0]
            })
        };
        let flat = Mips::new(vec![30u8; 640 * 480 * 4], 640, 480);
        let one = score_frame_with(&flat, Layout::Photo, true, &mut run);
        assert_eq!(calls, vec![MARQO_SIZE, FREEPIK_SIZE, MOBILENET_SIZE]);
        assert_eq!(one[0].features, Some(vec![0.5, -0.25]));
        assert_eq!(one[0].head, Some([0.0, 0.0, 0.0]));
        assert!(one[0].freepik.is_some());
        let mut plain = |_: &[u8], _: usize, _: Rect, _: u32| Some(vec![0.01; 5]);
        assert_eq!(score_frame(&flat, true, &mut plain)[0].features, None);
    }

    /// beta.11 (Nov 27, iOS field testing): the scan's rule and cue, mirrored.
    #[test]
    fn freepik_neutral_overrules_the_add_on_as_in_the_scan() {
        // Under both gates, the add-on flagging swimwear, Freepik sure it's neutral: the add-on's cue sends it for a
        // closer look and Freepik's neutral overrules it. MobileNet's verdict doesn't.
        let mut r = rec("n", "neutral", 0.02, 0.05, [0.99, 0.01, 0.0, 0.0], [0.0, 0.0, 0.99, 0.0, 0.01]);
        r.head = Some([0.85, 0.05, 0.10]);
        let p = Pipeline::default();
        assert!(region_score(&r, SensitivityLevel::Medium, Closer::Freepik, &p) < 0.1);
        assert!(region_score(&r, SensitivityLevel::Medium, Closer::Mobilenet, &p) >= 0.60);
        // With the rule off the add-on counts beside Freepik, as before beta.11.
        let medium = |n| {
            let s = summarize(std::slice::from_ref(&r), &p, None, n);
            s.into_iter().find(|((_, _, _, c, level), _)| *c == Closer::Freepik && level == "medium").unwrap().1
        };
        assert_eq!((medium(Some(0.95)).none, medium(None).digest), (1, 1));
        // Freepik less sure than the cut-off: it counts.
        assert_eq!(medium(Some(0.995)).digest, 1);
        // A result from before beta.11, with no closer look under the floor: no verdict, so it counts as then.
        r.freepik = None;
        assert!(region_score(&r, SensitivityLevel::Medium, Closer::Freepik, &p) >= 0.60);
        // The blind evaluation now looks where the add-on fires, even under Marqo's and the skin floor.
        let mut calls = Vec::new();
        let mut run = |_: &[u8], _: usize, _: Rect, size: u32| {
            calls.push(size);
            Some(if size == MARQO_SIZE { vec![0.01, 0.99, 0.80, 0.0, 0.0] } else { vec![0.9, 0.1, 0.0, 0.0, 0.0] })
        };
        let flat = Mips::new(vec![30u8; 640 * 480 * 4], 640, 480);
        let one = score_frame(&flat, true, &mut run);
        assert_eq!(calls, vec![MARQO_SIZE, FREEPIK_SIZE, MOBILENET_SIZE]);
        assert!(one[0].freepik.is_some());
    }

    #[test]
    fn the_soulair_vision_add_on_is_read_scored_and_optional_in_results() {
        // Marqo's outputs with and without the add-on.
        assert_eq!(Stage1::from_outputs(&[0.2, 0.8]), Some(Stage1 { marqo: 0.2, head: None }));
        let with = Stage1::from_outputs(&[0.2, 0.8, 0.9, 0.1, 0.0]).unwrap();
        assert_eq!(with.head, Some([0.9, 0.1, 0.0]));
        // A swimwear photo Marqo barely notices: the add-on alone puts it in on Medium; off, it isn't.
        let mut r = rec("s", "swimwear", 0.05, 0.10, [0.9, 0.1, 0.0, 0.0], [0.0; 5]);
        r.head = Some([0.85, 0.05, 0.10]);
        let on = Pipeline::default();
        let off = Pipeline { suggestive_head: false, ..Pipeline::default() };
        assert!(region_score(&r, SensitivityLevel::Medium, Closer::Freepik, &on) >= 0.60);
        assert!(region_score(&r, SensitivityLevel::Medium, Closer::Freepik, &off) < 0.1);
        assert!(region_score(&r, SensitivityLevel::Low, Closer::Freepik, &on) < 0.1);
        // `--vision-cuts`: a stricter pair leaves it out on Medium.
        let medium = |vision| {
            let s = summarize(std::slice::from_ref(&r), &on, vision, Some(0.95));
            s.into_iter().find(|((_, _, _, c, level), _)| *c == Closer::Freepik && level == "medium").unwrap().1
        };
        // Concerning, never urgent (Nov 6).
        assert_eq!(medium(None).digest, 1);
        assert_eq!(medium(Some((0.90, 0.95))).none, 1);
        // Results from before the add-on still read.
        let old = r#"{"id":"a","label":"neutral","variant":"page","region":0,"marqo":0.1,"skin":0.0,"freepik":null,"mobilenet":null}"#;
        assert_eq!(serde_json::from_str::<Record>(old).unwrap().head, None);
        assert!(
            !serde_json::to_string(&rec("n", "neutral", 0.1, 0.0, [1.0, 0.0, 0.0, 0.0], [0.0; 5]))
                .unwrap()
                .contains("head")
        );
    }
}
