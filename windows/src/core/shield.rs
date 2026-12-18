//! Sunshine Shield's rules that don't touch Windows (Dec 17, the owner's design): when the cover may go up again after
//! it was closed, and when the content behind it has passed.

/// Clean scans in a row, each of a screen that changed, before the cover says the content has passed. A changed screen
/// is required because a browser stops drawing a window that's fully covered and protected video captures black: a
/// frozen frame proves nothing.
pub const CLEAR_SCANS: u32 = 2;

/// How often the scan looks while the cover is up, so it can tell sooner that the content has passed.
pub const SCAN_MS: u32 = 2_000;

/// The tuning's `shieldWindowMinutes` when it says nothing: after the cover is closed it doesn't go up again for this
/// long, and what's seen meanwhile is reported as usual.
pub const WINDOW_MS: i64 = 5 * 60_000;

/// Whether the cover may go up at `now`, given when it was last closed.
pub fn may_raise(now: i64, closed_at: Option<i64>, window_ms: i64) -> bool {
    closed_at.is_none_or(|c| now - c >= window_ms)
}

/// Watches the scans behind the cover for the content to pass.
#[derive(Default)]
pub struct Watch {
    clean: u32,
}

impl Watch {
    /// One scan: `flagged` at review level or above, `changed` the screen was new. Returns whether it has passed.
    pub fn observe(&mut self, flagged: bool, changed: bool) -> bool {
        if flagged {
            self.clean = 0;
        } else if changed {
            self.clean += 1;
        }
        self.clean >= CLEAR_SCANS
    }
}

/// One step of an SVG path outline, in the path's own units.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Seg {
    Move(f32, f32),
    Line(f32, f32),
    Cubic([f32; 6]),
    Close,
}

/// The `M`, `L`, `C` and `Z` commands of an SVG path (absolute only: what the Shield mark uses).
pub fn svg_path(d: &str) -> Vec<Seg> {
    let mut out = Vec::new();
    let mut cmd = ' ';
    let mut nums: Vec<f32> = Vec::new();
    let flush = |cmd: char, nums: &mut Vec<f32>, out: &mut Vec<Seg>| {
        match cmd {
            'M' => nums
                .as_chunks::<2>()
                .0
                .iter()
                .enumerate()
                .for_each(|(i, p)| out.push(if i == 0 { Seg::Move(p[0], p[1]) } else { Seg::Line(p[0], p[1]) })),
            'L' => nums.as_chunks::<2>().0.iter().for_each(|p| out.push(Seg::Line(p[0], p[1]))),
            'C' => {
                nums.as_chunks::<6>().0.iter().for_each(|p| out.push(Seg::Cubic([p[0], p[1], p[2], p[3], p[4], p[5]])))
            }
            'Z' | 'z' => out.push(Seg::Close),
            _ => {}
        }
        nums.clear();
    };
    for token in d.replace(',', " ").split_whitespace() {
        let (head, rest) =
            token.split_at(token.chars().next().map_or(0, |c| if c.is_ascii_alphabetic() { 1 } else { 0 }));
        if !head.is_empty() {
            flush(cmd, &mut nums, &mut out);
            cmd = head.chars().next().unwrap_or(' ');
        }
        if let Ok(n) = rest.parse::<f32>() {
            nums.push(n);
        }
    }
    flush(cmd, &mut nums, &mut out);
    out
}

