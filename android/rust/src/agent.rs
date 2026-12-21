//! The signed-in state and the sync thread: the Android counterpart of `windows/src/win/agent.rs`, without the
//! Windows parts (tray, DPAPI, DXGI). Monitoring runs while the accessibility service is on (`monitor`); until it is
//! turned on no heartbeat is sent, so a phone being set up never opens a coverage gap for its partners.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{RecvTimeoutError, Sender, channel};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use serde::Serialize;

use crate::core::api::Api;
use crate::core::crypto::install_id;
use crate::core::kind::Kind;
use crate::core::model::{DeviceInfo, Heartbeat, ServerSettings};
use crate::core::head;
use crate::core::modelsync::{self, Outcome};
use crate::core::queue::{FlushOutcome, SyncQueue, flush};
use crate::core::scan::Stats;
use crate::core::state::{ServerConfig, State};
use crate::core::time::{iso, now_ms, parse_iso};
use crate::core::tuning::Effective;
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
    /// The accessibility service is connected. Until it is, syncs carry no heartbeat.
    pub monitoring: AtomicBool,
    /// The scanner saw the screen lately (`Scanner::capturing`): the heartbeat's `sharing`.
    pub capturing: AtomicBool,
    /// A tick has run since the start, so the first heartbeat carries real capture state.
    pub scanned: AtomicBool,
    pub stats: Mutex<Stats>,
    /// The last minute's `stats` summary, for Settings → Developer.
    pub minute_stats: Mutex<Option<serde_json::Value>>,
    /// Bumped when a model download is installed or deleted, so the scanner reloads.
    pub models_gen: AtomicU64,
    pub reset_episodes: AtomicBool,
    /// The phone's connection is metered (Kotlin says so before each sync): models wait for Wi-Fi, as on Windows.
    pub metered: AtomicBool,
    models_retry: AtomicBool,
    models_lock: Mutex<()>,
    pub model_notes: Mutex<BTreeMap<String, String>>,
}

static AGENT: OnceLock<Agent> = OnceLock::new();
/// The sign-in was lost without the user choosing it: the next plan tells the service to say so (`monitor::plan`).
pub static SIGN_IN_LOST: AtomicBool = AtomicBool::new(false);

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
        capturing: AtomicBool::new(false),
        scanned: AtomicBool::new(false),
        stats: Mutex::new(Stats::default()),
        minute_stats: Mutex::new(None),
        models_gen: AtomicU64::new(0),
        reset_episodes: AtomicBool::new(false),
        metered: AtomicBool::new(false),
        models_retry: AtomicBool::new(false),
        models_lock: Mutex::new(()),
        model_notes: Mutex::new(BTreeMap::new()),
    };
    if AGENT.set(made).is_err() {
        return;
    }
    log::line(format!("agent-start version={} os={}", env!("CARGO_PKG_VERSION"), agent().device.os));
    std::thread::Builder::new().name("sync".into()).spawn(move || sync_loop(rx)).expect("sync thread");
    let a = agent();
    let set_up = a.state.lock().unwrap().onboarding_complete;
    if set_up && !a.signed_in() && a.state.lock().unwrap().server.is_some() {
        // Set up before, but the token is gone: the service says so on its next plan (Dec 16).
        SIGN_IN_LOST.store(true, Ordering::Relaxed);
        log::line("auth-sign-in-lost reason=no-token");
        report_lost_sign_in();
    }
    a.request_flush("start");
}

