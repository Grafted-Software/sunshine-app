//! Summarizes blind-evaluation results (`blind_eval`'s JSONL, numbers only) per class, variant, closer-look model and
//! sensitivity level, with the scanner's own scoring. Runs on any host.
//!
//! Usage: eval_summary <results.jsonl>... [--marqo-gate 0.15] [--skin-gate 0.35] [--no-vision]
//!        [--vision-cuts 0.60,0.80] [--neutral-overrules-from 0.95] [--no-neutral-overrules]
//!        [--tuning tuning-windows.json] [--tiers tiers.jsonl]
//!
//! `--tuning` scores with a server tuning file (the live one, or a candidate) the way the scan reads it
//! (`Effective::new`): each level's cut-offs, the gates, the add-on switch and Freepik's neutral rule. The other
//! options still apply on top of it. `--tiers` also writes each image variant's tier and score per level and
//! closer-look model, one JSON line each (opaque ids and numbers only), for comparing two configs image by image;
//! a reported line also says what decided it (`trigger`: explicit or suggestive; `detail`: the add-on output, or
//! whether Marqo agreed).

use std::io::Write;

use soulair::core::evalset::{
    LOOK_FLOOR, LOOK_FLOOR_VISION, Record, gates_supported, image_tiers, summarize_at, summary_table,
};
use soulair::core::score::{Cuts, SensitivityLevel};
use soulair::core::state::Developer;
use soulair::core::tuning::{Effective, Pipeline, Tuning};

fn main() {
    let mut tuning: Option<Tuning> = None;
    let mut tiers_out: Option<String> = None;
    let mut marqo_gate = None;
    let mut skin_gate = None;
    let mut no_vision = false;
    let mut vision = None;
    let mut neutral: Option<Option<f64>> = None;
    let mut records = Vec::new();
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--marqo-gate" => marqo_gate = Some(args.next().and_then(|v| v.parse().ok()).expect("--marqo-gate <0..1>")),
            "--skin-gate" => skin_gate = Some(args.next().and_then(|v| v.parse().ok()).expect("--skin-gate <0..1>")),
            // Leave the soulair-vision add-on out, to compare with and without it on the same results. (`--no-head`
            // was its name before the add-on had one.)
            "--no-vision" | "--no-head" => no_vision = true,
            // Another (review, urgent) pair for the add-on on Medium and High, to try one without a build.
            "--vision-cuts" => {
                let pair = args.next().and_then(|v| {
                    let (d, u) = v.split_once(',')?;
                    let (d, u): (f64, f64) = (d.trim().parse().ok()?, u.trim().parse().ok()?);
                    (0.0 <= d && d < u && u <= 1.0).then_some((d, u))
                });
                vision = Some(pair.expect("--vision-cuts <review>,<urgent>, 0 to 1, review below urgent"));
            }
            // Freepik's neutral overrules the add-on from this P(neutral) (beta.11; the tuning's
            // `stage2.neutralOverrulesFrom`), or not at all, to compare on the same results.
            "--neutral-overrules-from" => {
                let v = args.next().and_then(|v| v.parse().ok()).filter(|v: &f64| (0.0..=1.0).contains(v));
                neutral = Some(Some(v.expect("--neutral-overrules-from <0..1>")));
            }
            "--no-neutral-overrules" => neutral = Some(None),
            "--tuning" => {
                let path = args.next().expect("--tuning <file>");
                let data = std::fs::read(&path).unwrap_or_else(|e| panic!("{path}: {e}"));
                tuning = Some(Tuning::parse(&data).unwrap_or_else(|| panic!("{path}: not a tuning file")));
            }
            "--tiers" => tiers_out = Some(args.next().expect("--tiers <out.jsonl>")),
            path => {
                let text = std::fs::read_to_string(path).unwrap_or_else(|e| panic!("{path}: {e}"));
                records.extend(
                    text.lines()
                        .filter(|l| !l.trim().is_empty())
                        .map(|l| serde_json::from_str::<Record>(l).expect("a result line")),
                );
            }
        }
    }
    // The scan's cut-offs and pipeline for a level: the tuning file's (or the built-in ones), then the options.
    let developer = Developer::default();
    let effective = |level: SensitivityLevel| Effective::new(tuning.as_ref(), level.thresholds(), &developer);
    let mut pipeline: Pipeline = effective(SensitivityLevel::Medium).pipeline;
    if let Some(g) = marqo_gate {
        pipeline.marqo_gate = g;
    }
    if let Some(g) = skin_gate {
        pipeline.skin_gate = g;
    }
    if no_vision {
        pipeline.suggestive_head = false;
    }
    let cuts = |level: SensitivityLevel| -> Cuts {
        let mut c = effective(level).cuts;
        c.vision = c.vision.and(vision).or(c.vision);
        if let Some(n) = neutral {
            c.neutral_overrules = n;
        }
        c
    };
    let medium_vision = cuts(SensitivityLevel::Medium).vision;
    if !gates_supported(&pipeline, medium_vision) {
        eprintln!(
            "blind_eval skips closer looks under Marqo {:.2}, skin {:.2} and add-on {:.2}, so gates or add-on cut-offs \
             below those can't be summarized",
            LOOK_FLOOR.0, LOOK_FLOOR.1, LOOK_FLOOR_VISION
        );
        std::process::exit(2);
    }
    let add_on = if !pipeline.suggestive_head {
        "off".to_string()
    } else {
        let (d, u) = medium_vision.unwrap_or_default();
        format!("on at {d:.2} / {u:.2} on Medium (when the results have it)")
    };
    let nv = cuts(SensitivityLevel::Medium)
        .neutral_overrules
        .map_or("off".to_string(), |n| format!("from {n:.2} (Freepik only)"));
    let version = tuning.as_ref().map_or("built-in defaults", |t| t.version_label());
    println!(
        "Tuning: {version}. Gates: Marqo {:.2}, skin {:.2}, soulair-vision add-on {add_on}, Freepik's neutral overrules it {nv}. Each cell: % of images reported as nothing / review / urgent (% as that level wants).\n",
        pipeline.marqo_gate, pipeline.skin_gate,
    );
    for level in SensitivityLevel::ALL {
        println!("- {}:{}", level.key(), cuts(level).thresholds_label());
    }
    println!();
    print!("{}", summary_table(&summarize_at(&records, &pipeline, cuts)));
    if let Some(path) = tiers_out {
        let mut out = std::io::BufWriter::new(std::fs::File::create(&path).unwrap_or_else(|e| panic!("{path}: {e}")));
        for t in image_tiers(&records, &pipeline, cuts) {
            writeln!(out, "{}", serde_json::to_string(&t).unwrap()).expect("write tiers");
        }
    }
}
