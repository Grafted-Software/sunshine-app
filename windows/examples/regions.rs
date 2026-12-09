//! Dev tool: runs the photo-region finder on PNG screenshots, the way the agent does (box-downscaled to the model
//! level), and prints the regions in screenshot pixels with their skin share.
//! `cargo run --example regions -- shot1.png shot2.png`

use soulair::core::image::{MODEL_MAX_EDGE, mip_size, model_level};
use soulair::core::vision::{photo_regions, skin_fraction};

fn load(path: &str) -> (Vec<u8>, u32, u32) {
    let decoder = png::Decoder::new(std::io::BufReader::new(std::fs::File::open(path).expect("open")));
    let mut reader = decoder.read_info().expect("png");
    let mut buf = vec![0; reader.output_buffer_size().expect("size")];
    let info = reader.next_frame(&mut buf).expect("frame");
    let ch = info.color_type.samples();
    let mut bgra = Vec::with_capacity((info.width * info.height * 4) as usize);
    for p in buf[..info.buffer_size()].chunks(ch) {
        bgra.extend_from_slice(&[p[2], p[1], p[0], 255]);
    }
    (bgra, info.width, info.height)
}

/// What GenerateMips does: average 2x2 blocks, once per level.
fn halve(src: &[u8], w: u32, h: u32) -> (Vec<u8>, u32, u32) {
    let (nw, nh) = (mip_size(w, 1), mip_size(h, 1));
    let mut out = vec![0u8; (nw * nh * 4) as usize];
    for y in 0..nh {
        for x in 0..nw {
            for c in 0..4 {
                let s: u32 = [(0, 0), (1, 0), (0, 1), (1, 1)]
                    .iter()
                    .map(|(dx, dy)| {
                        src[(((2 * y + dy).min(h - 1) * w + (2 * x + dx).min(w - 1)) * 4 + c) as usize] as u32
                    })
                    .sum();
                out[((y * nw + x) * 4 + c) as usize] = ((s + 2) / 4) as u8;
            }
        }
    }
    (out, nw, nh)
}

fn main() {
    for path in std::env::args().skip(1) {
        let (mut img, mut w, mut h) = load(&path);
        let (w0, level) = (w, model_level(w, h));
        for _ in 0..level {
            (img, w, h) = halve(&img, w, h);
        }
        assert!(w.max(h) <= MODEL_MAX_EDGE);
        let scale = w0 as f32 / w as f32;
        let t = std::time::Instant::now();
        let regions = photo_regions(&img, w, h, w as usize * 4);
        let ms = t.elapsed().as_secs_f32() * 1000.0;
        let shown: Vec<String> = regions
            .iter()
            .map(|r| {
                let s = |v: u32| (v as f32 * scale) as u32;
                format!(
                    "({},{},{},{}) skin={:.2}",
                    s(r.0),
                    s(r.1),
                    s(r.2),
                    s(r.3),
                    skin_fraction(&img, w as usize * 4, *r)
                )
            })
            .collect();
        println!("{path}\t{ms:.1}ms\t{}", shown.join(" "));
    }
}
