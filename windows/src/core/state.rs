//! Local state that isn't secret, persisted as JSON in the data directory. The token lives elsewhere (DPAPI).

use serde::{Deserialize, Serialize};
use std::path::Path;

use super::model::Thresholds;
use super::modelsync::Installed;
use super::tuning::Tuning;
use std::collections::BTreeMap;

pub const MANAGED_URL: &str = "https://sunshine.graftedsoftware.com";
/// The managed server's address until Nov 16. It still answers; a PC signed in then is moved to `MANAGED_URL` on load.
pub const OLD_MANAGED_URL: &str = "https://soulair.graftedsoftware.com";

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum ServerMode {
    Managed,
    SelfHosted,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ServerConfig {
    pub mode: ServerMode,
    pub base_url: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct State {
    pub server: Option<ServerConfig>,
    /// Cached from the last settings response so detection works offline.
    pub thresholds: Thresholds,
    pub test_until: Option<String>,
    pub onboarding_complete: bool,
    /// Set when the user quit from the tray (partners were told it's off); the next start reports it back on.
    pub reported_off: bool,
    /// The server's detection tuning (`GET /v1/config`), validated, so it applies offline too.
    pub tuning: Option<Tuning>,
    /// When the tuning and models were last asked for (ms).
    pub tuning_checked_at: Option<i64>,
    /// Checked models by server slot (`win-marqo`, `win-freepik`): a download, or the installer's copy's hash.
    pub models: BTreeMap<String, Installed>,
    /// Settings → Developer (pre-release builds), as on iOS: local only, never sent.
    pub developer: Developer,
    /// Settings → Automatic updates turned off (on by default; Dec 14, 0.3.3). Local only, never sent.
    pub updates_off: bool,
    /// Settings → Sunshine Shield (Dec 17, off by default): on an urgent sight, cover every screen and mute sound
    /// until the user returns. Local only.
    pub shield: bool,
    /// Output devices Sunshine Shield muted and hasn't unmuted yet, so a restart after a crash gives the sound back.
    pub shield_muted: Vec<String>,
    /// Alerts the user called a false alarm from the cover, to mark on the server (`POST /v1/reports/:id/false-alarm`)
    /// once they've synced.
    pub shield_false_alarms: Vec<String>,
}

/// Developer overrides of the server's and the tuning's values (`CaptureDefaults.developer*` on iOS). `None` is the
/// tuning's value, or the built-in default.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct Developer {
    /// Cut-offs used instead of the server's sensitivity (no suggestive signal, as on iOS).
    pub thresholds: Option<Thresholds>,
    /// 0 to 600; 0 makes every flag an event.
    pub episode_window_seconds: Option<f64>,
    /// 2 to 30.
    pub sample_interval_seconds: Option<f64>,
    /// Let model downloads use a metered connection (iOS: Download over cellular).
    pub metered_downloads: bool,
    /// The closer look (`core::tuning::Pipeline`): "off" / "flags" / "always", "freepik" / "mobilenet", gates 0.05
    /// to 1, 1 to 60 a minute, kept loaded 10 to 600 s, whether Marqo hits wait out a spot's back-off.
    pub stage2_mode: Option<String>,
    pub stage2_model: Option<String>,
    pub marqo_gate: Option<f64>,
    pub skin_gate: Option<f64>,
    pub stage2_per_minute: Option<f64>,
    pub keep_loaded_seconds: Option<f64>,
    pub backoff_marqo_hits: Option<bool>,
    /// OCR at most every 5 to 300 s, and 0 to 120 s after a new title.
    pub ocr_interval_seconds: Option<f64>,
    pub ocr_title_seconds: Option<f64>,
    /// The foreground window's check with no photo on screen, 0 (never) to 300 s.
    pub window_check_seconds: Option<f64>,
    /// The soulair-vision add-on counts (when Marqo has it).
    pub suggestive_head: Option<bool>,
    /// A `region` log line for every newly scored photo region (numbers only); off by default.
    pub log_regions: Option<bool>,
    /// "A report needs two captures" (`core::confirm`): urgent, and review level.
    pub urgent_needs_two: Option<bool>,
    pub review_needs_two: Option<bool>,
    /// Only the next scan confirms a held one (beta.14).
    pub next_capture_confirms: Option<bool>,
    /// Freepik's neutral overrules the soulair-vision add-on, and from which P(neutral), 0.50 to 1 (beta.11; the
    /// tuning's `stage2.neutralOverrules` and `stage2.neutralOverrulesFrom`).
    pub neutral_overrules: Option<bool>,
    pub neutral_overrules_from: Option<f64>,
    /// The head's verdict drops flags (`core::head`; the tuning's `stage2.headVeto`); off, it's only logged.
    pub head_veto: Option<bool>,
    /// Upload flagged captures (`core::flagged`, Dec 21, 2026; off by default): not tuning, so Reset tuning keeps it.
    pub upload_flagged: bool,
}

impl Developer {
    /// A copy with values outside what the settings allow dropped.
    pub fn validated(mut self) -> Developer {
        self.thresholds = self
            .thresholds
            .filter(|t| (0.0..=1.0).contains(&t.digest) && (0.0..=1.0).contains(&t.urgent) && t.digest <= t.urgent);
        self.episode_window_seconds = self.episode_window_seconds.filter(|v| (0.0..=600.0).contains(v));
        self.sample_interval_seconds = self.sample_interval_seconds.filter(|v| (2.0..=30.0).contains(v));
        let r = |v: Option<f64>, lo: f64, hi: f64| v.filter(|v| (lo..=hi).contains(v));
        self.stage2_mode = self.stage2_mode.filter(|m| ["off", "flags", "always"].contains(&m.as_str()));
        self.stage2_model = self.stage2_model.filter(|m| ["freepik", "mobilenet"].contains(&m.as_str()));
        self.marqo_gate = r(self.marqo_gate, 0.05, 1.0);
        self.skin_gate = r(self.skin_gate, 0.05, 1.0);
        self.stage2_per_minute = r(self.stage2_per_minute, 1.0, 60.0);
        self.keep_loaded_seconds = r(self.keep_loaded_seconds, 10.0, 600.0);
        self.ocr_interval_seconds = r(self.ocr_interval_seconds, 5.0, 300.0);
        self.ocr_title_seconds = r(self.ocr_title_seconds, 0.0, 120.0);
        self.window_check_seconds = r(self.window_check_seconds, 0.0, 300.0);
        self.neutral_overrules_from = r(self.neutral_overrules_from, 0.5, 1.0);
        self
    }
}

impl State {
    pub fn load(path: &Path) -> State {
        let mut state: State =
            std::fs::read(path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        state.migrate();
        state
    }

    /// Nov 16: the managed server moved to `MANAGED_URL`. The same server and database answer both addresses, so
    /// the device token still works; the next save writes the new address.
    pub fn migrate(&mut self) {
        if let Some(server) = self.server.as_mut()
            && server.mode == ServerMode::Managed
            && server.base_url.trim_end_matches('/') == OLD_MANAGED_URL
        {
            server.base_url = MANAGED_URL.to_string();
        }
    }

    /// Write-then-rename, so a crash never leaves half a file.
    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        let tmp = path.with_extension("tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(self).expect("serializable"))?;
        std::fs::rename(tmp, path)
    }
}

/// Accepts `host`, `host:port` or a full URL; adds `https://` when no scheme is given and drops a trailing slash.
/// Plain `http://` only to a private address (`private_host`): passwords and the device token go over it.
pub fn normalize_server_url(input: &str) -> Option<String> {
    let s = input.trim();
    if s.is_empty() || s.contains(char::is_whitespace) {
        return None;
    }
    let (scheme, rest) = s.split_once("://").unwrap_or(("https", s));
    let rest = rest.trim_end_matches('/');
    let ok = matches!(scheme, "http" | "https") && !rest.is_empty() && !rest.starts_with('/');
    let url = format!("{scheme}://{rest}");
    (ok && plain_http_allowed(&url)).then_some(url)
}

/// True for `https://` URLs, and for `http://` ones whose host is private (`private_host`).
pub fn plain_http_allowed(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("http://") else { return url.starts_with("https://") };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    // A host is all that's expected; credentials in the URL are refused rather than parsed.
    if authority.contains('@') {
        return false;
    }
    let host = match authority.strip_prefix('[') {
        Some(v6) => v6.split(']').next().unwrap_or(""),
        None => authority.rsplit_once(':').map_or(authority, |(h, _)| h),
    };
    private_host(host)
}

/// This PC, a home or office network, or a Tailscale tailnet (which WireGuard already encrypts). IP literals only,
/// besides `localhost`: a name could resolve anywhere.
pub fn private_host(host: &str) -> bool {
    use std::net::IpAddr;
    if host.eq_ignore_ascii_case("localhost") {
        return true;
    }
    match host.parse::<IpAddr>() {
        Ok(IpAddr::V4(ip)) => {
            let [a, b, ..] = ip.octets();
            // 100.64.0.0/10 is carrier-grade NAT space, where Tailscale gives out addresses.
            ip.is_loopback() || ip.is_private() || (a == 100 && (64..128).contains(&b))
        }
        // fc00::/7 unique local (Tailscale's fd7a:115c:a1e0::/48 included).
        Ok(IpAddr::V6(ip)) => ip.is_loopback() || (ip.segments()[0] & 0xfe00) == 0xfc00,
        Err(_) => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn urls() {
        assert_eq!(normalize_server_url(" soulair.example.com/ ").as_deref(), Some("https://soulair.example.com"));
        assert_eq!(normalize_server_url("http://100.64.0.10:8092").as_deref(), Some("http://100.64.0.10:8092"));
        assert_eq!(normalize_server_url("https://"), None);
        assert_eq!(normalize_server_url("a b"), None);
    }

    #[test]
    fn plain_http_only_to_private_addresses() {
        for ok in [
            "http://localhost:8092",
            "http://127.0.0.1",
            "http://192.168.1.50:8092/",
            "http://10.0.0.5",
            "http://172.20.1.1",
            "http://100.64.0.10:8092",
            "http://[fd7a:115c:a1e0::1]:8092",
            "http://[::1]",
            "https://soulair.example.com",
        ] {
            assert!(normalize_server_url(ok).is_some(), "{ok}");
        }
        for bad in [
            "http://soulair.example.com",
            "http://8.8.8.8",
            "http://100.128.0.1",
            "http://172.32.0.1",
            "http://user:pw@192.168.1.50",
            "http://pi:8092",
            "http://[2001:db8::1]",
            "ftp://192.168.1.50",
        ] {
            assert_eq!(normalize_server_url(bad), None, "{bad}");
        }
        assert!(plain_http_allowed("http://192.168.1.50:8092/v1/sync"));
        assert!(!plain_http_allowed("http://example.com/v1/sync"));
    }

    #[test]
    fn state_defaults_and_round_trip() {
        let s: State = serde_json::from_str("{}").unwrap();
        assert_eq!(s.thresholds, Thresholds::default());
        let s = State { server: Some(ServerConfig { mode: ServerMode::SelfHosted, base_url: "http://h".into() }), ..s };
        let json = serde_json::to_string(&s).unwrap();
        assert!(json.contains(r#""mode":"selfHosted""#));
        assert_eq!(serde_json::from_str::<State>(&json).unwrap(), s);
    }

    #[test]
    fn a_managed_pc_on_the_old_address_moves_to_the_new_one() {
        let mut s = State {
            server: Some(ServerConfig { mode: ServerMode::Managed, base_url: OLD_MANAGED_URL.into() }),
            ..State::default()
        };
        s.migrate();
        assert_eq!(s.server.unwrap().base_url, MANAGED_URL);
        // A self-hosted server is never touched.
        let mut own = State {
            server: Some(ServerConfig { mode: ServerMode::SelfHosted, base_url: OLD_MANAGED_URL.into() }),
            ..State::default()
        };
        own.migrate();
        assert_eq!(own.server.unwrap().base_url, OLD_MANAGED_URL);
    }
}
