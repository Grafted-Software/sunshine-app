//! The head: a small network on Freepik's own features that gives a second opinion on a picture the scan would report
//! (Dec 21, 2026). It reads the 768 numbers Freepik's classifier sees, so it costs no extra model run, and says how
//! likely the picture is to sit on each rung of the content ladder, 0 (nothing) to 5 (explicit). At Medium and High a
//! flag it scores under the level's cut is one it would drop.
//!
//! It always logs what it would do. It drops flags only with Developer → Head can drop flags on, or the tuning's
//! `stage2.headVeto`; both are off by default, and then detection works as it does without a head. No verdict (no head
//! file, a Freepik without the feature output, MobileNet, a photo with no closer look) never drops anything.
//!
//! The weights and their cuts are one file in the server's `freepik-head` slot, so a new head needs no app update.
//! iOS and Mac read the same file (`Core/Detection/FreepikHead.swift`): keep the two in step.

use std::path::Path;

use serde::Deserialize;

use super::score::SensitivityLevel;

/// The server's manifest slot (`GET /v1/model?slot=`), the same on every client.
pub const SLOT: &str = "freepik-head";
/// `scripts/pack-head.py`: this, a big-endian u32 header length, the JSON header, then little-endian f32s.
const MAGIC: &[u8; 8] = b"SUNHEAD1";
pub const RUNGS: usize = 6;

/// A level's rule, from the head's file: a flag stays when the rungs from `from_rung` up add up to `cut`. A flag at
/// Urgent whose Marqo score reaches `bypass_marqo` too is never dropped.
#[derive(Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LevelRule {
    pub from_rung: usize,
    pub cut: f64,
    pub bypass_marqo: f64,
}

#[derive(Deserialize, Clone, Copy, Debug, Default)]
struct Levels {
    medium: Option<LevelRule>,
    high: Option<LevelRule>,
}

#[derive(Deserialize)]
struct Header {
    version: String,
    inputs: usize,
    hidden: usize,
    outputs: usize,
    levels: Levels,
}

/// What the scan asks of the head this tick (`tuning::Effective`).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Settings {
    /// Its verdict drops flags; else it's only logged.
    pub veto: bool,
    /// The sensitivity in force; `None` with custom cut-offs, where the head has no rule.
    pub level: Option<SensitivityLevel>,
    /// The tuning's cut for that level, in place of the file's.
    pub cut: Option<f64>,
}

pub struct Head {
    pub version: String,
    inputs: usize,
    mu: Vec<f32>,
    sd: Vec<f32>,
    w1: Vec<f32>,
    b1: Vec<f32>,
    w2: Vec<f32>,
    b2: Vec<f32>,
    levels: Levels,
}

/// The head's view of one region: its six probabilities, and what they mean for the region's score.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Verdict {
    pub rungs: [f32; RUNGS],
    pub score: f64,
    pub cut: f64,
    pub outcome: Outcome,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    /// The scan wouldn't report the region, so there's nothing to drop.
    Quiet,
    /// It agrees with the flag.
    Keep,
    /// It doesn't, but both models are at Urgent.
    Bypass,
    /// It would drop the flag (and does, with the veto on).
    Drop,
}

impl Outcome {
    pub fn key(self) -> &'static str {
        match self {
            Outcome::Quiet => "quiet",
            Outcome::Keep => "keep",
            Outcome::Bypass => "bypass",
            Outcome::Drop => "drop",
        }
    }
}

impl Verdict {
    /// `0.912/0.050/0.020/0.010/0.005/0.003`.
    pub fn rungs_label(&self) -> String {
        self.rungs.map(|p| format!("{p:.3}")).join("/")
    }

    /// For the log: ` head=0.912/0.050/0.020/0.010/0.005/0.003 head-score=0.018 head-cut=0.219 head-says=drop`.
    pub fn label(&self) -> String {
        format!(
            " head={} head-score={:.3} head-cut={:.3} head-says={}",
            self.rungs_label(),
            self.score,
            self.cut,
            self.outcome.key()
        )
    }
}

