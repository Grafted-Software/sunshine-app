//! Finding what to classify on a desktop screen, and turning it into model input.
//!
//! A photo on a 1920x1080 screen is a small part of it, so classifying the whole screen sees almost nothing (every
//! model scored benign *and* borderline pages near 0 that way). Instead, find the regions that look like photos or
//! video and classify those. UI, text and gradients are rejected cheaply; a screen of code or documents has no regions
//! and costs no inference at all.

/// (x, y, width, height) in pixels.
pub type Rect = (u32, u32, u32, u32);

/// Grid cell size for the region finder, in pixels of the frame it's given (the ≤1024 px readback).
pub const CELL: usize = 8;
/// A photo cell has fewer than this share (percent) of horizontally adjacent pixels exactly equal. Rendered UI and
/// text sit on flat fills (identical neighbours, even after the GPU's box downscale); camera images almost never do.
const FLAT_MAX_PCT: usize = 20;
/// ...and at least this many distinct colours (4 bits per channel) among its 64 pixels, or this many distinct
/// brightness levels (5 bits) for black-and-white photos. Both reject smooth gradients, which aren't flat but change
/// little within a cell.
const MIN_COLORS: u32 = 10;
const MIN_LUMAS: u32 = 12;
/// Regions smaller than this many cells on a side are ignored (≈90 screen pixels at 1080p).
const MIN_CELLS: u32 = 6;
/// At least this share (percent) of a region's box must be photo cells.
const MIN_FILL_PCT: u32 = 35;
/// At most this many regions per frame, largest first. The scan scores a few new ones a tick and comes back for the
/// rest on a still screen (`Scanner::owed`), so a grid of photos is covered in full; until Nov 3 this was 6, and a
/// still gallery page past its six largest photos wasn't checked.
pub const MAX_REGIONS: usize = 24;
/// A smooth cell (not flat, too few colours) counts as photo when a photo cell reaches it through smooth cells within
/// this many steps. Skin, studio backdrops, blurred backgrounds and AI images are smooth, and on Oct 25 the blind
/// evaluation found no region for 14 to 30% of large photos on a page: only their detailed parts were photo cells, too
/// few or too scattered to make a region. A gradient on its own has no photo cell to grow from, so it's still rejected.
const SMOOTH_REACH: u16 = 16;

#[derive(Clone, Copy, PartialEq)]
enum Cell {
    /// Rendered UI or text: many identical neighbours.
    Flat,
    /// Not flat, but too few colours for a photo on its own: a gradient, or a smooth part of a photo.
    Smooth,
    Photo,
}

fn cell_kind(bgra: &[u8], stride: usize, cx: usize, cy: usize) -> Cell {
    let mut seen = [0u64; 64];
    let mut colors = 0u32;
    let mut lumas = 0u32;
    let mut luma_seen = 0u32;
    let (mut same, mut pairs) = (0usize, 0usize);
    for y in 0..CELL {
        let row = &bgra[(cy * CELL + y) * stride + cx * CELL * 4..][..CELL * 4];
        for x in 0..CELL {
            let p = &row[x * 4..x * 4 + 3];
            let q = ((p[2] >> 4) as usize) << 8 | ((p[1] >> 4) as usize) << 4 | (p[0] >> 4) as usize;
            if seen[q >> 6] & (1 << (q & 63)) == 0 {
                seen[q >> 6] |= 1 << (q & 63);
                colors += 1;
            }
            let l = (29 * p[0] as u32 + 150 * p[1] as u32 + 77 * p[2] as u32) >> 11;
            if luma_seen & (1 << l) == 0 {
                luma_seen |= 1 << l;
                lumas += 1;
            }
            if x > 0 {
                pairs += 1;
                same += (row[x * 4 - 4..x * 4 - 1] == *p) as usize;
            }
        }
    }
    if same * 100 >= pairs * FLAT_MAX_PCT {
        Cell::Flat
    } else if colors >= MIN_COLORS || lumas >= MIN_LUMAS {
        Cell::Photo
    } else {
        Cell::Smooth
    }
}