/// Tells the server, by install ID and without a token, that this phone lost its sign-in: partners hear of it unless
/// it's signed back in soon. On its own thread; failures are only logged.
fn report_lost_sign_in() {
    std::thread::spawn(|| {
        let a = agent();
        let Some(base) = a.state.lock().unwrap().server.as_ref().map(|s| s.base_url.clone()) else { return };
        let api = Api { base: &base, token: None, transport: &a.http };
        let r = api.report_lost_sign_in(&a.install_id, PLATFORM);
        log::line(format!("lost-sign-in-reported ok={}", r.is_ok()));
    });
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
        self.flush_with(self.monitoring.load(Ordering::Relaxed).then_some(sharing), reason)
    }

    /// `flush_now` with the heartbeat's `sharing`, or no heartbeat.
    fn flush_with(&self, sharing: Option<bool>, reason: &str) -> Option<FlushOutcome> {
        let _one = self.flush_lock.lock().unwrap();
        let (base, token) = self.creds()?;
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        let heartbeat = sharing.map(|sharing| self.heartbeat(sharing));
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
            self.sign_in_lost();
        }
        Some(outcome)
    }

    /// The server's tuning for Android (`tuning-android.json`) and the models, when a day has passed or `force`; a
    /// model left behind (a metered connection, a failed download) is asked again on the next sync. A server with no
    /// tuning clears it; a failed request or a file that doesn't decode keeps the last good one.
    pub fn sync_tuning(&self, force: bool) {
        let Some((base, token)) = self.creds() else { return };
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        let now = now_ms();
        let due = self.state.lock().unwrap().tuning_checked_at.is_none_or(|t| now - t >= TUNING_INTERVAL_MS);
        if !force && !due {
            if self.models_retry.swap(false, Ordering::Relaxed) {
                self.sync_models(&api);
            }
            return;
        }
        let result = api.tuning_for(PLATFORM);
        let mut st = self.state.lock().unwrap();
        let line = match result {
            Ok(tuning) => {
                st.tuning_checked_at = Some(now);
                let line = match &tuning {
                    Some(t) if st.tuning.as_ref() == Some(t) => {
                        format!("tuning unchanged version={}", t.version_label())
                    }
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
        self.sync_models(&api);
    }

    /// Downloaded models (`noBackupFilesDir/models`). The APK carries none.
    pub fn models_dir(&self) -> PathBuf {
        self.device.data_dir.join("models")
    }

    /// Where a model's file is: the server's download, once there is one.
    pub fn model_path(&self, kind: Kind) -> PathBuf {
        let st = self.state.lock().unwrap();
        modelsync::resolve(st.models.get(kind.slot()), &self.models_dir(), self.models_dir().join(kind.file()))
    }

    /// The head's file (`core::head`), once the server has given one.
    pub fn head_path(&self) -> Option<PathBuf> {
        let st = self.state.lock().unwrap();
        st.models.get(head::SLOT).map(|i| self.models_dir().join(&i.file)).filter(|p| p.is_file())
    }

    /// Brings each model up to date from its server slot (`core::modelsync`), the same files Windows runs. Skipped on
    /// a metered connection unless Developer allows it, as Windows and iOS wait for Wi-Fi.
    pub fn sync_models(&self, api: &Api) {
        let Ok(_one) = self.models_lock.try_lock() else {
            log::line("models-check-skipped already-running");
            return;
        };
        let dir = self.models_dir();
        let _ = std::fs::create_dir_all(&dir);
        let metered = self.metered.load(Ordering::Relaxed) && !self.state.lock().unwrap().developer.metered_downloads;
        let mut installed_any = false;
        // Marqo and Freepik always; MobileNet once it's the chosen closer look.
        let chosen = {
            let st = self.state.lock().unwrap();
            Kind::stage2(Effective::new(st.tuning.as_ref(), st.thresholds, &st.developer).pipeline.model)
        };
        let kinds = Kind::ALL.into_iter().filter(|k| *k != Kind::Mobilenet || chosen == Kind::Mobilenet);
        for slot in kinds.map(Kind::slot).chain([head::SLOT]) {
            let mut current = self.state.lock().unwrap().models.get(slot).cloned();
            let started = now_ms();
            let line = match modelsync::update(api, slot, current.as_ref(), &dir, |_| !metered) {
                Ok(Outcome::Installed(i)) => {
                    installed_any = true;
                    let line = format!("model-installed slot={slot} version={} ms={}", i.version, now_ms() - started);
                    current = Some(i);
                    line
                }
                Ok(Outcome::Current) => format!("model-current slot={slot}"),
                Ok(Outcome::NoModel) => format!("model-none slot={slot}"),
                Ok(Outcome::Deferred) => {
                    self.models_retry.store(true, Ordering::Relaxed);
                    format!("model-deferred slot={slot} metered=1")
                }
                Err(e) => {
                    self.models_retry.store(true, Ordering::Relaxed);
                    format!("model-failed slot={slot} {e}")
                }
            };
            log::line(&line);
            self.model_notes.lock().unwrap().insert(slot.to_string(), format!("{} {}", iso(now_ms()), line));
            if let Some(c) = current {
                let mut st = self.state.lock().unwrap();
                if st.models.get(slot) != Some(&c) {
                    st.models.insert(slot.to_string(), c);
                    self.save_state(&st);
                }
            }
        }
        let st = self.state.lock().unwrap();
        let keep: Vec<&str> = st.models.values().map(|i| i.file.as_str()).filter(|f| !f.is_empty()).collect();
        modelsync::prune(&dir, &keep);
        drop(st);
        if installed_any {
            self.models_gen.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// Settings → Developer → Delete download: the model is asked for again on the next check.
    pub fn delete_model(&self, slot: &str) -> bool {
        let mut st = self.state.lock().unwrap();
        let Some(installed) = st.models.remove(slot) else { return false };
        self.save_state(&st);
        drop(st);
        if !installed.file.is_empty() {
            let _ = std::fs::remove_file(self.models_dir().join(&installed.file));
        }
        self.model_notes.lock().unwrap().insert(slot.to_string(), format!("{} deleted", iso(now_ms())));
        log::line(format!("model-deleted slot={slot}"));
        self.models_gen.fetch_add(1, Ordering::Relaxed);
        true
    }

    /// The heartbeat's `sharing`: the service is on and the scanner sees the screen.
    pub fn sharing(&self) -> bool {
        self.monitoring.load(Ordering::Relaxed) && self.capturing.load(Ordering::Relaxed)
    }

    /// The accessibility service connected: monitoring is on. An "off" partners heard about is reported back "on".
    /// Blocks for the network, so Kotlin calls it off the main thread. The first heartbeat goes after the first tick.
    pub fn service_on(&self) {
        self.monitoring.store(true, Ordering::Relaxed);
        log::line("monitoring-on");
        let reported_off = self.state.lock().unwrap().reported_off;
        if reported_off && let Some((base, token)) = self.creds() {
            let api = Api { base: &base, token: Some(&token), transport: &self.http };
            let r = api.set_monitoring("screen", "on");
            log::line(format!("monitoring-screen-on ok={}", r.is_ok()));
            if r.is_ok() {
                let mut st = self.state.lock().unwrap();
                st.reported_off = false;
                self.save_state(&st);
            }
        }
    }

    /// The accessibility service was turned off: partners are told, as Windows tells them on Quit, then the last
    /// heartbeat says not sharing. Blocks for the network calls.
    pub fn service_off(&self) {
        let was = self.monitoring.swap(false, Ordering::Relaxed);
        self.capturing.store(false, Ordering::Relaxed);
        self.scanned.store(false, Ordering::Relaxed);
        if !was {
            return;
        }
        if let Some((base, token)) = self.creds() {
            let api = Api { base: &base, token: Some(&token), transport: &self.http };
            let r = api.set_monitoring("screen", "off");
            // emailed=false with ok=true is the server's one-email-per-30-minutes limit.
            let emailed = r.as_ref().is_ok_and(|e| *e);
            log::line(format!("monitoring-screen-off reason=service ok={} emailed={emailed}", r.is_ok()));
            if r.is_ok() {
                let mut st = self.state.lock().unwrap();
                st.reported_off = true;
                self.save_state(&st);
            }
        }
        self.flush_with(Some(false), "service-off");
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
        log::line("auth-signed-in");
        // The time zone after the page moves on, so sign-in doesn't wait for one more round trip.
        if !self.device.tz.is_empty() {
            let base = server.base_url.clone();
            std::thread::spawn(move || {
                let a = agent();
                let api = Api { base: &base, token: Some(&token), transport: &a.http };
                if let Ok(s) = api.update_settings(&serde_json::json!({ "tz": a.device.tz })) {
                    a.cache_settings(&s);
                }
            });
        }
        self.request_flush("sign-in");
        true
    }

    /// The token was refused (a 401). Unlike Settings → Sign out, setup stays done and what's queued stays for this
    /// account, so signing back in goes straight back to monitoring (Dec 16); the service tells the user.
    pub fn sign_in_lost(&self) {
        if self.token.lock().unwrap().take().is_none() {
            return;
        }
        self.store_token(None);
        SIGN_IN_LOST.store(true, Ordering::Relaxed);
        log::line("auth-sign-in-lost reason=unauthorized");
        report_lost_sign_in();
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
        if a.signed_in()
            && let Some(FlushOutcome::Ok { .. }) = a.flush_now(a.sharing(), reason)
        {
            a.sync_tuning(false);
        }
    }
}
