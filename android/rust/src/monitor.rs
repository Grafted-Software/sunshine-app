//! Monitoring: the Windows scanner (`core::scan`) on what the accessibility service sees. Kotlin
//! (`MonitorService.kt`) takes a screenshot every interval, reads the text and the browser's address bar from the
//! window's nodes, and hands all of it to `scan`, which runs one tick and says what to show and when to look again.
//!
//! The screen is one "monitor" whose mip levels are made here by halving the screenshot (the GPU does it on Windows),
//! so the photo regions, crops and model inputs are the same as Windows makes from the same pixels. The text comes
//! from the nodes instead of OCR, and the address bar is read by its view id instead of looked for near the top.
//! Pixels and text are scored and dropped.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::Ordering;

use serde::Deserialize;
use serde_json::{Value, json};

use crate::agent::{Agent, agent};
use crate::core::confirm;
use crate::core::image::mip_count;
use crate::core::kind::Kind;
use crate::core::scan::{Scanner, Stats};
use crate::core::screen::{Bounds, Foreground, Frame, Grab, Line, Platform, Reader, Screen};
use crate::core::time::{iso, now_ms};
use crate::core::tuning::Effective;
use crate::core::tuning::Tuning;
use crate::core::vision::Rect;
use crate::log;
use crate::onnx::Model;

/// What Kotlin read from the window with the screenshot.
#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Info {
    /// The active window's title.
    pub title: String,
    /// Its package.
    pub app: String,
    /// The browser's address bar text, when it has one Sunshine knows.
    pub address: Option<String>,
    /// The display's size in pixels, for a tick with no screenshot.
    pub width: i32,
    pub height: i32,
    /// Visible text on screen: (text, left, top) in screen pixels.
    pub lines: Vec<(String, f32, f32)>,
    /// Battery Saver is on: the interval doubles, as on Windows.
    pub power_save: bool,
}

/// The screenshot as BGRA, with what came with it. `None` pixels: the screen couldn't be seen (a secure window, or
/// the screenshot failed).
pub struct Shot {
    pub pixels: Option<(Vec<u8>, u32, u32)>,
    pub info: Info,
}

/// The shot the next tick reads: set by `scan` just before it runs the tick, taken by `Phone::grab`.
static INPUT: Mutex<Option<Shot>> = Mutex::new(None);
/// What the window showed with the last shot: the foreground and its text, for `Android::foreground` and the reader.
static WINDOW: Mutex<Option<(Info, Bounds)>> = Mutex::new(None);

pub struct Android;

impl Platform for Android {
    type Screen = Phone;
    type Reader = Nodes;
    type Model = Model;
    const NO_READER: &'static str = "unavailable";

    fn screen() -> Result<Phone, String> {
        Ok(Phone::default())
    }

    fn reader() -> Option<Nodes> {
        Some(Nodes)
    }

    fn foreground() -> Option<Foreground> {
        let window = WINDOW.lock().unwrap();
        let (info, rect) = window.as_ref()?;
        Some(Foreground {
            title: info.title.clone(),
            app: info.app.clone(),
            rect: *rect,
            address: info.address.clone().filter(|a| !a.trim().is_empty()),
        })
    }

    fn load(kind: Kind, path: &Path) -> Result<Model, String> {
        Model::load(kind, path)
    }

    /// There is none: the APK carries no models, they come from the server.
    fn bundled(kind: Kind) -> PathBuf {
        agent().device.data_dir.join("models").join(kind.file())
    }

    fn log(line: impl AsRef<str>) {
        log::line(line.as_ref());
    }
}

/// The phone's one screen: the last screenshot, at full size and the halved levels made from it on demand.
#[derive(Default)]
pub struct Phone {
    /// Level 0 first; a level is made from the one before when first read.
    mips: Vec<(Vec<u8>, u32, u32)>,
    desktop: Bounds,
    signature: Option<u64>,
    healthy: bool,
}

/// A cheap fingerprint of the pixels, so a screen that didn't change between screenshots counts as unchanged (on
/// Windows, DXGI says whether anything was presented).
fn signature(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for chunk in data.as_chunks::<8>().0 {
        h = (h ^ u64::from_le_bytes(*chunk)).wrapping_mul(0x0100_0000_01b3);
    }
    h
}