/// Rectangles that look like photos or video, largest first, in the frame's pixels.
pub fn photo_regions(bgra: &[u8], width: u32, height: u32, stride: usize) -> Vec<Rect> {
    let (gw, gh) = (width as usize / CELL, height as usize / CELL);
    if gw == 0 || gh == 0 {
        return Vec::new();
    }
    let mut kind = vec![Cell::Flat; gw * gh];
    for cy in 0..gh {
        for cx in 0..gw {
            kind[cy * gw + cx] = cell_kind(bgra, stride, cx, cy);
        }
    }
    // Photo cells, then the smooth cells they reach (`SMOOTH_REACH`), breadth first.
    let mut photo: Vec<bool> = kind.iter().map(|&k| k == Cell::Photo).collect();
    let mut queue: std::collections::VecDeque<(usize, u16)> =
        (0..gw * gh).filter(|&i| photo[i]).map(|i| (i, 0)).collect();
    while let Some((i, steps)) = queue.pop_front() {
        if steps == SMOOTH_REACH {
            continue;
        }
        let (x, y) = (i % gw, i / gw);
        let neighbours = [
            (x > 0).then(|| i - 1),
            (x + 1 < gw).then(|| i + 1),
            (y > 0).then(|| i - gw),
            (y + 1 < gh).then(|| i + gw),
        ];
        for j in neighbours.into_iter().flatten() {
            if !photo[j] && kind[j] == Cell::Smooth {
                photo[j] = true;
                queue.push_back((j, steps + 1));
            }
        }
    }
    // Close one-cell gaps (a patch of plain sky, a caption) so one photo stays one region.
    let at = |g: &[bool], x: isize, y: isize| {
        x >= 0 && y >= 0 && (x as usize) < gw && (y as usize) < gh && g[y as usize * gw + x as usize]
    };
    let dilated: Vec<bool> = (0..gw * gh)
        .map(|i| {
            let (x, y) = ((i % gw) as isize, (i / gw) as isize);
            (-1..=1).any(|dy| (-1..=1).any(|dx| at(&photo, x + dx, y + dy)))
        })
        .collect();
    let closed: Vec<bool> = (0..gw * gh)
        .map(|i| {
            let (x, y) = ((i % gw) as isize, (i / gw) as isize);
            (-1..=1).all(|dy| {
                (-1..=1).all(|dx| {
                    at(&dilated, x + dx, y + dy)
                        || !(0..gw as isize).contains(&(x + dx))
                        || !(0..gh as isize).contains(&(y + dy))
                })
            })
        })
        .collect();

    let mut label = vec![false; gw * gh];
    let mut regions = Vec::new();
    for start in 0..gw * gh {
        if !closed[start] || label[start] {
            continue;
        }
        let (mut x0, mut y0, mut x1, mut y1) = (usize::MAX, usize::MAX, 0, 0);
        let mut stack = vec![start];
        label[start] = true;
        while let Some(i) = stack.pop() {
            let (x, y) = (i % gw, i / gw);
            (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x), y1.max(y));
            let mut push = |j: usize| {
                if closed[j] && !label[j] {
                    label[j] = true;
                    stack.push(j);
                }
            };
            if x > 0 {
                push(i - 1);
            }
            if x + 1 < gw {
                push(i + 1);
            }
            if y > 0 {
                push(i - gw);
            }
            if y + 1 < gh {
                push(i + gw);
            }
        }
        let mut pieces = Vec::new();
        split(&photo, gw, (x0, y0, x1, y1), &mut pieces);
        for (x0, y0, x1, y1) in pieces {
            let (cw, ch) = ((x1 - x0 + 1) as u32, (y1 - y0 + 1) as u32);
            if cw < MIN_CELLS || ch < MIN_CELLS {
                continue;
            }
            let filled =
                (y0..=y1).flat_map(|y| (x0..=x1).map(move |x| (x, y))).filter(|&(x, y)| photo[y * gw + x]).count()
                    as u32;
            if filled * 100 < cw * ch * MIN_FILL_PCT {
                continue;
            }
            let c = CELL as u32;
            regions.push((x0 as u32 * c, y0 as u32 * c, cw * c, ch * c));
        }
    }
    regions.sort_by_key(|r| std::cmp::Reverse(r.2 * r.3));
    regions.truncate(MAX_REGIONS);
    regions
}

