//! The signed-in state and the sync thread: the Android counterpart of `windows/src/win/agent.rs`, without the
//! Windows parts (tray, DPAPI, DXGI). Monitoring itself (the accessibility service) comes in phase 3; until then no
//! heartbeat is sent, so a phone being set up never opens a coverage gap for its partners.

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{RecvTimeoutError, Sender, channel};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use serde::Serialize;

use crate::core::api::Api;
use crate::core::crypto::install_id;
use crate::core::model::{DeviceInfo, Heartbeat, ServerSettings};
use crate::core::queue::{FlushOutcome, SyncQueue, flush};
use crate::core::state::{ServerConfig, State};
use crate::core::time::{iso, now_ms, parse_iso};
use crate::http::Http;
use crate::log;

/// The client name the server's `/v1/config` and the device list know this app by.
pub const PLATFORM: &str = "android";
pub const FLUSH_INTERVAL: Duration = Duration::from_secs(15 * 60);
const TUNING_INTERVAL_MS: i64 = 24 * 60 * 60_000;

/// What the phone tells the library once, at start.
pub struct Device {
    /// `noBackupFilesDir`: private to the app and never copied into a backup or onto another phone.
    pub data_dir: PathBuf,
    /// "Pixel 9" or the name the user gave the phone.
    pub name: String,
    /// "Android 16".
    pub os: String,
    /// `Settings.Secure.ANDROID_ID`: stable for this app on this phone and user, so a reinstall keeps its device row.
    pub android_id: String,
    /// The IANA time zone, sent once at sign-in as Windows does.
    pub tz: String,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct SyncInfo {
    pub last_at: Option<String>,
    pub last_result: Option<String>,
}

/// Sign-in in progress: the server chosen on the sign-in page and, for WorkOS, the PKCE verifier.
#[derive(Default)]
pub struct SignIn {
    pub server: Option<ServerConfig>,
    pub auth: Option<String>,
    pub verifier: Option<String>,
    pub error: Option<String>,
}

pub struct Agent {
    pub http: Http,
    pub device: Device,
    pub install_id: String,
    pub state: Mutex<State>,
    pub token: Mutex<Option<String>>,
    pub queue: Mutex<SyncQueue>,
    pub sync_info: Mutex<SyncInfo>,
    pub sign_in: Mutex<SignIn>,
    pub tuning_note: Mutex<Option<String>>,
    /// Held across a sync, so syncs go out one at a time and in order.
    flush_lock: Mutex<()>,
    sync_tx: Mutex<Sender<&'static str>>,
    /// The accessibility service is connected (phase 3). Until it is, syncs carry no heartbeat.
    pub monitoring: AtomicBool,
}

static AGENT: OnceLock<Agent> = OnceLock::new();

pub fn agent() -> &'static Agent {
    AGENT.get().expect("agent started")
}

/// Loads the state and starts the sync thread. Later calls (the activity recreated) do nothing.
pub fn start(device: Device) {
    if AGENT.get().is_some() {
        return;
    }
    let _ = std::fs::create_dir_all(&device.data_dir);
    log::set_dir(device.data_dir.clone());
    // ring: deprecated in rustls only for lacking post-quantum key exchange; aws-lc-rs needs CMake in the NDK build.
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    let state = State::load(&device.data_dir.join("state.json"));
    let token = std::fs::read_to_string(device.data_dir.join("token")).ok().filter(|t| !t.trim().is_empty());
    let queue = SyncQueue::load(Some(device.data_dir.join("queue.json")));
    let (tx, rx) = channel();
    let made = Agent {
        http: Http::new(),
        install_id: install_id(&device.android_id, PLATFORM),
        device,
        state: Mutex::new(state),
        token: Mutex::new(token.map(|t| t.trim().to_string())),
        queue: Mutex::new(queue),
        sync_info: Mutex::new(SyncInfo::default()),
        sign_in: Mutex::new(SignIn::default()),
        tuning_note: Mutex::new(None),
        flush_lock: Mutex::new(()),
        sync_tx: Mutex::new(tx),
        monitoring: AtomicBool::new(false),
    };
    if AGENT.set(made).is_err() {
        return;
    }
    log::line(format!("agent-start version={} os={}", env!("CARGO_PKG_VERSION"), agent().device.os));
    std::thread::Builder::new().name("sync".into()).spawn(move || sync_loop(rx)).expect("sync thread");
    agent().request_flush("start");
}

impl Agent {
    pub fn save_state(&self, s: &State) {
        if s.save(&self.device.data_dir.join("state.json")).is_err() {
            log::line("state-write-failed");
        }
    }

    fn store_token(&self, token: Option<&str>) -> bool {
        let path = self.device.data_dir.join("token");
        match token {
            Some(t) => {
                let tmp = path.with_extension("tmp");
                std::fs::write(&tmp, t).and_then(|_| std::fs::rename(&tmp, &path)).is_ok()
            }
            None => std::fs::remove_file(&path).is_ok() || !path.exists(),
        }
    }

    pub fn signed_in(&self) -> bool {
        self.token.lock().unwrap().is_some() && self.state.lock().unwrap().server.is_some()
    }

    /// (base URL, token) for the signed-in server.
    pub fn creds(&self) -> Option<(String, String)> {
        let token = self.token.lock().unwrap().clone()?;
        let base = self.state.lock().unwrap().server.as_ref()?.base_url.clone();
        Some((base, token))
    }

    pub fn device_info(&self) -> DeviceInfo {
        DeviceInfo { platform: PLATFORM, name: self.device.name.clone(), install_id: self.install_id.clone() }
    }

    fn heartbeat(&self, sharing: bool) -> Heartbeat {
        Heartbeat {
            at: iso(now_ms()),
            sharing,
            os: self.device.os.chars().take(40).collect(),
            app_version: env!("CARGO_PKG_VERSION").chars().take(20).collect(),
        }
    }