/// One mip level from the one above it: the 2x2 box average, floored as D3D does (`mip_size`).
fn halve(src: &[u8], w: u32, h: u32) -> (Vec<u8>, u32, u32) {
    let (nw, nh) = ((w / 2).max(1), (h / 2).max(1));
    let (w, nw_us) = (w as usize, nw as usize);
    let mut out = vec![0u8; nw_us * nh as usize * 4];
    for y in 0..nh as usize {
        let (r0, r1) = (2 * y * w * 4, (2 * y + 1).min(h as usize - 1) * w * 4);
        for x in 0..nw_us {
            let (c0, c1) = (2 * x * 4, (2 * x + 1).min(w - 1) * 4);
            for k in 0..4 {
                let sum = src[r0 + c0 + k] as u32
                    + src[r0 + c1 + k] as u32
                    + src[r1 + c0 + k] as u32
                    + src[r1 + c1 + k] as u32;
                out[(y * nw_us + x) * 4 + k] = ((sum + 2) / 4) as u8;
            }
        }
    }
    (out, nw, nh)
}

impl Phone {
    fn level(&mut self, level: u32) -> Option<&(Vec<u8>, u32, u32)> {
        let (_, w, h) = self.mips.first()?;
        let level = level.min(mip_count(*w, *h) - 1) as usize;
        while self.mips.len() <= level {
            let (src, w, h) = self.mips.last()?;
            let next = halve(src, *w, *h);
            self.mips.push(next);
        }
        self.mips.get(level)
    }
}

impl Screen for Phone {
    fn len(&self) -> usize {
        1
    }

    fn healthy(&self) -> usize {
        self.healthy as usize
    }

    fn grab(&mut self, _: usize) -> Grab {
        let Some(shot) = INPUT.lock().unwrap().take() else { return Grab::Unchanged };
        let Some((data, w, h)) = shot.pixels else {
            self.healthy = false;
            return Grab::Lost;
        };
        self.healthy = true;
        let sig = signature(&data);
        self.desktop = Bounds { left: 0, top: 0, right: w as i32, bottom: h as i32 };
        self.mips = vec![(data, w, h)];
        if self.signature.replace(sig) == Some(sig) { Grab::Unchanged } else { Grab::Changed }
    }

    fn size(&self, _: usize) -> Option<(u32, u32)> {
        self.mips.first().map(|(_, w, h)| (*w, *h))
    }

    fn levels(&self, _: usize) -> Option<u32> {
        self.mips.first().map(|(_, w, h)| mip_count(*w, *h))
    }

    fn read(&mut self, _: usize, level: u32, _keep: bool) -> Result<Frame, String> {
        let desktop = self.desktop;
        let (data, width, height) = self.level(level).ok_or("no screenshot")?.clone();
        Ok(Frame { width, height, data, desktop })
    }

    fn read_region(&mut self, _: usize, level: u32, rect: Rect) -> Result<Frame, String> {
        let (src, w, h) = self.level(level).ok_or("no screenshot")?;
        let (w, h) = (*w, *h);
        // Clipped as Windows clips it: the caller rounds outwards and may run past the edge.
        let (x, y) = (rect.0.min(w - 1), rect.1.min(h - 1));
        let (rw, rh) = (rect.2.min(w - x).max(1), rect.3.min(h - y).max(1));
        let mut data = Vec::with_capacity(rw as usize * rh as usize * 4);
        for row in y..y + rh {
            let start = (row as usize * w as usize + x as usize) * 4;
            data.extend_from_slice(&src[start..start + rw as usize * 4]);
        }
        Ok(Frame { width: rw, height: rh, data, desktop: Bounds::default() })
    }

    fn release_buffers(&mut self) {
        self.mips.truncate(1);
    }
}

/// The window's text, from its accessibility nodes: the same lines OCR gives on Windows, without reading pixels.
pub struct Nodes;

impl Reader for Nodes {
    /// The text doesn't come from the pixels, so the scanner reads the smallest level for it.
    fn max_dimension(&self) -> u32 {
        1
    }

    fn language(&self) -> String {
        "screen text".into()
    }

    fn lines(&self, frame: &Frame) -> Result<Vec<Line>, String> {
        let window = WINDOW.lock().unwrap();
        let Some((info, _)) = window.as_ref() else { return Ok(Vec::new()) };
        let s = frame.scale() as f32;
        Ok(info.lines.iter().map(|(text, x, y)| Line { text: text.to_lowercase(), x: x * s, y: y * s }).collect())
    }
}