/// Cuts a closed region (inclusive cell box) along any full row or column with no photo cell, trimmed to its photo
/// cells. Closing bridges one-cell gaps, which also joins images a page sets a thin gutter apart (a Wikipedia photo
/// and the map under it); squashed into one square for the model, each would be judged at a fraction of its size.
/// A gap inside one photo (a patch of sky, a caption) doesn't span the whole box, so it isn't cut.
fn split(photo: &[bool], gw: usize, b: (usize, usize, usize, usize), out: &mut Vec<(usize, usize, usize, usize)>) {
    let (x0, y0, x1, y1) = b;
    let row = |y: usize| (x0..=x1).any(|x| photo[y * gw + x]);
    let col = |x: usize| (y0..=y1).any(|y| photo[y * gw + x]);
    let (Some(ty0), Some(ty1)) = ((y0..=y1).find(|&y| row(y)), (y0..=y1).rfind(|&y| row(y))) else { return };
    let (Some(tx0), Some(tx1)) = ((x0..=x1).find(|&x| col(x)), (x0..=x1).rfind(|&x| col(x))) else { return };
    if (tx0, ty0, tx1, ty1) != b {
        return split(photo, gw, (tx0, ty0, tx1, ty1), out);
    }
    if let Some(y) = (y0 + 1..y1).find(|&y| !row(y)) {
        split(photo, gw, (x0, y0, x1, y - 1), out);
        split(photo, gw, (x0, y + 1, x1, y1), out);
    } else if let Some(x) = (x0 + 1..x1).find(|&x| !col(x)) {
        split(photo, gw, (x0, y0, x - 1, y1), out);
        split(photo, gw, (x + 1, y0, x1, y1), out);
    } else {
        out.push(b);
    }
}

/// `crop` of a BGRA image squashed to `size`x`size` BGRA with the same sampling as `model_input`, so a region can be
/// kept for a later closer look after it has left the screen. `model_input` of the result over its full extent
/// samples it pixel for pixel, so the model sees the same values to within rounding.
pub fn squash_bgra(bgra: &[u8], stride: usize, crop: Rect, size: usize) -> Vec<u8> {
    let (cx, cy, cw, ch) = (crop.0 as f32, crop.1 as f32, crop.2.max(1) as f32, crop.3.max(1) as f32);
    let (max_x, max_y) = (crop.0 + crop.2.max(1) - 1, crop.1 + crop.3.max(1) - 1);
    let mut out = vec![255u8; size * size * 4];
    for oy in 0..size {
        let sy = (cy + (oy as f32 + 0.5) * ch / size as f32 - 0.5).clamp(cy, max_y as f32);
        let (y0, fy) = (sy.floor() as u32, sy.fract());
        let y1 = (y0 + 1).min(max_y);
        for ox in 0..size {
            let sx = (cx + (ox as f32 + 0.5) * cw / size as f32 - 0.5).clamp(cx, max_x as f32);
            let (x0, fx) = (sx.floor() as u32, sx.fract());
            let x1 = (x0 + 1).min(max_x);
            for c in 0..3 {
                let px = |x: u32, y: u32| bgra[y as usize * stride + x as usize * 4 + c] as f32;
                let top = px(x0, y0) * (1.0 - fx) + px(x1, y0) * fx;
                let bottom = px(x0, y1) * (1.0 - fx) + px(x1, y1) * fx;
                out[(oy * size + ox) * 4 + c] = (top * (1.0 - fy) + bottom * fy).round() as u8;
            }
        }
    }
    out
}

