//! Pending label-only events, persisted to disk and sent with a heartbeat in one `POST /v1/sync` per flush. Same rules
//! as iOS `SyncQueue`: on 2xx the sent events are removed; on 400 the batch can never succeed and is dropped; on 401
//! the caller signs out; on anything else the events stay for the next flush.

use std::path::PathBuf;
use std::sync::Mutex;

use super::api::{Api, ApiError};
use super::model::{Heartbeat, OutgoingEvent, ServerSettings, SyncBody};

pub const MAX_EVENTS: usize = 500;

pub struct SyncQueue {
    pending: Vec<OutgoingEvent>,
    path: Option<PathBuf>,
}

#[derive(Debug, PartialEq)]
pub enum FlushOutcome {
    Ok { sent: usize, settings: ServerSettings },
    DroppedInvalid(usize),
    Unauthorized,
    Failed,
}

impl SyncQueue {
    /// Loads what an earlier run left on disk. `None` keeps it in memory only (tests).
    pub fn load(path: Option<PathBuf>) -> Self {
        let pending = path
            .as_ref()
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|d| serde_json::from_slice(&d).ok())
            .unwrap_or_default();
        SyncQueue { pending, path }
    }

    pub fn len(&self) -> usize {
        self.pending.len()
    }

    /// Returns true when the event is urgent, so the caller flushes now.
    pub fn enqueue(&mut self, event: OutgoingEvent) -> bool {
        let Some(event) = sanitized(event) else { return false };
        let urgent = event.tier == "urgent";
        self.pending.push(event);
        capped(&mut self.pending, MAX_EVENTS);
        self.persist();
        urgent
    }

    pub fn batch(&self) -> Vec<OutgoingEvent> {
        self.pending.iter().take(MAX_EVENTS).cloned().collect()
    }

    fn remove(&mut self, sent: &[OutgoingEvent]) {
        self.pending.retain(|e| !sent.iter().any(|s| s.id == e.id));
        self.persist();
    }

    /// Drops every pending event, e.g. on sign-out, so nothing reaches the next account.
    pub fn clear(&mut self) {
        self.pending.clear();
        self.persist();
    }

    fn persist(&self) {
        let Some(path) = &self.path else { return };
        let tmp = path.with_extension("tmp");
        if std::fs::write(&tmp, serde_json::to_vec(&self.pending).unwrap_or_default()).is_ok() {
            let _ = std::fs::rename(&tmp, path);
        }
    }
}

/// Keeps at most `limit` events, dropping the oldest digest-tier events first and only then the oldest of any tier.
pub fn capped(events: &mut Vec<OutgoingEvent>, limit: usize) {
    while events.len() > limit {
        let i = events.iter().position(|e| e.tier == "digest").unwrap_or(0);
        events.remove(i);
    }
}

/// Fits the event to the contract: none for a non-finite score, `source` cut to 253 characters, empty → "unknown".
pub fn sanitized(mut e: OutgoingEvent) -> Option<OutgoingEvent> {
    if !e.score.is_finite() {
        return None;
    }
    e.score = e.score.clamp(0.0, 1.0);
    e.source = e.source.chars().take(253).collect();
    if e.source.is_empty() {
        e.source = "unknown".into();
    }
    Some(e)
}

/// One sync of the pending events plus `heartbeat`. The queue lock isn't held during the request.
pub fn flush(queue: &Mutex<SyncQueue>, api: &Api, heartbeat: Option<Heartbeat>) -> FlushOutcome {
    let events = queue.lock().unwrap().batch();
    let result = api.sync(&SyncBody { heartbeat, events: events.clone() });
    match result {
        Ok(settings) => {
            queue.lock().unwrap().remove(&events);
            FlushOutcome::Ok { sent: events.len(), settings }
        }
        Err(ApiError::Http { status: 400, .. }) => {
            queue.lock().unwrap().remove(&events);
            FlushOutcome::DroppedInvalid(events.len())
        }
        Err(ApiError::Unauthorized) => FlushOutcome::Unauthorized,
        Err(_) => FlushOutcome::Failed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::api::tests::Fake;

    fn ev(id: &str, tier: &str) -> OutgoingEvent {
        OutgoingEvent {
            id: id.into(),
            at: "2026-10-22T00:00:00.000Z".into(),
            source: "".into(),
            category: "sexual".into(),
            score: 0.7,
            tier: tier.into(),
            ..OutgoingEvent::default()
        }
    }

    const SETTINGS: &str = r#"{"settings":{"name":"A","tz":"UTC","digest_freq":"daily","digest_hour":20,"thresholds":{"digest":0.6,"urgent":0.9},"test_until":null}}"#;

    #[test]
    fn caps_digest_first() {
        let mut v = vec![ev("u1", "urgent"), ev("d1", "digest"), ev("u2", "urgent"), ev("d2", "digest")];
        capped(&mut v, 2);
        assert_eq!(v.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(), ["u1", "u2"]);
        capped(&mut v, 1);
        assert_eq!(v[0].id, "u2");
    }

    #[test]
    fn sanitizes() {
        assert_eq!(sanitized(ev("a", "digest")).unwrap().source, "unknown");
        let mut nan = ev("a", "digest");
        nan.score = f64::NAN;
        assert!(sanitized(nan).is_none());
    }

    #[test]
    fn flush_outcomes() {
        let q = Mutex::new(SyncQueue::load(None));
        assert!(!q.lock().unwrap().enqueue(ev("a", "digest")));
        assert!(q.lock().unwrap().enqueue(ev("b", "urgent")));
        let f = Fake::default();
        let api = Api { base: "http://h", token: Some("t"), transport: &f };

        f.reply(503, r#"{"error":"unavailable"}"#);
        assert_eq!(flush(&q, &api, None), FlushOutcome::Failed);
        assert_eq!(q.lock().unwrap().len(), 2);

        f.reply(401, "{}");
        assert_eq!(flush(&q, &api, None), FlushOutcome::Unauthorized);
        assert_eq!(q.lock().unwrap().len(), 2);

        f.reply(200, SETTINGS);
        assert!(matches!(flush(&q, &api, None), FlushOutcome::Ok { sent: 2, .. }));
        assert_eq!(q.lock().unwrap().len(), 0);

        q.lock().unwrap().enqueue(ev("c", "digest"));
        f.reply(400, r#"{"error":"invalid"}"#);
        assert_eq!(flush(&q, &api, None), FlushOutcome::DroppedInvalid(1));
        assert_eq!(q.lock().unwrap().len(), 0);
    }

    #[test]
    fn persists() {
        let dir = std::env::temp_dir().join(format!("soulair-q-{}", crate::core::model::uuid_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("queue.json");
        SyncQueue::load(Some(path.clone())).enqueue(ev("a", "digest"));
        assert_eq!(SyncQueue::load(Some(path)).len(), 1);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
