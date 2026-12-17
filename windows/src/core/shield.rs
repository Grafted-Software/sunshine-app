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
}