/// Share of pixels in `crop` whose colour falls in the classic skin range (YCbCr, Chai & Ngan 1999). Cheap; used only
/// to decide whether the second model should look, never as a score.
pub fn skin_fraction(bgra: &[u8], stride: usize, crop: Rect) -> f32 {
    let (x0, y0, w, h) = crop;
    let (mut skin, mut n) = (0u32, 0u32);
    for y in (y0..y0 + h).step_by(2) {
        for x in (x0..x0 + w).step_by(2) {
            let p = &bgra[y as usize * stride + x as usize * 4..][..3];
            let (b, g, r) = (p[0] as f32, p[1] as f32, p[2] as f32);
            let cb = 128.0 - 0.168_736 * r - 0.331_264 * g + 0.5 * b;
            let cr = 128.0 + 0.5 * r - 0.418_688 * g - 0.081_312 * b;
            skin += ((133.0..=173.0).contains(&cr) && (77.0..=127.0).contains(&cb)) as u32;
            n += 1;
        }
    }
    if n == 0 { 0.0 } else { skin as f32 / n as f32 }
}

/// One model's input: the crop squashed to `size`x`size` (bilinear), RGB, `(x/255 - mean) / std`, NCHW float.
/// Crops are read from the mip level that leaves them between 1x and 2x the model size, so plain bilinear is enough.
pub fn model_input(bgra: &[u8], stride: usize, crop: Rect, size: usize, mean: [f32; 3], std: [f32; 3]) -> Vec<f32> {
    let (cx, cy, cw, ch) = (crop.0 as f32, crop.1 as f32, crop.2.max(1) as f32, crop.3.max(1) as f32);
    let (max_x, max_y) = (crop.0 + crop.2.max(1) - 1, crop.1 + crop.3.max(1) - 1);
    let plane = size * size;
    let mut out = vec![0f32; 3 * plane];
    for oy in 0..size {
        let sy = (cy + (oy as f32 + 0.5) * ch / size as f32 - 0.5).clamp(cy, max_y as f32);
        let (y0, fy) = (sy.floor() as u32, sy.fract());
        let y1 = (y0 + 1).min(max_y);
        for ox in 0..size {
            let sx = (cx + (ox as f32 + 0.5) * cw / size as f32 - 0.5).clamp(cx, max_x as f32);
            let (x0, fx) = (sx.floor() as u32, sx.fract());
            let x1 = (x0 + 1).min(max_x);
            for c in 0..3 {
                // BGRA in memory: R is byte 2, G byte 1, B byte 0.
                let px = |x: u32, y: u32| bgra[y as usize * stride + x as usize * 4 + 2 - c] as f32;
                let top = px(x0, y0) * (1.0 - fx) + px(x1, y0) * fx;
                let bottom = px(x0, y1) * (1.0 - fx) + px(x1, y1) * fx;
                let v = (top * (1.0 - fy) + bottom * fy) / 255.0;
                out[c * plane + oy * size + ox] = (v - mean[c]) / std[c];
            }
        }
    }
    out
}

/// The mip level to read a region from: the smallest copy whose long edge is still at least `model_size` (level 0
/// when the region is smaller than that). `region_edge` is the long edge at level 0.
pub fn region_level(region_edge: u32, model_size: u32, levels: u32) -> u32 {
    let mut l = 0;
    while l + 1 < levels && (region_edge >> (l + 1)) >= model_size {
        l += 1;
    }
    l
}

/// A rectangle at mip level `from` expressed at level `to`. Going to a smaller level rounds outwards, so the region
/// is never cut; the caller clips to the level's size.
pub fn rect_at_level(r: Rect, from: u32, to: u32) -> Rect {
    if to <= from {
        let k = from - to;
        return (r.0 << k, r.1 << k, r.2 << k, r.3 << k);
    }
    let k = to - from;
    let (x0, y0) = (r.0 >> k, r.1 >> k);
    let up = |v: u32| (v + (1 << k) - 1) >> k;
    let (x1, y1) = (up(r.0 + r.2).max(x0 + 1), up(r.1 + r.3).max(y0 + 1));
    (x0, y0, x1 - x0, y1 - y0)
}