/// The scan thread's state between ticks (Windows keeps it on the stack of its scan loop).
pub struct Loop {
    scanner: Scanner<Android>,
    tuning: Option<Tuning>,
    models_gen: Option<u64>,
    /// The start of the current stats minute: wall clock and the scanner's counters.
    minute: Option<(i64, Stats)>,
    was_paused: bool,
}

static LOOP: Mutex<Option<Loop>> = Mutex::new(None);

/// The scan thread's `stats` line, once a minute while scanning.
const STATS_INTERVAL_MS: i64 = 60_000;

/// Why monitoring is paused, or `None` when it should scan. A turned-off screen isn't asked: the service stops taking
/// screenshots then.
pub fn pause_reason(a: &Agent) -> Option<&'static str> {
    if !a.signed_in() {
        Some("signed out")
    } else if !a.monitoring.load(Ordering::Relaxed) {
        Some("Sunshine is off in Accessibility settings")
    } else {
        None
    }
}

/// When to take the next screenshot, from the tuning's interval: `{"scan": bool, "delayMs": n, "signInLost": bool}`.
/// `signInLost` is true once after a refused token, for the service's "Sunshine is signed out".
pub fn plan(power_save: bool) -> Value {
    let a = agent();
    let st = a.state.lock().unwrap();
    let effective = Effective::new(st.tuning.as_ref(), st.thresholds, &st.developer);
    drop(st);
    let base = effective.interval_ms.max(1000);
    let lost = crate::agent::SIGN_IN_LOST.swap(false, Ordering::Relaxed);
    json!({ "scan": pause_reason(a).is_none(), "delayMs": if power_save { base * 2 } else { base }, "signInLost": lost })
}

/// The service stopped (turned off, or the screen went off): give back the scanner's buffers and models.
pub fn release(reason: &str) {
    let mut guard = LOOP.lock().unwrap();
    if let Some(l) = guard.as_mut()
        && !l.was_paused
    {
        l.scanner.release();
        l.minute = None;
        l.was_paused = true;
        *agent().stats.lock().unwrap() = l.scanner.stats.clone();
        log::line(format!("scan-paused {reason}"));
    }
}