    pub fn request_flush(&self, reason: &'static str) {
        let _ = self.sync_tx.lock().unwrap().send(reason);
    }

    /// Caches what the server said, so thresholds and test mode apply offline too.
    pub fn cache_settings(&self, s: &ServerSettings) {
        let mut st = self.state.lock().unwrap();
        if st.thresholds != s.thresholds || st.test_until != s.test_until {
            st.thresholds = s.thresholds;
            st.test_until = s.test_until.clone();
            self.save_state(&st);
        }
    }

    pub fn test_mode(&self) -> bool {
        let st = self.state.lock().unwrap();
        st.test_until.as_deref().and_then(parse_iso).is_some_and(|t| t > now_ms())
    }

    /// One sync with what's queued, now, on the calling thread. A heartbeat goes with it only once monitoring runs.
    pub fn flush_now(&self, sharing: bool, reason: &str) -> Option<FlushOutcome> {
        let _one = self.flush_lock.lock().unwrap();
        let (base, token) = self.creds()?;
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        let heartbeat = self.monitoring.load(Ordering::Relaxed).then(|| self.heartbeat(sharing));
        let outcome = flush(&self.queue, &api, heartbeat);
        let result = match &outcome {
            FlushOutcome::Ok { sent, settings } => {
                self.cache_settings(settings);
                format!("ok events={sent}")
            }
            FlushOutcome::DroppedInvalid(n) => format!("dropped-invalid count={n}"),
            FlushOutcome::Unauthorized => "unauthorized".into(),
            FlushOutcome::Failed => "failed".into(),
        };
        log::line(format!("sync-{result} reason={reason} pending={}", self.queue.lock().unwrap().len()));
        let mut info = self.sync_info.lock().unwrap();
        if matches!(outcome, FlushOutcome::Ok { .. }) {
            info.last_at = Some(iso(now_ms()));
        }
        info.last_result = Some(result);
        drop(info);
        if outcome == FlushOutcome::Unauthorized {
            self.sign_out_local("unauthorized");
        }
        Some(outcome)
    }

    /// The server's tuning for Android (`tuning-android.json`), when a day has passed or `force`. A server with none
    /// clears it; a failed request or a file that doesn't decode keeps the last good one.
    pub fn sync_tuning(&self, force: bool) {
        let Some((base, token)) = self.creds() else { return };
        let now = now_ms();
        let due = self.state.lock().unwrap().tuning_checked_at.is_none_or(|t| now - t >= TUNING_INTERVAL_MS);
        if !force && !due {
            return;
        }
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        let result = api.tuning_for(PLATFORM);
        let mut st = self.state.lock().unwrap();
        let line = match result {
            Ok(tuning) => {
                st.tuning_checked_at = Some(now);
                let line = match &tuning {
                    Some(t) if st.tuning.as_ref() == Some(t) => format!("tuning unchanged version={}", t.version_label()),
                    Some(t) => format!("tuning updated version={}", t.version_label()),
                    None => "tuning none".to_string(),
                };
                st.tuning = tuning;
                self.save_state(&st);
                line
            }
            Err(e) => format!("tuning failed {e:?}"),
        };
        drop(st);
        log::line(&line);
        *self.tuning_note.lock().unwrap() = Some(line);
    }

    /// Signed in: store the token and server, set the time zone, and sync.
    pub fn finish_sign_in(&self, server: ServerConfig, token: String) -> bool {
        if !self.store_token(Some(&token)) {
            log::line("token-store-failed");
            return false;
        }
        {
            let mut st = self.state.lock().unwrap();
            st.server = Some(server.clone());
            self.save_state(&st);
        }
        *self.token.lock().unwrap() = Some(token.clone());
        let api = Api { base: &server.base_url, token: Some(&token), transport: &self.http };
        if !self.device.tz.is_empty()
            && let Ok(s) = api.update_settings(&serde_json::json!({ "tz": self.device.tz }))
        {
            self.cache_settings(&s);
        }
        log::line("auth-signed-in");
        self.request_flush("sign-in");
        true
    }

    /// Forgets the token and anything queued for this account. Nothing is reported (see `sign_out_reported`).
    pub fn sign_out_local(&self, reason: &str) {
        self.store_token(None);
        *self.token.lock().unwrap() = None;
        self.queue.lock().unwrap().clear();
        {
            let mut st = self.state.lock().unwrap();
            st.onboarding_complete = false;
            st.reported_off = false;
            self.save_state(&st);
        }
        log::line(format!("auth-signed-out reason={reason}"));
    }

    /// A deliberate sign-out: what's queued goes out with a last "not sharing" heartbeat, partners are told, then the
    /// token is dropped.
    pub fn sign_out_reported(&self) {
        self.flush_now(false, "sign-out");
        if let Some((base, token)) = self.creds() {
            let api = Api { base: &base, token: Some(&token), transport: &self.http };
            let r = api.set_monitoring("account", "off");
            log::line(format!("monitoring-account-off ok={}", r.is_ok()));
        }
        self.sign_out_local("user");
    }
}

fn sync_loop(rx: std::sync::mpsc::Receiver<&'static str>) {
    let a = agent();
    loop {
        let reason = match rx.recv_timeout(FLUSH_INTERVAL) {
            Ok(r) => r,
            Err(RecvTimeoutError::Timeout) => "timer",
            Err(RecvTimeoutError::Disconnected) => return,
        };
        if a.signed_in() {
            let sharing = a.monitoring.load(Ordering::Relaxed);
            if let Some(FlushOutcome::Ok { .. }) = a.flush_now(sharing, reason) {
                a.sync_tuning(false);
            }
        }
    }
}
