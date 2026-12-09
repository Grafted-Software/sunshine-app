//! Picks a blind evaluation set from Open Images' human-verified image labels (label text only, no images) and writes
//! the list `blind_eval` fetches: `<class folder>\t<url>` a line. Runs on any host.
//!
//! Usage: eval_pick <spec.json> <out.tsv> <split>=<labels.csv>... [--seed 1]
//! e.g. eval_pick scripts/eval-sets/openimages.json list.tsv validation=oidv7-val-annotations-human-imagelabels.csv

use std::collections::BTreeMap;
use std::io::{BufRead, Write};

use soulair::core::evalset::PickSpec;

fn main() {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let mut seed = 1u64;
    if let Some(i) = args.iter().position(|a| a == "--seed") {
        seed = args.get(i + 1).and_then(|v| v.parse().ok()).expect("--seed <number>");
        args.drain(i..i + 2);
    }
    if args.len() < 3 {
        eprintln!("usage: eval_pick <spec.json> <out.tsv> <split>=<labels.csv>... [--seed 1]");
        std::process::exit(2);
    }
    let spec: PickSpec = serde_json::from_str(&std::fs::read_to_string(&args[0]).expect("spec")).expect("spec json");
    let rows = args[2..].iter().flat_map(|a| {
        let (split, path) = a.split_once('=').expect("<split>=<labels.csv>");
        let file = std::fs::File::open(path).unwrap_or_else(|e| panic!("{path}: {e}"));
        std::io::BufReader::new(file).lines().map_while(Result::ok).map(move |l| (split.to_string(), l))
    });
    let picked = spec.pick(rows, seed).expect("pick");
    let mut out = std::io::BufWriter::new(std::fs::File::create(&args[1]).expect("out"));
    let mut counts: BTreeMap<&str, usize> = BTreeMap::new();
    for p in &picked {
        writeln!(out, "{}\t{}", p.label, p.url()).expect("write");
        *counts.entry(&p.label).or_default() += 1;
    }
    for s in &spec.strata {
        eprintln!("{}: {} of {}", s.label, counts.get(s.label.as_str()).unwrap_or(&0), s.limit);
    }
}