/// The owner's Shield mark (Dec 17): a shield with a light outline and a sun, on a 1000-unit square. Since Dec 18 the
/// "dune" colours (the owner's pick): sand-amber shield, cream outline, white sun, flat here where the icon has gradients.
/// Each shape's left half is a shade lighter than its right. Colours are 0xRRGGBB.
pub mod mark {
    pub const OUTER: &str = "M 500 125 C 514 125, 526 135, 548 150 C 618 196, 706 213, 778 216 C 799 217, 812.5 231, 812.5 252 L 812.5 505 C 812.5 676, 682 798, 522 869 C 508 875, 492 875, 478 869 C 318 798, 187.5 676, 187.5 505 L 187.5 252 C 187.5 231, 201 217, 222 216 C 294 213, 382 196, 452 150 C 474 135, 486 125, 500 125 Z";
    pub const OUTLINE: &str = "M 500 190 C 511 190, 522 197, 540 209 C 600 247, 675 262, 735 266 C 747 267, 754 275, 754 287 L 754 503 C 754 643, 646 745, 514 806 C 505 810, 495 810, 486 806 C 354 745, 246 643, 246 503 L 246 287 C 246 275, 253 267, 265 266 C 325 262, 400 247, 460 209 C 478 197, 489 190, 500 190 Z";
    pub const INNER: &str = "M 500 222 C 509 222, 519 228, 535 238 C 589 272, 656 286, 710 290 C 720 291, 726 298, 726 308 L 726 502 C 726 626, 629 717, 512 772 C 504 776, 496 776, 488 772 C 371 717, 274 626, 274 502 L 274 308 C 274 298, 280 291, 290 290 C 344 286, 411 272, 465 238 C 481 228, 491 222, 500 222 Z";
    /// (left, right) halves.
    pub const OUTER_FILL: (u32, u32) = (0xE9A85E, 0xD9934A);
    pub const OUTLINE_STROKE: (u32, u32) = (0xFFF3DD, 0xFBE7C6);
    pub const OUTLINE_WIDTH: f32 = 7.0;
    pub const INNER_FILL: (u32, u32) = (0xF7CB86, 0xEFB869);
    pub const SUN: u32 = 0xFFFAF0;
    pub const SUN_RADIUS: f32 = 97.0;
    /// 16 rays, 22.5° apart, each a rounded bar from 325 to 381 above the centre, 19 wide.
    pub const RAYS: u32 = 16;
    pub const RAY: (f32, f32, f32, f32) = (490.5, 325.0, 509.5, 381.0);
    pub const UNITS: f32 = 1000.0;
    /// The shield's own box, for laying it out without its empty margin.
    pub const BOUNDS: (f32, f32, f32, f32) = (187.5, 125.0, 812.5, 875.0);
}

/// The small Shield (Dec 18): the shield's outline, its left half `shield` and its right a shade darker, with a white
/// sun of 8 rays, drawn for 16 to 64 px (the tray, the settings window). The shield's colour is the tray's status.
/// Straight RGBA, `size` pixels square.
pub fn small_icon_rgba(size: u32, shield: [u8; 3]) -> Vec<u8> {
    let sun = rgb(mark::SUN);
    let right = shield.map(|c| (c as f32 * 0.9) as u8);
    // The design's box (`small-shield.svg`): the shield fills the height, centred.
    let (x0, y0, span) = (150.0f32, 110.0f32, 780.0f32);
    let k = span / size as f32;
    let ox = x0 - (span - 700.0) / 2.0;
    let poly = flatten(&svg_path(mark::OUTER));
    let (cx, cy) = (500.0f32, 495.0f32);
    let mut out = vec![0u8; (size * size * 4) as usize];
    const N: u32 = 4;
    for y in 0..size {
        for x in 0..size {
            let (mut r, mut g, mut b, mut hits) = (0u32, 0u32, 0u32, 0u32);
            for sy in 0..N {
                for sx in 0..N {
                    let px = ox + (x as f32 + (sx as f32 + 0.5) / N as f32) * k;
                    let py = y0 + (y as f32 + (sy as f32 + 0.5) / N as f32) * k;
                    if !inside(&poly, px, py) {
                        continue;
                    }
                    let (dx, dy) = (px - cx, py - cy);
                    let on_sun = (dx * dx + dy * dy).sqrt() <= 100.0
                        || (0..8).any(|i| {
                            let a = i as f32 * std::f32::consts::FRAC_PI_4;
                            // Up from the centre, turned: a bar from 122 to 210 out, 46 wide with round ends.
                            let along = -(dx * a.sin() - dy * a.cos());
                            let across = dx * a.cos() + dy * a.sin();
                            let t = along.clamp(122.0 + 23.0, 210.0 - 23.0);
                            ((along - t).powi(2) + across.powi(2)).sqrt() <= 23.0
                        });
                    let c = if on_sun {
                        sun
                    } else if px < 500.0 {
                        shield
                    } else {
                        right
                    };
                    r += c[0] as u32;
                    g += c[1] as u32;
                    b += c[2] as u32;
                    hits += 1;
                }
            }
            if let (Some(r), Some(g), Some(b)) = (r.checked_div(hits), g.checked_div(hits), b.checked_div(hits)) {
                let i = ((y * size + x) * 4) as usize;
                out[i..i + 4].copy_from_slice(&[r as u8, g as u8, b as u8, (hits * 255 / (N * N)) as u8]);
            }
        }
    }
    out
}