impl Head {
    pub fn load(path: &Path) -> Result<Head, String> {
        Head::parse(&std::fs::read(path).map_err(|e| e.to_string())?)
    }

    pub fn parse(data: &[u8]) -> Result<Head, String> {
        let bad = |why: &str| Err(format!("not a head file: {why}"));
        if data.get(..8) != Some(MAGIC.as_slice()) {
            return bad("magic");
        }
        let Some(len) = data.get(8..12).map(|b| u32::from_be_bytes(b.try_into().expect("4 bytes")) as usize) else {
            return bad("length");
        };
        let Some(header) = len.checked_add(12).and_then(|end| data.get(12..end)) else { return bad("header") };
        let h: Header = serde_json::from_slice(header).map_err(|e| format!("not a head file: {e}"))?;
        if !(1..=4096).contains(&h.inputs) || !(1..=4096).contains(&h.hidden) || h.outputs != RUNGS {
            return bad("shape");
        }
        let ok = |r: &Option<LevelRule>| {
            r.is_none_or(|r| {
                (1..RUNGS).contains(&r.from_rung)
                    && (0.0..=1.0).contains(&r.cut)
                    && (0.0..=1.0).contains(&r.bypass_marqo)
            })
        };
        if !ok(&h.levels.medium) || !ok(&h.levels.high) {
            return bad("levels");
        }
        let sizes = [h.inputs, h.inputs, h.hidden * h.inputs, h.hidden, RUNGS * h.hidden, RUNGS];
        let body = &data[12 + len..];
        if body.len() != sizes.iter().sum::<usize>() * 4 {
            return bad("size");
        }
        let mut values = body.chunks_exact(4).map(|b| f32::from_le_bytes(b.try_into().expect("4 bytes")));
        let mut take = |n: usize| values.by_ref().take(n).collect::<Vec<f32>>();
        let head = Head {
            version: h.version,
            inputs: h.inputs,
            mu: take(sizes[0]),
            sd: take(sizes[1]),
            w1: take(sizes[2]),
            b1: take(sizes[3]),
            w2: take(sizes[4]),
            b2: take(sizes[5]),
            levels: h.levels,
        };
        let all = [&head.mu, &head.sd, &head.w1, &head.b1, &head.w2, &head.b2];
        if all.iter().any(|v| v.iter().any(|x| !x.is_finite())) || head.sd.iter().any(|&s| s <= 0.0) {
            return bad("values");
        }
        Ok(head)
    }

    /// P(rung 0) to P(rung 5) for one picture's features; `None` when they aren't this head's size, or not numbers.
    pub fn rungs(&self, features: &[f32]) -> Option<[f32; RUNGS]> {
        if features.len() != self.inputs {
            return None;
        }
        let z: Vec<f32> = features.iter().zip(&self.mu).zip(&self.sd).map(|((f, m), s)| (f - m) / s).collect();
        let hidden: Vec<f64> = self
            .w1
            .chunks_exact(self.inputs)
            .zip(&self.b1)
            .map(|(row, b)| gelu(row.iter().zip(&z).map(|(w, x)| (w * x) as f64).sum::<f64>() + *b as f64))
            .collect();
        let mut logits = [0.0f64; RUNGS];
        for (out, (row, b)) in logits.iter_mut().zip(self.w2.chunks_exact(hidden.len()).zip(&self.b2)) {
            *out = row.iter().zip(&hidden).map(|(w, x)| *w as f64 * x).sum::<f64>() + *b as f64;
        }
        let top = logits.iter().copied().fold(f64::NEG_INFINITY, f64::max);
        let e = logits.map(|l| (l - top).exp());
        let sum: f64 = e.iter().sum();
        let p = e.map(|x| (x / sum) as f32);
        p.iter().all(|x| x.is_finite()).then_some(p)
    }

