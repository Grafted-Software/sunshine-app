//! Port of `Core/Detection/Episodes.swift`: flagged frames of a category within the window (120 s, or the server
//! tuning's `episodeWindowSeconds`; 0 makes every flag an event) of the previous flagged frame share an episode. It
//! groups what partners are sent; the warning on this PC goes up on every urgent scan regardless. The first flagged frame emits an event; later ones emit nothing, except the first urgent frame in
//! an episode that had only been digest, which emits one urgent event.

use std::collections::HashMap;

use super::model::{OutgoingEvent, Thresholds, uuid_v4};
use super::time::iso;

pub const WINDOW_MS: i64 = 120_000;

struct Episode {
    last_flagged_at: i64,
    urgent: bool,
}

#[derive(Default)]
pub struct EpisodeTracker {
    episodes: HashMap<&'static str, Episode>,
}

impl EpisodeTracker {
    pub fn observe(
        &mut self,
        category: &'static str,
        score: f64,
        source: &str,
        at_ms: i64,
        t: Thresholds,
        window_ms: i64,
    ) -> Option<OutgoingEvent> {
        let urgent = if score >= t.urgent {
            true
        } else if score >= t.digest {
            false
        } else {
            return None;
        };
        let event = OutgoingEvent {
            id: uuid_v4(),
            at: iso(at_ms),
            source: source.to_string(),
            category: category.to_string(),
            score,
            tier: if urgent { "urgent" } else { "digest" }.to_string(),
            ..OutgoingEvent::default()
        };
        if let Some(e) = self.episodes.get_mut(category)
            && window_ms > 0
            && at_ms - e.last_flagged_at <= window_ms
        {
            e.last_flagged_at = at_ms;
            let upgrade = urgent && !e.urgent;
            e.urgent |= urgent;
            return upgrade.then_some(event);
        }
        self.episodes.insert(category, Episode { last_flagged_at: at_ms, urgent });
        Some(event)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const T: Thresholds = Thresholds { digest: 0.6, urgent: 0.9 };

    #[test]
    fn groups_and_upgrades() {
        let mut e = EpisodeTracker::default();
        assert!(e.observe("sexual", 0.5, "a", 0, T, WINDOW_MS).is_none());
        assert_eq!(e.observe("sexual", 0.7, "a", 1_000, T, WINDOW_MS).unwrap().tier, "digest");
        assert!(e.observe("sexual", 0.7, "a", 60_000, T, WINDOW_MS).is_none());
        assert_eq!(e.observe("sexual", 0.95, "a", 120_000, T, WINDOW_MS).unwrap().tier, "urgent");
        assert!(e.observe("sexual", 0.95, "a", 200_000, T, WINDOW_MS).is_none());
        // A gap longer than the window starts a new episode.
        assert_eq!(e.observe("sexual", 0.7, "a", 400_000, T, WINDOW_MS).unwrap().tier, "digest");
        // Categories are independent.
        assert_eq!(e.observe("test", 0.95, "a", 400_000, T, WINDOW_MS).unwrap().category, "test");
    }

    #[test]
    fn zero_window_sends_every_flag() {
        let mut e = EpisodeTracker::default();
        assert!(e.observe("sexual", 0.7, "a", 0, T, 0).is_some());
        assert!(e.observe("sexual", 0.7, "a", 1_000, T, 0).is_some());
        // A 30 s window.
        assert!(e.observe("sexual", 0.7, "a", 40_000, T, 30_000).is_some());
        assert!(e.observe("sexual", 0.7, "a", 60_000, T, 30_000).is_none());
        assert!(e.observe("sexual", 0.7, "a", 100_000, T, 30_000).is_some());
    }
}