fn rgb(c: u32) -> [u8; 3] {
    [(c >> 16) as u8, (c >> 8) as u8, c as u8]
}

/// A path's outline as points, each curve cut into 16 lines.
fn flatten(segs: &[Seg]) -> Vec<(f32, f32)> {
    let mut pts: Vec<(f32, f32)> = Vec::new();
    for s in segs {
        match *s {
            Seg::Move(x, y) | Seg::Line(x, y) => pts.push((x, y)),
            Seg::Cubic([x1, y1, x2, y2, x, y]) => {
                let (x0, y0) = pts.last().copied().unwrap_or((x, y));
                for i in 1..=16 {
                    let t = i as f32 / 16.0;
                    let u = 1.0 - t;
                    let (a, b, c, d) = (u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t);
                    pts.push((a * x0 + b * x1 + c * x2 + d * x, a * y0 + b * y1 + c * y2 + d * y));
                }
            }
            Seg::Close => {}
        }
    }
    pts
}

/// Even-odd point in polygon.
fn inside(poly: &[(f32, f32)], x: f32, y: f32) -> bool {
    let mut odd = false;
    let mut j = poly.len().saturating_sub(1);
    for i in 0..poly.len() {
        let ((xi, yi), (xj, yj)) = (poly[i], poly[j]);
        if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi {
            odd = !odd;
        }
        j = i;
    }
    odd
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_cover_waits_out_its_window_after_closing() {
        assert!(may_raise(1_000, None, WINDOW_MS));
        assert!(!may_raise(10_000 + WINDOW_MS - 1, Some(10_000), WINDOW_MS));
        assert!(may_raise(10_000 + WINDOW_MS, Some(10_000), WINDOW_MS));
        assert!(may_raise(10_000, Some(10_000), 0));
    }

    #[test]
    fn content_has_passed_only_after_clean_scans_of_a_changing_screen() {
        let mut w = Watch::default();
        assert!(!w.observe(false, true));
        // A frozen frame (a covered browser, black DRM video) neither counts nor resets.
        assert!(!w.observe(false, false));
        assert!(w.observe(false, true));
        // Flagged again: start over.
        assert!(!w.observe(true, true));
        assert!(!w.observe(false, true));
        assert!(w.observe(false, true));
    }

    #[test]
    fn the_small_shield_is_opaque_inside_and_clear_at_the_corners() {
        let px = small_icon_rgba(32, [233, 168, 94]);
        let at = |x: usize, y: usize| &px[(y * 32 + x) * 4..(y * 32 + x) * 4 + 4];
        assert_eq!(at(0, 0)[3], 0);
        assert_eq!(at(31, 31)[3], 0);
        // The sun's centre.
        assert_eq!(at(16, 15), &[255, 250, 240, 255]);
        // Shield, left of the sun.
        assert_eq!(at(7, 12)[3], 255);
    }

    #[test]
    fn the_shield_mark_paths_read_as_closed_curves() {
        for d in [mark::OUTER, mark::OUTLINE, mark::INNER] {
            let segs = svg_path(d);
            assert!(matches!(segs.first(), Some(Seg::Move(x, _)) if *x == 500.0));
            assert_eq!(segs.last(), Some(&Seg::Close));
            assert_eq!(segs.iter().filter(|s| matches!(s, Seg::Cubic(_))).count(), 9);
            assert_eq!(segs.iter().filter(|s| matches!(s, Seg::Line(..))).count(), 2);
        }
        assert_eq!(svg_path("M 1 2 L 3 4 Z"), vec![Seg::Move(1.0, 2.0), Seg::Line(3.0, 4.0), Seg::Close]);
        assert_eq!(
            svg_path("M 1,2 C 3,4 5,6 7,8"),
            vec![Seg::Move(1.0, 2.0), Seg::Cubic([3.0, 4.0, 5.0, 6.0, 7.0, 8.0])]
        );
    }
}