    /// The rule at the settings' level, with the tuning's cut over the file's. Low has none.
    pub fn rule(&self, s: Settings) -> Option<LevelRule> {
        let rule = match s.level? {
            SensitivityLevel::Low => None,
            SensitivityLevel::Medium => self.levels.medium,
            SensitivityLevel::High => self.levels.high,
        }?;
        Some(LevelRule { cut: s.cut.unwrap_or(rule.cut), ..rule })
    }
}

impl LevelRule {
    /// What the head says about a region the scan scored `score` (after every other rule), with Marqo's score on it.
    pub fn judge(&self, rungs: [f32; RUNGS], score: f64, marqo: f64, digest: f64, urgent: f64) -> Verdict {
        let sum: f64 = rungs[self.from_rung..].iter().map(|&p| p as f64).sum();
        let outcome = if score < digest {
            Outcome::Quiet
        } else if sum >= self.cut {
            Outcome::Keep
        } else if score >= urgent && marqo >= self.bypass_marqo {
            Outcome::Bypass
        } else {
            Outcome::Drop
        };
        Verdict { rungs, score: sum, cut: self.cut, outcome }
    }
}

fn gelu(x: f64) -> f64 {
    0.5 * x * (1.0 + erf(x / std::f64::consts::SQRT_2))
}

/// Abramowitz and Stegun 7.1.26, within 1.5e-7 (the standard library has no `erf`).
fn erf(x: f64) -> f64 {
    let t = 1.0 / (1.0 + 0.327_591_1 * x.abs());
    let poly =
        t * (0.254_829_592 + t * (-0.284_496_736 + t * (1.421_413_741 + t * (-1.453_152_027 + t * 1.061_405_429))));
    (1.0 - poly * (-x * x).exp()).copysign(x)
}

#[cfg(test)]
pub mod tests {
    use super::*;