/// One tick on `shot`. Returns `{"warn": null|false|true, "review": bool, "delayMs": n, "scan": bool}`: the warning to
/// put up (`true` for a test hit), the gentler notice for a new review-level event, and when to look again.
pub fn scan(shot: Shot) -> Value {
    let a = agent();
    let power_save = shot.info.power_save;
    if pause_reason(a).is_some() {
        release("paused");
        return plan(power_save);
    }
    // The whole screen is in front: the screenshot's size, or the display's when there's none.
    let (w, h) = shot.pixels.as_ref().map_or((shot.info.width, shot.info.height), |(_, w, h)| (*w as i32, *h as i32));
    let rect = Bounds { left: 0, top: 0, right: w.max(1), bottom: h.max(1) };
    let pixels = shot.pixels;
    *WINDOW.lock().unwrap() = Some((shot.info, rect));
    *INPUT.lock().unwrap() = Some(Shot { pixels, info: Info::default() });

    let mut guard = LOOP.lock().unwrap();
    let l = guard.get_or_insert_with(|| Loop {
        scanner: Scanner::new(),
        tuning: None,
        models_gen: None,
        minute: None,
        was_paused: false,
    });
    if l.was_paused {
        log::line("scan-resumed");
        l.was_paused = false;
    }
    let (thresholds, latest, developer) = {
        let st = a.state.lock().unwrap();
        (st.thresholds, (st.tuning != l.tuning).then(|| st.tuning.clone()), st.developer.clone())
    };
    if let Some(latest) = latest {
        l.tuning = latest;
        l.scanner.set_keywords(l.tuning.clone().unwrap_or_default().keywords());
    }
    let effective = Effective::new(l.tuning.as_ref(), thresholds, &developer);
    let generation = a.models_gen.load(Ordering::Relaxed);
    if l.models_gen != Some(generation) {
        l.models_gen = Some(generation);
        l.scanner.set_model_paths(Kind::ALL.map(|k| a.model_path(k)));
        l.scanner.set_head(a.head_path());
    }
    if a.reset_episodes.swap(false, Ordering::Relaxed) {
        l.scanner.reset_episodes();
    }
    l.scanner.keep_frames = developer.upload_flagged;
    let mut tick = l.scanner.tick(&effective, a.test_mode());
    if !tick.shots.is_empty() {
        upload_shots(std::mem::take(&mut tick.shots), std::mem::take(&mut tick.shot_meta));
    }
    // What the window showed is only for this tick.
    *WINDOW.lock().unwrap() = None;
    if let Some(test) = tick.warn {
        log::line(format!("content-warning test={test} score={:.2}", tick.sexual));
    }
    let capturing = l.scanner.capturing();
    let first = !a.scanned.swap(true, Ordering::Relaxed);
    if a.capturing.swap(capturing, Ordering::Relaxed) != capturing || first {
        log::line(format!("capturing={capturing}"));
        // The server opens or closes a gap from the heartbeat, so tell it now.
        a.request_flush(if first { "start" } else { "capture" });
    }
    *a.stats.lock().unwrap() = l.scanner.stats.clone();
    let now = now_ms();
    match &l.minute {
        Some((at, before)) if now - at >= STATS_INTERVAL_MS => {
            let summary = minute_summary(now - at, before, &l.scanner.stats, effective.interval_ms, power_save);
            log::line(summary["line"].as_str().unwrap_or_default());
            *a.minute_stats.lock().unwrap() = Some(summary);
            l.minute = Some((now, l.scanner.stats.clone()));
        }
        Some(_) => {}
        None => l.minute = Some((now, l.scanner.stats.clone())),
    }
    let review = tick.events.iter().find(|e| e.is_review()).map(|e| e.score);
    for e in tick.events {
        // Scores and model outputs only, never content.
        let why = if e.category == "sexual" { l.scanner.flag_why.as_str() } else { "test text" };
        log::line(format!("flag category={} tier={} score={:.2} {why}", e.category, e.tier, e.score));
        if a.queue.lock().unwrap().enqueue(e) {
            a.request_flush("urgent");
        }
    }
    if let Some(score) = review {
        log::line(format!("review-notice score={score:.2}"));
    }
    drop(guard);
    let mut out = plan(power_save);
    // A held capture is looked at again soon, so what's still on screen confirms itself (`core::confirm`).
    if tick.recheck {
        out["delayMs"] = json!(confirm::RECHECK_MS);
    }
    out["warn"] = json!(tick.warn);
    out["review"] = json!(review.is_some());
    out
}

