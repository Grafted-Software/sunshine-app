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

/// The owner's Shield mark (Dec 17): a dark green shield with a sage outline and an amber sun, on a 1000-unit square.
/// Each shape's left half is a shade lighter than its right. Colours are 0xRRGGBB.
pub mod mark {
    pub const OUTER: &str = "M 500 125 C 514 125, 526 135, 548 150 C 618 196, 706 213, 778 216 C 799 217, 812.5 231, 812.5 252 L 812.5 505 C 812.5 676, 682 798, 522 869 C 508 875, 492 875, 478 869 C 318 798, 187.5 676, 187.5 505 L 187.5 252 C 187.5 231, 201 217, 222 216 C 294 213, 382 196, 452 150 C 474 135, 486 125, 500 125 Z";
    pub const OUTLINE: &str = "M 500 190 C 511 190, 522 197, 540 209 C 600 247, 675 262, 735 266 C 747 267, 754 275, 754 287 L 754 503 C 754 643, 646 745, 514 806 C 505 810, 495 810, 486 806 C 354 745, 246 643, 246 503 L 246 287 C 246 275, 253 267, 265 266 C 325 262, 400 247, 460 209 C 478 197, 489 190, 500 190 Z";
    pub const INNER: &str = "M 500 222 C 509 222, 519 228, 535 238 C 589 272, 656 286, 710 290 C 720 291, 726 298, 726 308 L 726 502 C 726 626, 629 717, 512 772 C 504 776, 496 776, 488 772 C 371 717, 274 626, 274 502 L 274 308 C 274 298, 280 291, 290 290 C 344 286, 411 272, 465 238 C 481 228, 491 222, 500 222 Z";
    /// (left, right) halves.
    pub const OUTER_FILL: (u32, u32) = (0x354B3B, 0x27382B);
    pub const OUTLINE_STROKE: (u32, u32) = (0x5E7D63, 0x5B7960);
    pub const OUTLINE_WIDTH: f32 = 6.0;
    pub const INNER_FILL: (u32, u32) = (0x435B48, 0x34483A);
    pub const SUN: u32 = 0xEDA445;
    pub const SUN_RADIUS: f32 = 97.0;
    /// 16 rays, 22.5° apart, each a rounded bar from 325 to 381 above the centre, 19 wide.
    pub const RAYS: u32 = 16;
    pub const RAY: (f32, f32, f32, f32) = (490.5, 325.0, 509.5, 381.0);
    pub const UNITS: f32 = 1000.0;
    /// The shield's own box, for laying it out without its empty margin.
    pub const BOUNDS: (f32, f32, f32, f32) = (187.5, 125.0, 812.5, 875.0);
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
