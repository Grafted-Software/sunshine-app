//! Summarizes blind-evaluation results (`blind_eval`'s JSONL, numbers only) per class, variant, closer-look model and
//! sensitivity level, with the scanner's own scoring. Runs on any host.
//!
//! Usage: eval_summary <results.jsonl>... [--marqo-gate 0.15] [--skin-gate 0.35] [--no-vision]
//!        [--vision-cuts 0.60,0.80] [--neutral-overrules-from 0.95] [--no-neutral-overrules]

use soulair::core::evalset::{LOOK_FLOOR, LOOK_FLOOR_VISION, Record, gates_supported, summarize, summary_table};
use soulair::core::score::{NEUTRAL_OVERRULES_FROM, SensitivityLevel};
use soulair::core::tuning::Pipeline;

fn main() {
    let mut pipeline = Pipeline::default();
    let mut vision = None;
    let mut neutral = Some(NEUTRAL_OVERRULES_FROM);
    let mut records = Vec::new();
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--marqo-gate" => {
                pipeline.marqo_gate = args.next().and_then(|v| v.parse().ok()).expect("--marqo-gate <0..1>")
            }
            "--skin-gate" => pipeline.skin_gate = args.next().and_then(|v| v.parse().ok()).expect("--skin-gate <0..1>"),
            // Leave the soulair-vision add-on out, to compare with and without it on the same results. (`--no-head`
            // was its name before the add-on had one.)
            "--no-vision" | "--no-head" => pipeline.suggestive_head = false,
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
                neutral = Some(v.expect("--neutral-overrules-from <0..1>"));
            }
            "--no-neutral-overrules" => neutral = None,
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
    if !gates_supported(&pipeline, vision) {
        eprintln!(
            "blind_eval skips closer looks under Marqo {:.2}, skin {:.2} and add-on {:.2}, so gates or --vision-cuts \
             below those can't be summarized",
            LOOK_FLOOR.0, LOOK_FLOOR.1, LOOK_FLOOR_VISION
        );
        std::process::exit(2);
    }
    let add_on = if !pipeline.suggestive_head {
        "off".to_string()
    } else {
        let (d, u) = vision.or(SensitivityLevel::Medium.vision()).unwrap_or_default();
        format!("on at {d:.2} / {u:.2} on Medium and High (when the results have it)")
    };
    let nv = neutral.map_or("off".to_string(), |n| format!("from {n:.2} (Freepik only)"));
    println!(
        "Gates: Marqo {:.2}, skin {:.2}, soulair-vision add-on {add_on}, Freepik's neutral overrules it {nv}. Each cell: % of images reported as nothing / review / urgent (% as that level wants).\n",
        pipeline.marqo_gate, pipeline.skin_gate,
    );
    print!("{}", summary_table(&summarize(&records, &pipeline, vision, neutral)));
}
