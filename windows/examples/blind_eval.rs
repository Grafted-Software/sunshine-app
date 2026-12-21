//! Blind evaluation on Windows: scores labeled images the way a scan would, and writes only numbers. The images come
//! from a list of `<class folder>\t<url>` lines (`eval_pick`, or `scripts\blind-eval.ps1` for Hugging Face sets),
//! each fetched into memory and never written to disk, or from a folder with a subfolder per class (`neutral\`,
//! `swimwear\`, `porn\`, …). Each image is decoded in memory, scored large on a fake page and small beside other
//! content (and, with `--variants photo,…`, as a photo on its own; `phone`: on a phone's screen, scored on iOS screen
//! share's crops), and dropped; nothing is written, logged or shown
//! but scores keyed by an opaque id (a hash of the image's bytes).
//!
//! Usage: blind_eval <list.tsv | images dir> <models dir> <out.jsonl> [mobilenet.onnx] [--per-class N]
//!        [--variants page,thumb]
//! `--per-class N` scores the first N images of each class that can be fetched and decoded (0, the default: all).
//! `--marqo <file>` scores with another Marqo, e.g. one with the soulair-vision add-on; its outputs are recorded too
//! (`head` in the results).
//! `--gpu` runs the models on the GPU through DirectML (`onnxruntime.dll` from `scripts\fetch-runtime-dml.ps1`, with
//! `DirectML.dll`, next to the exe). It first checks each model's GPU outputs against the CPU's on fixed inputs and
//! prints the largest difference.
//! `--threads N` (default 4) runs the models on N threads in the agent's background mode (EcoQoS, below-normal
//! priority), so the PC stays cool and quiet; `--threads 0` uses every core but one at normal priority (faster, loud).
//! `--fetchers N` (default 16) fetches up to N images at once, so slow or dead links don't hold up the run; the images
//! scored, their order and their scores are the same as fetching one at a time.
//! The feature cache (`scripts/train-suggestive/rescore.py` rescores a retrained add-on from it, without the images):
//! `--features-model <file>` runs Marqo's backbone alone (`export.py --features-only`) on each region beside `--marqo`,
//! and `--features <out.jsonl>` writes its pooled features, one line per region: `{"id","variant","region","f"}`.
//! `--always-look` runs the closer looks on every region, so a rescored add-on that would look where this one didn't
//! still has their scores (the replay decides which count).
//! `--resume` (Dec 18) carries on a stopped run: `<out.jsonl>.progress` notes each image the run has finished, with
//! the results' and features' lengths after it, so a rerun with the same arguments trims any half-written tail and
//! skips what's done, matched by source (same images, same scores). A run with other settings or models starts again. Ctrl+C is the pause.
//! `onnxruntime.dll` must sit next to this exe (the script copies it). Summarize with `eval_summary <out.jsonl>`.

#[cfg(not(windows))]
fn main() {
    eprintln!("blind_eval runs the Windows models; run it on Windows (scripts\\blind-eval.ps1).");
}

