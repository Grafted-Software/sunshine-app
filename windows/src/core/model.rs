//! Wire types. Field names match the server contract (`sunshine-server/contract/sync.schema.json`) exactly.

use serde::{Deserialize, Serialize};

/// Score cut-offs from the server. `score >= urgent` is urgent, `score >= digest` is digest, lower produces no event.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct Thresholds {
    pub digest: f64,
    pub urgent: f64,
}

impl Default for Thresholds {
    fn default() -> Self {
        Thresholds { digest: 0.60, urgent: 0.90 }
    }
}

/// One label-only event as sent in `POST /v1/sync`. Windows always reports the screen channel, so `channel` is omitted.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct OutgoingEvent {
    pub id: String,
    pub at: String,
    pub source: String,
    /// "sexual" | "test"
    pub category: String,
    pub score: f64,
    /// "digest" | "urgent"
    pub tier: String,
    /// What decided it, for the reports (`core::score::Context`, as iOS's `AlertContext`); omitted when unknown.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trigger: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub found: Option<String>,
    /// 1: seen once. 2: confirmed by a second capture.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub looks: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agreement: Option<String>,
    /// Sunshine Shield covered every screen and muted sound for it (Dec 17): the server keeps it at digest level and
    /// the report carries a note to check in. Omitted otherwise.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shielded: Option<bool>,
}

impl OutgoingEvent {
    /// The same event with what decided it.
    pub fn with(mut self, context: Option<&super::score::Context>, looks: Option<u8>) -> OutgoingEvent {
        self.trigger = context.map(|c| c.trigger.to_string());
        self.detail = context.and_then(|c| c.detail.clone());
        self.found = context.map(|c| c.found.to_string());
        self.agreement = context.and_then(|c| c.agreement.map(str::to_string));
        self.looks = looks;
        self
    }

    /// The same event, seen while Sunshine Shield was up: reported at digest level, never urgent (the owner, Dec 17).
    pub fn shielded(mut self) -> OutgoingEvent {
        self.tier = "digest".into();
        self.shielded = Some(true);
        self
    }

    /// Real content at review level: the agent posts "Sunshine saw something concerning" for it. Urgent events have
    /// the content warning instead, and test events neither.
    pub fn is_review(&self) -> bool {
        self.category == "sexual" && self.tier == "digest"
    }
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Heartbeat {
    pub at: String,
    pub sharing: bool,
    pub os: String,
    pub app_version: String,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct SyncBody {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub heartbeat: Option<Heartbeat>,
    pub events: Vec<OutgoingEvent>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct ServerSettings {
    pub name: String,
    pub tz: String,
    pub digest_freq: String,
    pub digest_hour: u8,
    pub thresholds: Thresholds,
    pub test_until: Option<String>,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct ServerInfo {
    /// "managed" | "self"
    pub mode: String,
    /// "workos" | "local"
    pub auth: String,
    pub version: String,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct DeviceInfo {
    pub platform: &'static str,
    pub name: String,
    pub install_id: String,
}

/// A random (v4) UUID, lowercase and hyphenated.
pub fn uuid_v4() -> String {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).expect("OS random source");
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02x}")).collect();
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_shielded_event_goes_as_digest_with_the_flag_and_others_carry_none() {
        let urgent = super::OutgoingEvent { category: "sexual".into(), tier: "urgent".into(), ..Default::default() };
        let plain = serde_json::to_value(&urgent).unwrap();
        assert!(plain.get("shielded").is_none());
        let shielded = serde_json::to_value(urgent.shielded()).unwrap();
        assert_eq!(shielded["tier"], "digest");
        assert_eq!(shielded["shielded"], true);
    }

    #[test]
    fn only_a_real_review_event_is_a_review() {
        let e = |category: &str, tier: &str| super::OutgoingEvent {
            category: category.into(),
            tier: tier.into(),
            ..Default::default()
        };
        assert!(e("sexual", "digest").is_review());
        assert!(!e("sexual", "urgent").is_review());
        assert!(!e("test", "digest").is_review());
        assert!(!e("test", "urgent").is_review());
    }

    #[test]
    fn an_event_without_context_serializes_as_before() {
        let plain = super::OutgoingEvent { id: "1".into(), tier: "digest".into(), ..Default::default() };
        let json = serde_json::to_string(&plain).unwrap();
        assert!(!json.contains("trigger") && !json.contains("looks"), "{json}");
        let context = crate::core::score::Context {
            trigger: "keyword",
            detail: Some("porn".into()),
            found: "window_title",
            agreement: None,
        };
        let json = serde_json::to_string(&plain.with(Some(&context), Some(2))).unwrap();
        assert!(json.contains(r#""trigger":"keyword","detail":"porn","found":"window_title","looks":2"#), "{json}");
        assert!(!json.contains("agreement"), "{json}");
    }

    use super::*;

    #[test]
    fn uuid_is_v4() {
        let u = uuid_v4();
        assert_eq!(u.len(), 36);
        assert_eq!(&u[14..15], "4");
        assert!(matches!(&u[19..20], "8" | "9" | "a" | "b"));
    }

    #[test]
    fn sync_body_omits_missing_heartbeat() {
        let b = SyncBody { heartbeat: None, events: vec![] };
        assert_eq!(serde_json::to_string(&b).unwrap(), r#"{"events":[]}"#);
    }
}