/// A rectangle in an upright (rotated for display) image back to the unrotated surface it came from. `w`/`h` are
/// the upright image's size; the inverse of `image::rotate_bgra`.
pub fn unrotate_rect(r: Rect, w: u32, h: u32, rotation: i32) -> Rect {
    use super::image::{ROTATE90, ROTATE180, ROTATE270};
    let (x, y, rw, rh) = r;
    match rotation {
        // 90: raw (x, y) went to upright (h_raw - 1 - y, x), and upright width = h_raw.
        ROTATE90 => (y, w - x - rw, rh, rw),
        ROTATE180 => (w - x - rw, h - y - rh, rw, rh),
        ROTATE270 => (h - y - rh, x, rh, rw),
        _ => r,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::image::{ROTATE90, ROTATE180, ROTATE270, rotate_bgra};

    /// A white "UI" frame with black text-like stripes, a smooth gradient, and one noisy "photo".
    fn screen() -> (Vec<u8>, u32, u32) {
        let (w, h) = (320u32, 200u32);
        let mut v = vec![255u8; (w * h * 4) as usize];
        let mut seed = 12345u32;
        for y in 0..h {
            for x in 0..w {
                let i = ((y * w + x) * 4) as usize;
                if (180..300).contains(&x) && (40..160).contains(&y) {
                    // Photo: pseudo-random colours.
                    for c in 0..3 {
                        seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12345);
                        v[i + c] = (seed >> 16) as u8;
                    }
                } else if (10..150).contains(&x) && y % 12 < 3 {
                    // Text lines.
                    v[i..i + 3].copy_from_slice(&[0, 0, 0]);
                } else if y >= 170 {
                    // A horizontal gradient bar.
                    let g = (x * 255 / w) as u8;
                    v[i..i + 3].copy_from_slice(&[g, g / 2, 255 - g]);
                }
            }
        }
        (v, w, h)
    }

    #[test]
    fn finds_only_the_photo() {
        let (v, w, h) = screen();
        let r = photo_regions(&v, w, h, w as usize * 4);
        assert_eq!(r.len(), 1, "{r:?}");
        let (x, y, rw, rh) = r[0];
        assert!(x <= 184 && y <= 40 && x + rw >= 296 && y + rh >= 160, "{r:?}");
        assert!(x >= 168 && rw <= 136, "{r:?}");
    }

    /// Noise in `rects` (x, y, w, h) on a white frame.
    fn photos(w: u32, h: u32, rects: &[Rect]) -> Vec<u8> {
        let mut v = vec![255u8; (w * h * 4) as usize];
        let mut seed = 777u32;
        for &(rx, ry, rw, rh) in rects {
            for y in ry..ry + rh {
                for x in rx..rx + rw {
                    let i = ((y * w + x) * 4) as usize;
                    for c in 0..3 {
                        seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12345);
                        v[i + c] = (seed >> 16) as u8;
                    }
                }
            }
        }
        v
    }

    #[test]
    fn a_grid_of_thumbnails_is_found_whole() {
        // A gallery page: 4 x 4 thumbnails of 104 px with 24 px gutters. Until Nov 3 only the six largest came back.
        let (w, h) = (560u32, 560u32);
        let rects: Vec<Rect> = (0..16).map(|k| (24 + (k % 4) * 128, 24 + (k / 4) * 128, 104, 104)).collect();
        let v = photos(w, h, &rects);
        let r = photo_regions(&v, w, h, w as usize * 4);
        assert_eq!(r.len(), 16, "{r:?}");
    }

    #[test]
    fn a_gutter_separates_images() {
        // A photo with a map 5 px under it (the Wikipedia infobox), and two photos side by side 6 px apart.
        let (w, h) = (320u32, 320u32);
        let v = photos(w, h, &[(40, 16, 120, 160), (40, 181, 120, 100), (200, 40, 50, 80), (256, 40, 50, 80)]);
        let mut r = photo_regions(&v, w, h, w as usize * 4);
        r.sort();
        assert_eq!(r.len(), 4, "{r:?}");
        let (x, y, rw, rh) = r[0];
        assert!(x <= 40 && y <= 16 && x + rw >= 160 && y + rh >= 176 && y + rh <= 184, "{r:?}");
    }

    #[test]
    fn a_gap_inside_a_photo_does_not_split_it() {
        // A flat patch (sky) inside the photo, not spanning it.
        let (w, h) = (200u32, 200u32);
        let mut v = photos(w, h, &[(40, 40, 120, 120)]);
        for y in 90..98 {
            for x in 40..120 {
                v[((y * w + x) * 4) as usize..][..3].copy_from_slice(&[230, 200, 150]);
            }
        }
        assert_eq!(photo_regions(&v, w, h, w as usize * 4).len(), 1);
    }

    /// A smooth photo on a flat page: a gentle gradient with a little noise (so neighbours differ, as in any camera or
    /// AI image), detailed only in bands at the top and bottom (hair, a patterned floor). `bands` false: no detail.
    fn smooth_photo(bands: bool) -> (Vec<u8>, u32, u32) {
        let (w, h) = (320u32, 320u32);
        let mut v = [240u8, 247, 251, 255].repeat((w * h) as usize);
        let mut seed = 99u32;
        for y in 40..280u32 {
            for x in 40..280u32 {
                let i = ((y * w + x) * 4) as usize;
                seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12345);
                let noisy = bands && !(64..256).contains(&y);
                for c in 0..3 {
                    v[i + c] = if noisy {
                        (seed >> (8 + c * 5)) as u8
                    } else {
                        (110 + (y - 40) / 4 + c as u32 * 20 + (seed >> (20 + c)) % 2) as u8
                    };
                }
            }
        }
        (v, w, h)
    }

    #[test]
    fn a_smooth_photo_is_found_whole() {
        let (v, w, h) = smooth_photo(true);
        let r = photo_regions(&v, w, h, w as usize * 4);
        assert_eq!(r.len(), 1, "{r:?}");
        let (x, y, rw, rh) = r[0];
        assert!(x <= 40 && y <= 40 && x + rw >= 280 && y + rh >= 280, "{r:?}");
        // With no detailed part, it's a gradient: still rejected.
        let (v, w, h) = smooth_photo(false);
        assert!(photo_regions(&v, w, h, w as usize * 4).is_empty());
    }

    #[test]
    fn squash_then_model_input_matches_model_input() {
        let (w, h) = (37u32, 23u32);
        let v = photos(w, h, &[(0, 0, w, h)]);
        let crop = (3, 2, 30, 19);
        let direct = model_input(&v, w as usize * 4, crop, 16, [0.5; 3], [0.5; 3]);
        let kept = squash_bgra(&v, w as usize * 4, crop, 16);
        let via = model_input(&kept, 16 * 4, (0, 0, 16, 16), 16, [0.5; 3], [0.5; 3]);
        // Rounding to a byte: at most half a level, over std 0.5.
        assert!(direct.iter().zip(&via).all(|(a, b)| (a - b).abs() <= 1.0 / 255.0 + 1e-5));
    }

    #[test]
    fn blank_and_tiny_frames_have_no_regions() {
        assert!(photo_regions(&[255u8; 64 * 64 * 4], 64, 64, 256).is_empty());
        assert!(photo_regions(&[0u8; 4 * 4 * 4], 4, 4, 16).is_empty());
    }

    #[test]
    fn skin() {
        let tone = [120u8, 150, 210, 255].repeat(16); // BGRA, a light skin tone
        assert!(skin_fraction(&tone, 16, (0, 0, 4, 4)) > 0.99);
        let blue = [220u8, 120, 40, 255].repeat(16);
        assert!(skin_fraction(&blue, 16, (0, 0, 4, 4)) < 0.01);
    }

    #[test]
    fn input_layout() {
        // 2x1 image: left pure red, right pure blue (BGRA).
        let img = [0u8, 0, 255, 255, 255, 0, 0, 255];
        let t = model_input(&img, 8, (0, 0, 2, 1), 4, [0.0; 3], [1.0; 3]);
        assert_eq!(t.len(), 3 * 16);
        assert_eq!((t[0], t[16], t[32]), (1.0, 0.0, 0.0)); // top-left is red: R plane first
        assert_eq!((t[3], t[19], t[35]), (0.0, 0.0, 1.0)); // top-right is blue
        let n = model_input(&img, 8, (0, 0, 2, 1), 2, [0.5; 3], [0.5; 3]);
        assert_eq!(n[0], 1.0);
        assert_eq!(n[1], -1.0); // R at top-right (blue pixel): (0 - 0.5) / 0.5
    }

    /// Same values as `scripts/eval-models.py`'s `model_input` on the same image, so calibration done there carries
    /// over to the app. Update both together.
    #[test]
    fn matches_eval_harness() {
        let (w, h) = (7usize, 5usize);
        let mut bgra = vec![0u8; w * h * 4];
        for y in 0..h {
            for x in 0..w {
                for c in 0..3 {
                    // RGB value ((y*7 + x)*3 + c) * 7 % 256, stored as BGRA.
                    bgra[(y * w + x) * 4 + 2 - c] = ((((y * w + x) * 3 + c) * 7) % 256) as u8;
                }
            }
        }
        let t = model_input(&bgra, w * 4, (0, 0, 7, 5), 4, [0.5; 3], [0.5; 3]);
        let at = |c: usize, y: usize, x: usize| t[c * 16 + y * 4 + x];
        for (got, want) in
            [(at(0, 0, 0), -0.79412), (at(1, 1, 2), 0.52549), (at(2, 3, 3), 0.48824), (at(0, 2, 1), 0.36863)]
        {
            assert!((got - want).abs() < 1e-4, "{got} vs {want}");
        }
    }

    #[test]
    fn rect_levels() {
        assert_eq!(rect_at_level((10, 20, 30, 40), 1, 0), (20, 40, 60, 80));
        assert_eq!(rect_at_level((10, 20, 30, 40), 1, 1), (10, 20, 30, 40));
        // Halving rounds outwards: x 10..40 → 5..20, y 21..62 → 10..31.
        assert_eq!(rect_at_level((10, 21, 30, 41), 1, 2), (5, 10, 15, 21));
        assert_eq!(rect_at_level((3, 3, 1, 1), 0, 3), (0, 0, 1, 1));
    }

    #[test]
    fn levels() {
        assert_eq!(region_level(300, 384, 3), 0);
        assert_eq!(region_level(800, 384, 3), 1);
        assert_eq!(region_level(1920, 384, 3), 2); // capped by the levels allocated
        assert_eq!(region_level(1920, 448, 5), 2);
    }

    #[test]
    fn unrotate_matches_rotate() {
        // Mark one raw pixel, rotate the image, and check the upright rect maps back onto it.
        let (rw, rh) = (5u32, 3u32);
        for rot in [ROTATE90, ROTATE180, ROTATE270, 1] {
            let mut raw = vec![0u8; (rw * rh * 4) as usize];
            let (px, py) = (3u32, 1u32);
            raw[((py * rw + px) * 4) as usize] = 9;
            let (up, w, h) = rotate_bgra(&raw, rw, rh, rot);
            let i = up.iter().step_by(4).position(|&b| b == 9).unwrap() as u32;
            let (ux, uy) = (i % w, i / w);
            assert_eq!(unrotate_rect((ux, uy, 1, 1), w, h, rot), (px, py, 1, 1), "rotation {rot}");
        }
    }
}