    const JSON: &str = r#"{"version":"t1","inputs":2,"hidden":2,"outputs":6,"levels":{
        "medium":{"fromRung":3,"cut":0.25,"bypassMarqo":0.9},"high":{"fromRung":2,"cut":0.4,"bypassMarqo":0.8}}}"#;

    /// The same small head as `scripts/linux-typecheck/tests/FreepikHead/main.swift`, with the same expected numbers.
    fn file(json: &str, values: &[f32]) -> Vec<u8> {
        let mut out = MAGIC.to_vec();
        out.extend((json.len() as u32).to_be_bytes());
        out.extend(json.as_bytes());
        out.extend(values.iter().flat_map(|v| v.to_le_bytes()));
        out
    }

    /// The small head with Medium's cut at `cut`, for the scanner's test.
    pub fn sample(cut: f64) -> Vec<u8> {
        file(&JSON.replace("\"cut\":0.25", &format!("\"cut\":{cut}")), &VALUES)
    }

    #[rustfmt::skip]
    const VALUES: [f32; 28] = [
        0.5, -0.5,                 // mu
        2.0, 0.5,                  // sd
        1.0, -0.5, 0.25, 0.75,     // w1
        0.1, -0.2,                 // b1
        0.5, 0.0, -0.5, 0.25, 0.0, 1.0, 1.0, -1.0, 0.3, 0.3, -0.2, 0.8, // w2
        0.0, 0.1, 0.2, -0.1, 0.0, -0.3, // b2
    ];

    #[test]
    fn reads_a_file_and_scores_features() {
        let head = Head::parse(&file(JSON, &VALUES)).unwrap();
        assert_eq!(head.version, "t1");
        let p = head.rungs(&[1.5, 0.25]).unwrap();
        // From numpy with math.erf, as `scripts/pack-head.py --check` computes it.
        for (got, want) in p.iter().zip(EXPECTED) {
            assert!((got - want).abs() < 1e-5, "{p:?}");
        }
        assert!((p.iter().sum::<f32>() - 1.0).abs() < 1e-5);
        assert_eq!(head.rungs(&[1.0]), None);
        assert_eq!(head.rungs(&[f32::NAN, 0.0]), None);
    }

    const EXPECTED: [f32; 6] = [0.113_112, 0.167_065_4, 0.349_745_2, 0.040_429_2, 0.149_954_1, 0.179_694_2];

    #[test]
    fn refuses_a_bad_file() {
        assert!(Head::parse(b"").is_err());
        assert!(Head::parse(b"SUNHEAD1\xff\xff\xff\xff").is_err());
        assert!(Head::parse(&file(JSON, &VALUES[..27])).is_err());
        assert!(Head::parse(&file(&JSON.replace("0.25,", "1.5,"), &VALUES)).is_err());
        assert!(Head::parse(&file(&JSON.replace("\"fromRung\":3", "\"fromRung\":6"), &VALUES)).is_err());
        assert!(Head::parse(&file(&JSON.replace("\"outputs\":6", "\"outputs\":5"), &VALUES)).is_err());
        let mut zero_sd = VALUES;
        zero_sd[2] = 0.0;
        assert!(Head::parse(&file(JSON, &zero_sd)).is_err());
    }

    #[test]
    fn the_rule_follows_the_level_and_the_tuning() {
        let head = Head::parse(&file(JSON, &VALUES)).unwrap();
        let at = |level, cut| head.rule(Settings { veto: false, level, cut });
        assert_eq!(at(None, None), None);
        assert_eq!(at(Some(SensitivityLevel::Low), Some(0.5)), None);
        assert_eq!(at(Some(SensitivityLevel::Medium), None).unwrap().cut, 0.25);
        assert_eq!(at(Some(SensitivityLevel::High), None).unwrap().from_rung, 2);
        assert_eq!(at(Some(SensitivityLevel::High), Some(0.1)).unwrap().cut, 0.1);
        // A file with no rule for a level: no verdict there.
        let one = JSON.split(",\"high\"").next().unwrap().to_string() + "}}";
        let head = Head::parse(&file(&one, &VALUES)).unwrap();
        assert_eq!(head.rule(Settings { level: Some(SensitivityLevel::High), ..Settings::default() }), None);
    }

    #[test]
    fn judges_only_flags_and_never_two_models_at_urgent() {
        let rule = LevelRule { from_rung: 3, cut: 0.25, bypass_marqo: 0.9 };
        let neutral = [0.9, 0.04, 0.02, 0.02, 0.01, 0.01];
        let explicit = [0.05, 0.05, 0.1, 0.2, 0.2, 0.4];
        let says = |rungs, score, marqo| rule.judge(rungs, score, marqo, 0.6, 0.9).outcome;
        assert_eq!(says(neutral, 0.59, 0.1), Outcome::Quiet);
        assert_eq!(says(neutral, 0.6, 0.1), Outcome::Drop);
        assert_eq!(says(explicit, 0.6, 0.1), Outcome::Keep);
        assert_eq!(says(neutral, 0.95, 0.89), Outcome::Drop);
        assert_eq!(says(neutral, 0.95, 0.9), Outcome::Bypass);
        assert_eq!(says(neutral, 0.89, 0.95), Outcome::Drop);
        assert_eq!(
            rule.judge(neutral, 0.7, 0.2, 0.6, 0.9).label(),
            " head=0.900/0.040/0.020/0.020/0.010/0.010 head-score=0.040 head-cut=0.250 head-says=drop"
        );
    }

    #[test]
    fn erf_is_close() {
        for (x, want) in [(0.0, 0.0), (0.5, 0.520_499_877_8), (1.0, 0.842_700_792_9), (-2.0, -0.995_322_265_0)] {
            assert!((erf(x) - want).abs() < 2e-7);
        }
    }
}