#[cfg(windows)]
fn main() {
    use std::io::Write;
    use std::path::PathBuf;

    use sha2::{Digest, Sha256};
    use soulair::core::evalset::{Class, Layout, Mips, Record, score_frame_with};
    use soulair::win::models::{Kind, Model};

    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let gpu = match args.iter().position(|a| a == "--gpu") {
        Some(i) => {
            args.remove(i);
            true
        }
        None => false,
    };
    let always_look = match args.iter().position(|a| a == "--always-look") {
        Some(i) => {
            args.remove(i);
            true
        }
        None => false,
    };
    let resume = match args.iter().position(|a| a == "--resume") {
        Some(i) => {
            args.remove(i);
            true
        }
        None => false,
    };
    let mut option = |name: &str| -> Option<String> {
        let i = args.iter().position(|a| a == name)?;
        let value = args.get(i + 1).cloned();
        args.drain(i..(i + 2).min(args.len()));
        value
    };
    let per_class: usize = option("--per-class").map_or(0, |v| v.parse().expect("--per-class <number>"));
    let threads: usize = option("--threads").map_or(4, |v| v.parse().expect("--threads <number>"));
    let marqo_file = option("--marqo");
    let features_model_file = option("--features-model");
    let features_file = option("--features");
    let fetchers: usize = option("--fetchers").map_or(16, |v| v.parse().expect("--fetchers <number>")).max(1);
    let wanted_variants: Vec<String> =
        option("--variants").unwrap_or_else(|| "page,thumb".into()).split(',').map(|v| v.trim().to_string()).collect();
    if args.len() < 3 {
        eprintln!(
            "usage: blind_eval <list.tsv | images dir> <models dir> <out.jsonl> [mobilenet.onnx] [--per-class N] [--variants page,thumb]"
        );
        std::process::exit(2);
    }
    let (images, models, out) = (PathBuf::from(&args[0]), PathBuf::from(&args[1]), PathBuf::from(&args[2]));
    // The scores are the app's whatever the thread count; only the time and the noise change.
    let quiet = threads > 0;
    let threads = if quiet {
        soulair::win::system::set_background_qos();
        threads
    } else {
        std::thread::available_parallelism().map_or(1, |n| n.get().saturating_sub(1).max(1))
    };
    if gpu {
        eprintln!("models on the GPU (DirectML), {threads} CPU threads for what it can't run");
    } else {
        eprintln!("models on {threads} threads, {}", if quiet { "background mode (quiet)" } else { "full speed" });
    }
    let load = |kind: Kind, path: PathBuf| {
        let model = Model::load_on(kind, &path, threads, gpu).unwrap_or_else(|e| panic!("{kind:?}: {e}"));
        if gpu {
            // The same fixed inputs on the GPU and the CPU: the scores should agree to a few thousandths.
            let mut cpu = Model::load_on(kind, &path, threads, false).unwrap_or_else(|e| panic!("{kind:?}: {e}"));
            let mut on_gpu = Model::load_on(kind, &path, threads, true).unwrap_or_else(|e| panic!("{kind:?}: {e}"));
            let side = 512u32;
            let mut seed = 7u32;
            let mut noise = vec![0u8; (side * side * 4) as usize];
            noise.iter_mut().for_each(|b| {
                seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12345);
                *b = (seed >> 16) as u8;
            });
            let grey = vec![128u8; (side * side * 4) as usize];
            let mut worst = 0f32;
            for px in [&noise, &grey] {
                let a = cpu.probs(px, side as usize * 4, (0, 0, side, side)).expect("cpu run");
                let b = on_gpu.probs(px, side as usize * 4, (0, 0, side, side)).expect("gpu run");
                worst = a.iter().zip(&b).map(|(x, y)| (x - y).abs()).fold(worst, f32::max);
            }
            eprintln!("{kind:?}: GPU matches CPU within {worst:.4}");
        }
        model
    };
    // `--marqo <file>`: another Marqo, such as one with the soulair-vision add-on (scripts/train-suggestive/export.py).
    let marqo_path = marqo_file.map_or_else(|| models.join(Kind::Marqo.file()), PathBuf::from);
    eprintln!("Marqo: {}", marqo_path.file_name().map_or_else(String::new, |f| f.to_string_lossy().to_string()));
    // What a stopped run must share with this one for --resume to carry it on: the settings, and each model by name
    // and size.
    let model_id = |p: &std::path::Path| {
        let size = std::fs::metadata(p).map_or(0, |m| m.len());
        format!("{}:{size}", p.file_name().map_or_else(String::new, |f| f.to_string_lossy().to_string()))
    };
    let fingerprint = format!(
        "v1 variants={} per_class={per_class} always_look={always_look} marqo={} freepik={} mobilenet={} features={}",
        wanted_variants.join(","),
        model_id(&marqo_path),
        model_id(&models.join(Kind::Freepik.file())),
        args.get(3).map_or_else(String::new, |p| model_id(std::path::Path::new(p))),
        features_model_file.as_deref().map_or_else(String::new, |p| model_id(std::path::Path::new(p))),
    );
    let mut marqo = load(Kind::Marqo, marqo_path);
    let mut freepik = load(Kind::Freepik, models.join(Kind::Freepik.file()));
    let mut mobilenet = args.get(3).map(|p| load(Kind::Mobilenet, PathBuf::from(p)));
    let mut features_model = features_model_file.map(|p| load(Kind::Marqo, PathBuf::from(p)));
    if features_model.is_some() != features_file.is_some() {
        panic!("--features-model and --features go together");
    }
    // --resume: the finished images of a stopped run with the same fingerprint, and where its files end.
    let progress_path = PathBuf::from(format!("{}.progress", out.display()));
    let mut finished: std::collections::HashSet<String> = Default::default();
    let mut resumed_scored: std::collections::BTreeMap<String, usize> = Default::default();
    let mut resumed_missing = 0usize;
    let mut ends = (0u64, 0u64);
    let mut kept_lines: Vec<String> = Vec::new();
    if resume && out.exists() {
        let text = std::fs::read_to_string(&progress_path).unwrap_or_default();
        let mut lines = text.split_inclusive('\n');
        if lines.next().map(str::trim_end) == Some(format!("config\t{fingerprint}").as_str()) {
            for line in lines {
                // A line cut off by the stop isn't a finished image.
                let Some(line) = line.strip_suffix('\n') else { break };
                let f: Vec<&str> = line.splitn(5, '\t').collect();
                let (Some(o), Some(ft)) =
                    (f.first().and_then(|v| v.parse().ok()), f.get(1).and_then(|v| v.parse().ok()))
                else {
                    break;
                };
                if f.len() < 5 {
                    break;
                }
                ends = (o, ft);
                if f[2] == "1" {
                    *resumed_scored.entry(f[3].to_string()).or_default() += 1;
                } else {
                    resumed_missing += 1;
                }
                finished.insert(f[4].to_string());
                kept_lines.push(line.to_string());
            }
        } else {
            eprintln!("no stopped run with these settings to resume: starting again");
        }
    }
    let open_at = |path: &std::path::Path, len: u64| -> std::fs::File {
        use std::io::Seek;
        let mut f =
            std::fs::OpenOptions::new().create(true).write(true).truncate(len == 0).open(path).expect("open output");
        f.set_len(len).expect("trim output");
        f.seek(std::io::SeekFrom::End(0)).expect("seek output");
        f
    };
    let mut features_out =
        features_file.as_ref().map(|f| std::io::BufWriter::new(open_at(std::path::Path::new(f), ends.1)));
    let mut out = std::io::BufWriter::new(open_at(&out, ends.0));
    let mut progress = std::fs::File::create(&progress_path).expect("progress file");
    writeln!(progress, "config\t{fingerprint}").expect("progress file");
    for line in &kept_lines {
        writeln!(progress, "{line}").expect("progress file");
    }
    if !finished.is_empty() {
        eprintln!("resuming: {} images already done", finished.len());
    }
    // An image is finished once its records are written: flush them, then note it with where the files end.
    let mut checkpoint = |out: &mut std::io::BufWriter<std::fs::File>,
                          fo: &mut Option<std::io::BufWriter<std::fs::File>>,
                          scored: bool,
                          label: &str,
                          key: &str| {
        out.flush().expect("write results");
        let o = out.get_ref().metadata().map_or(0, |m| m.len());
        let ft = fo.as_mut().map_or(0, |f| {
            f.flush().expect("write features");
            f.get_ref().metadata().map_or(0, |m| m.len())
        });
        writeln!(progress, "{o}\t{ft}\t{}\t{label}\t{key}", u8::from(scored)).expect("progress file");
    };

    // (class folder, where the image is): a URL to fetch or a file to read.
    let mut sources: Vec<(String, String)> = Vec::new();
    if images.is_dir() {
        let mut classes: Vec<_> =
            std::fs::read_dir(&images).expect("images dir").flatten().filter(|e| e.path().is_dir()).collect();
        classes.sort_by_key(|e| e.file_name());
        for class_dir in classes {
            let label = class_dir.file_name().to_string_lossy().to_lowercase();
            for file in std::fs::read_dir(class_dir.path()).expect("class dir").flatten() {
                sources.push((label.clone(), file.path().to_string_lossy().to_string()));
            }
        }
    } else {
        for line in std::fs::read_to_string(&images).expect("list file").lines() {
            if let Some((label, url)) = line.split_once('\t') {
                sources.push((label.trim().to_lowercase(), url.trim().to_string()));
            }
        }
    }
    let unknown: std::collections::BTreeSet<_> =
        sources.iter().filter(|(l, _)| Class::of(l).is_none()).map(|(l, _)| l.clone()).collect();
    for label in &unknown {
        eprintln!("skipping unknown class folder ({label})");
    }
    // Public image links only (no token): follow redirects, as a browser would.
    let http = soulair::win::http::WinHttp::following_redirects().expect("WinHTTP");
    // Fetched into memory only; a picture is far below this.
    const MAX_IMAGE: usize = 50 * 1024 * 1024;
    let fetch = |src: &str| -> Option<Vec<u8>> {
        // https, or this machine's own address: unsafebench-serve.py serves UnsafeBench from memory there.
        if !src.starts_with("https://") && !src.starts_with("http://127.0.0.1:") {
            return std::fs::read(src).ok();
        }
        use soulair::core::api::Transport;
        let mut body = Vec::new();
        let status = http
            .download(src, None, &mut |chunk| {
                body.extend_from_slice(chunk);
                body.len() <= MAX_IMAGE
            })
            .ok()?;
        (status == 200).then_some(body)
    };
    let classes: std::collections::BTreeSet<_> = sources.iter().map(|(l, _)| l.clone()).collect();
    let target = if per_class == 0 { sources.len() } else { per_class * (classes.len() - unknown.len()) };
    let mut scored = resumed_scored;
    let started = std::time::Instant::now();
    let resumed: usize = scored.values().sum();
    let (mut done, mut skipped, mut missing) = (resumed, 0usize, resumed_missing);
    let pending: Vec<&(String, String)> =
        sources.iter().filter(|(l, src)| !unknown.contains(l) && !finished.contains(&progress_key(src))).collect();
    let mut pos = 0;
    while pos < pending.len() {
        // The next batch, fetched at once: sources in list order whose class still needs images. A source is only
        // taken while its class's scored images plus those already in the batch are under --per-class; at the first
        // one that depends on how the batch turns out, the batch ends, so the next batch starts there. That picks
        // exactly the images fetching one at a time would.
        let mut batch: Vec<&(String, String)> = Vec::new();
        let mut in_batch: std::collections::BTreeMap<&str, usize> = Default::default();
        while pos < pending.len() && batch.len() < fetchers {
            let item = pending[pos];
            if per_class > 0 {
                let have = scored.get(&item.0).copied().unwrap_or(0);
                if have >= per_class {
                    pos += 1;
                    continue;
                }
                let reserved = in_batch.entry(item.0.as_str()).or_default();
                if have + *reserved >= per_class {
                    break;
                }
                *reserved += 1;
            }
            batch.push(item);
            pos += 1;
        }
        let fetched: Vec<Option<Vec<u8>>> = std::thread::scope(|s| {
            let fetch = &fetch;
            let handles: Vec<_> = batch.iter().map(|(_, src)| s.spawn(move || fetch(src))).collect();
            handles.into_iter().map(|h| h.join().ok().flatten()).collect()
        });
        for ((label, src), bytes) in batch.into_iter().zip(fetched) {
            let label = label.clone();
            let key = progress_key(src);
            let Some(bytes) = bytes else {
                missing += 1;
                checkpoint(&mut out, &mut features_out, false, &label, &key);
                continue;
            };
            let id: String = Sha256::digest(&bytes).iter().take(8).map(|b| format!("{b:02x}")).collect();
            let Ok(img) = image::load_from_memory(&bytes) else {
                skipped += 1;
                checkpoint(&mut out, &mut features_out, false, &label, &key);
                continue;
            };
            drop(bytes);
            let rgba = img.to_rgba8();
            for (variant, frame) in variants(&rgba).into_iter().filter(|(v, _)| wanted_variants.iter().any(|w| w == v))
            {
                let (w, h) = (frame.width(), frame.height());
                let mips = Mips::new(bgra(&frame), w, h);
                let mut run = |px: &[u8], stride: usize, crop: (u32, u32, u32, u32), size: u32| {
                    let model = match size {
                        384 => Some(&mut marqo),
                        448 => Some(&mut freepik),
                        _ => mobilenet.as_mut(),
                    }?;
                    let mut out = model.probs(px, stride, crop).ok()?;
                    // The backbone's features after Marqo's five outputs (score_frame_with keeps them).
                    if size == 384
                        && let Some(f) = features_model.as_mut()
                    {
                        assert_eq!(out.len(), 5, "--features-model needs a --marqo with the add-on (five outputs)");
                        out.extend(f.probs(px, stride, crop).ok()?);
                    }
                    Some(out)
                };
                let layout = match variant {
                    "photo" => Layout::Photo,
                    "phone" => Layout::IosTiles,
                    _ => Layout::Page,
                };
                let regions = score_frame_with(&mips, layout, always_look, &mut run);
                let mut write = |r: Record| {
                    let _ = writeln!(out, "{}", serde_json::to_string(&r).unwrap());
                };
                if regions.is_empty() {
                    write(Record {
                        id: id.clone(),
                        label: label.clone(),
                        variant: variant.into(),
                        region: None,
                        marqo: None,
                        skin: None,
                        freepik: None,
                        mobilenet: None,
                        head: None,
                    });
                }
                for (i, s) in regions.into_iter().enumerate() {
                    if let (Some(fo), Some(f)) = (features_out.as_mut(), s.features.as_ref()) {
                        let line = serde_json::json!({"id": id, "variant": variant, "region": i, "f": f});
                        let _ = writeln!(fo, "{line}");
                    }
                    write(Record {
                        id: id.clone(),
                        label: label.clone(),
                        variant: variant.into(),
                        region: Some(i as u32),
                        marqo: s.marqo,
                        skin: Some(s.skin),
                        freepik: s.freepik,
                        mobilenet: s.mobilenet,
                        head: s.head,
                    });
                }
            }
            checkpoint(&mut out, &mut features_out, true, &label, &key);
            done += 1;
            *scored.entry(label).or_default() += 1;
            if done % 25 == 0 {
                let secs = started.elapsed().as_secs();
                let left = secs * target.saturating_sub(done) as u64 / (done - resumed).max(1) as u64;
                eprintln!("{done} of about {target} images scored ({} min, about {} min left)", secs / 60, left / 60);
            }
        }
    }
    out.flush().expect("write results");
    if let Some(fo) = features_out.as_mut() {
        fo.flush().expect("write features");
    }
    eprintln!(
        "done: {done} images scored in {} min, {skipped} couldn't be decoded, {missing} couldn't be fetched or read",
        started.elapsed().as_secs() / 60
    );

    /// A source as the progress file names it: unsafebench-serve.py's address changes port each run, so only its path.
    fn progress_key(src: &str) -> String {
        match src.strip_prefix("http://127.0.0.1:") {
            Some(rest) => rest.find('/').map_or_else(|| src.to_string(), |i| rest[i..].to_string()),
            None => src.to_string(),
        }
    }

    /// RGBA → BGRA, the capture's layout.
    fn bgra(img: &image::RgbaImage) -> Vec<u8> {
        let mut px = img.as_raw().clone();
        px.as_chunks_mut::<4>().0.iter_mut().for_each(|p| p.swap(0, 2));
        px
    }

    /// The image as a photo on its own, large on a fake 1920x1080 page, and small beside other cards.
    fn variants(img: &image::RgbaImage) -> Vec<(&'static str, image::RgbaImage)> {
        use image::imageops::{FilterType, overlay, resize};
        use image::{Rgba, RgbaImage};
        let fit = |max_w: u32, max_h: u32| {
            let k = (max_w as f32 / img.width() as f32).min(max_h as f32 / img.height() as f32).min(4.0);
            let (w, h) = (((img.width() as f32 * k) as u32).max(1), ((img.height() as f32 * k) as u32).max(1));
            resize(img, w, h, FilterType::Triangle)
        };
        // A plain page: cream background, a flat header bar and flat cards, like a site with one photo on it.
        let page = || {
            let mut p = RgbaImage::from_pixel(1920, 1080, Rgba([0xFB, 0xF7, 0xF0, 255]));
            for y in 0..72 {
                for x in 0..1920 {
                    p.put_pixel(x, y, Rgba([0xE6, 0xE6, 0xE6, 255]));
                }
            }
            p
        };
        let mut large = page();
        let big = fit(1100, 760);
        overlay(&mut large, &big, (1920 - big.width() as i64) / 2, 160);
        let mut small = page();
        for (x, y) in [(120i64, 200i64), (120, 520)] {
            let card = RgbaImage::from_pixel(520, 260, Rgba([0xFF, 0xFF, 0xFF, 255]));
            overlay(&mut small, &card, x, y);
        }
        let thumb = fit(360, 240);
        overlay(&mut small, &thumb, 1300, 300);
        // A phone's screen share (1170 x 2532, dark), the image across its width as in a feed or a full-screen
        // video, scored on iOS's crops (`Layout::IosTiles`).
        let mut phone = RgbaImage::from_pixel(1170, 2532, Rgba([0x10, 0x10, 0x10, 255]));
        let wide = fit(1170, 2532);
        overlay(&mut phone, &wide, (1170 - wide.width() as i64) / 2, (2532 - wide.height() as i64) / 2);
        vec![("photo", img.clone()), ("page", large), ("thumb", small), ("phone", phone)]
    }
}