/// One minute of scanning from two snapshots of the scanner's counters: what ran, how often and for how long. The
/// Windows line's fields, without its CPU and memory readings (Android gives an app no cheap per-process CPU).
fn minute_summary(wall_ms: i64, a: &Stats, b: &Stats, interval_ms: i64, power_save: bool) -> Value {
    let secs = wall_ms as f64 / 1000.0;
    let d = |x: u64, y: u64| y.saturating_sub(x);
    let avg = |ms: f64, n: u64| if n == 0 { 0.0 } else { ms / n as f64 };
    let frames = d(a.frames_analyzed, b.frames_analyzed);
    let marqo = d(a.regions_scored, b.regions_scored);
    let s2 = d(a.stage2_runs, b.stage2_runs);
    let ocr = d(a.ocr_runs, b.ocr_runs);
    let model = b.pipeline.split_whitespace().next().unwrap_or("s2=?").to_string();
    let interval = if power_save { interval_ms * 2 } else { interval_ms } / 1000;
    let power = if power_save { "saver" } else { "normal" };
    let line = format!(
        "stats secs={secs:.0} ticks={} changed={} frames={frames} frame-ms={:.1} marqo={marqo}x{:.0}ms loads={} \
         {model} runs={s2}x{:.0}ms loads={} skipped={} overruled={} stand-ins={} nv={} text={ocr} window={} seen={} \
         interval={interval}s power={power}",
        d(a.ticks, b.ticks),
        d(a.changed_ticks, b.changed_ticks),
        avg(b.frame_ms - a.frame_ms, frames),
        avg(b.marqo_ms - a.marqo_ms, marqo),
        d(a.marqo_loads, b.marqo_loads),
        avg(b.stage2_ms - a.stage2_ms, s2),
        d(a.stage2_loads, b.stage2_loads),
        d(a.closer_skipped, b.closer_skipped),
        d(a.overruled, b.overruled),
        d(a.stand_ins, b.stand_ins),
        b.neutral_rule,
        d(a.window_passes, b.window_passes),
        d(a.seen_hits, b.seen_hits),
    );
    json!({
        "at": iso(now_ms()),
        "seconds": secs,
        "ticks": d(a.ticks, b.ticks),
        "changedTicks": d(a.changed_ticks, b.changed_ticks),
        "frames": frames,
        "frameMs": b.frame_ms - a.frame_ms,
        "marqo": { "runs": marqo, "ms": b.marqo_ms - a.marqo_ms, "loads": d(a.marqo_loads, b.marqo_loads) },
        "stage2": { "model": model, "runs": s2, "ms": b.stage2_ms - a.stage2_ms, "loads": d(a.stage2_loads, b.stage2_loads),
                    "loadMs": b.stage2_load_ms - a.stage2_load_ms,
                    "cues": { "marqo": d(a.cue_marqo, b.cue_marqo), "skin": d(a.cue_skin, b.cue_skin),
                              "window": d(a.cue_window, b.cue_window), "always": d(a.cue_always, b.cue_always),
                              "vision": d(a.cue_vision, b.cue_vision) },
                    "skipped": d(a.closer_skipped, b.closer_skipped),
                    "overruled": d(a.overruled, b.overruled), "standIns": d(a.stand_ins, b.stand_ins),
                    "neutralRule": b.neutral_rule },
        "ocr": { "runs": ocr, "ms": b.ocr_ms - a.ocr_ms },
        "windowPasses": d(a.window_passes, b.window_passes),
        "seenHits": d(a.seen_hits, b.seen_hits),
        "intervalSeconds": interval,
        "power": power,
        "pipeline": b.pipeline,
        "line": line,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::image::mip_size;

    #[test]
    fn halving_floors_and_averages() {
        // 3x2 white/black columns → 1x1 grey, as D3D's box filter floors the size.
        let px = |v: u8| [v, v, v, 255];
        let src: Vec<u8> = [px(255), px(0), px(255), px(255), px(0), px(255)].concat();
        let (out, w, h) = halve(&src, 3, 2);
        assert_eq!((w, h), (mip_size(3, 1), mip_size(2, 1)));
        assert_eq!(&out[..4], &[128, 128, 128, 255]);
    }

    #[test]
    fn a_region_is_clipped_like_windows() {
        let mut p = Phone { mips: vec![(vec![7u8; 100 * 50 * 4], 100, 50)], ..Default::default() };
        let f = p.read_region(0, 0, (90, 40, 30, 30)).unwrap();
        assert_eq!((f.width, f.height, f.data.len()), (10, 10, 400));
    }
}

/// Settings → Developer → Upload flagged captures (`core::flagged`), as on Windows: the flagged scan's screenshot, as a
/// JPEG with its scores, off the scan thread. The server takes them only from a developer account; a failure is
/// logged and dropped.
fn upload_shots(shots: Vec<(usize, crate::core::screen::Frame)>, meta: serde_json::Map<String, serde_json::Value>) {
    std::thread::spawn(move || {
        let a = agent();
        let Some((base, token)) = a.creds() else { return };
        let api = crate::core::api::Api { base: &base, token: Some(&token), transport: &a.http };
        let version = a.state.lock().unwrap().tuning.as_ref().and_then(|t| t.version.clone());
        for (display, frame) in &shots {
            let Some(jpeg) = crate::core::flagged::jpeg(frame) else {
                log::line("flagged-upload-skipped encode");
                continue;
            };
            let mut m = meta.clone();
            m.insert("taken_at".into(), crate::core::time::iso(now_ms()).into());
            m.insert("app_version".into(), env!("CARGO_PKG_VERSION").into());
            m.insert("tuning".into(), version.clone().unwrap_or_else(|| "-".into()).into());
            m.insert("display".into(), (*display).into());
            let body = crate::core::flagged::body("android", "screen", &jpeg, m);
            match api.upload_flagged(&body) {
                Ok(()) => log::line(format!("flagged-upload-ok bytes={}", jpeg.len())),
                Err(e) => log::line(format!("flagged-upload-failed {e:?}")),
            }
        }
    });
}
