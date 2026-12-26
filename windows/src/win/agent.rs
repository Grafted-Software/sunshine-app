//! The always-running agent: a hidden window (tray, lock/unlock, display on/off, sleep, display changes), the scanner
//! thread, the sync thread and the local API pipe. It owns the token, the queue and the state; the settings window is
//! only a view onto it.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::sync::mpsc::{RecvTimeoutError, Sender, channel};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use serde::Serialize;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Power::{POWERBROADCAST_SETTING, RegisterPowerSettingNotification};
use windows::Win32::System::RemoteDesktop::{NOTIFY_FOR_THIS_SESSION, WTSRegisterSessionNotification};
use windows::Win32::System::Threading::*;
use windows::Win32::System::WinRT::{RO_INIT_MULTITHREADED, RoInitialize};
use windows::Win32::UI::HiDpi::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, SetProcessDpiAwarenessContext};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{GUID, HSTRING, PCWSTR, w};

use crate::core::api::{Api, ApiError};
use crate::core::confirm;
use crate::core::crypto::install_id;
use crate::core::head;
use crate::core::model::{DeviceInfo, Heartbeat, ServerSettings};
use crate::core::modelsync::{self, Installed, Outcome};
use crate::core::queue::{FlushOutcome, SyncQueue, flush};
use crate::core::shield::small_icon_rgba;
use crate::core::state::{ServerConfig, State};
use crate::core::time::{iso, now_ms, parse_iso};
use crate::core::tuning::{Effective, Tuning};
use crate::update::{self, Check};

use super::http::WinHttp;
use super::models::Kind;
use super::scan::{Scanner, Stats};
use super::{ipc, local_api, log, secret, shield, system};

pub const FLUSH_INTERVAL: Duration = Duration::from_secs(15 * 60);
const WM_TRAY: u32 = WM_APP + 1;
pub const WM_REFRESH: u32 = WM_APP + 2;
const WM_QUIT_READY: u32 = WM_APP + 3;
/// Put up the content warning; `wparam` is 1 for a test hit.
const WM_WARN: u32 = WM_APP + 4;
/// Put up "Sunshine saw something concerning", for a new review-level event.
const WM_REVIEW: u32 = WM_APP + 5;
/// Put up "Sunshine is signed out" and open the window on Sign in, for a sign-in lost without the user choosing it.
const WM_SIGNED_OUT: u32 = WM_APP + 6;
/// Put up Sunshine Shield (`shield::raise`); `wparam` is 1 for a test hit.
const WM_SHIELD: u32 = WM_APP + 7;
/// The tray's last notification was the review one, so clicking it opens Reports (the warning's click does nothing).
static REVIEW_SHOWN: AtomicBool = AtomicBool::new(false);
/// Bumped each time a click asks for Reports; an open settings window sees it in `/local/status` and goes there.
pub static REPORTS_ASKS: AtomicU64 = AtomicU64::new(0);
/// The server's detection tuning and models are asked for at most this often (and on the first sync after a start;
/// a model that couldn't be fetched is asked again on the next sync).
const TUNING_INTERVAL_MS: i64 = 24 * 60 * 60_000;
/// Automatic updates (`crate::update`): the first check a few minutes after a start, then every six hours.
const UPDATE_FIRST_CHECK: Duration = Duration::from_secs(3 * 60);
const UPDATE_INTERVAL: Duration = Duration::from_secs(6 * 60 * 60);
/// After a check or download that failed (offline at boot, say), the next try comes this soon instead.
const UPDATE_RETRY: Duration = Duration::from_secs(10 * 60);
const QUIT_TIMER: usize = 1;
/// The longest Quit waits for the "off" report and last heartbeat before closing anyway.
const QUIT_DEADLINE_MS: u32 = 20_000;
static QUITTING: AtomicBool = AtomicBool::new(false);
const ID_OPEN: usize = 1;
const NIN_KEYSELECT: u32 = NIN_SELECT | NINF_KEY;
const ID_QUIT: usize = 2;
/// {6FE69556-704A-47A0-8F24-C28D936FDA47}: display on / off / dimmed.
const GUID_CONSOLE_DISPLAY_STATE: GUID = GUID::from_u128(0x6fe69556_704a_47a0_8f24_c28d936fda47);

pub enum SyncMsg {
    Flush(&'static str),
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct SyncInfo {
    pub last_at: Option<String>,
    pub last_result: Option<String>,
}

/// Sign-in in progress: the server chosen in the settings window and, for WorkOS, the PKCE verifier.
#[derive(Default)]
pub struct SignIn {
    pub server: Option<ServerConfig>,
    pub auth: Option<String>,
    pub verifier: Option<String>,
    pub error: Option<String>,
}

pub struct Agent {
    pub http: WinHttp,
    pub state: Mutex<State>,
    pub token: Mutex<Option<String>>,
    pub queue: Mutex<SyncQueue>,
    pub stats: Mutex<Stats>,
    pub sync_info: Mutex<SyncInfo>,
    pub sign_in: Mutex<SignIn>,
    locked: AtomicBool,
    /// No display attached to the session (console switched away, RDP client gone).
    disconnected: AtomicBool,
    /// Held across a sync, so a late `sharing:true` can't land after a deliberate off.
    flush_lock: Mutex<()>,
    display_off: AtomicBool,
    suspended: AtomicBool,
    displays_changed: AtomicBool,
    /// Last known: at least one monitor is being captured. Sent as the heartbeat's `sharing`.
    capturing: AtomicBool,
    /// The first scan has run, so `capturing` means something. The first heartbeat waits for it.
    scanned: AtomicBool,
    wake: usize,
    sync_tx: Mutex<Sender<SyncMsg>>,
    hwnd: AtomicIsize,
    /// Bumped when a model download is installed, so the scanner reloads (`Scanner::set_model_paths`).
    models_gen: AtomicU64,
    /// A model wasn't brought up to date (metered, or the download failed): try again on the next sync.
    models_retry: AtomicBool,
    /// Each model slot's last check, for Settings → Developer (`stage2Status` on iOS).
    pub model_notes: Mutex<BTreeMap<String, String>>,
    /// The last tuning check's result line, for Settings → Developer.
    pub tuning_note: Mutex<Option<String>>,
    /// Settings → Developer → Reset episodes, picked up by the scanner on its next tick.
    pub reset_episodes: AtomicBool,
    /// Held while models are checked, so a Developer check and the scheduled one never write the same file.
    models_lock: Mutex<()>,
    /// The last minute's scan stats (the `stats` log line's numbers), for Settings → Developer → Now.
    pub minute_stats: Mutex<Option<serde_json::Value>>,
    pub install_id: String,
    pub os: String,
}

static AGENT: OnceLock<Agent> = OnceLock::new();

pub fn agent() -> &'static Agent {
    AGENT.get().expect("agent started")
}

impl Agent {
    fn state_path() -> std::path::PathBuf {
        system::data_dir().join("state.json")
    }

    pub fn save_state(&self, s: &State) {
        if s.save(&Self::state_path()).is_err() {
            log::line("state-write-failed");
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

    pub fn device(&self) -> DeviceInfo {
        DeviceInfo { platform: "windows", name: system::device_name(), install_id: self.install_id.clone() }
    }

    pub fn heartbeat(&self, sharing: bool) -> Heartbeat {
        Heartbeat {
            at: iso(now_ms()),
            sharing,
            os: self.os.clone(),
            app_version: env!("CARGO_PKG_VERSION").chars().take(20).collect(),
        }
    }

    /// At least one monitor is being captured (debounced by the scanner).
    pub fn capturing(&self) -> bool {
        self.capturing.load(Ordering::Relaxed)
    }

    /// Why scanning is paused, or `None` while it runs.
    pub fn pause_reason(&self) -> Option<&'static str> {
        if !self.signed_in() {
            Some("signed out")
        } else if self.suspended.load(Ordering::Relaxed) {
            Some("asleep")
        } else if self.locked.load(Ordering::Relaxed) {
            Some("locked")
        } else if self.disconnected.load(Ordering::Relaxed) {
            Some("disconnected")
        } else if self.display_off.load(Ordering::Relaxed) {
            Some("display off")
        } else {
            None
        }
    }

    pub fn wake_scanner(&self) {
        unsafe {
            let _ = SetEvent(HANDLE(self.wake as *mut core::ffi::c_void));
        }
    }

    pub fn request_flush(&self, reason: &'static str) {
        let _ = self.sync_tx.lock().unwrap().send(SyncMsg::Flush(reason));
    }

    /// Asks the main thread to redraw the tray icon and tooltip.
    pub fn refresh_tray(&self) {
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), WM_REFRESH, WPARAM(0), LPARAM(0));
            }
        }
    }

    /// Posts `msg` to the main thread's window.
    fn post(&self, msg: u32, wparam: usize) {
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), msg, WPARAM(wparam), LPARAM(0));
            }
        }
    }

    /// Developer → Raise Sunshine Shield now: a test cover, whatever the setting says.
    pub fn raise_shield_test(&self) {
        self.post(WM_SHIELD, 1);
    }

    /// Asks the main thread to show the content warning.
    pub fn warn(&self, test: bool) {
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ =
                    PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), WM_WARN, WPARAM(test as usize), LPARAM(0));
            }
        }
    }

    /// The token was refused (a 401). Unlike Settings → Sign out, setup stays done and what's queued stays for this
    /// account, so signing back in goes straight back to monitoring (Dec 16); the user is told and the window opens.
    pub fn sign_in_lost(&self) {
        if self.token.lock().unwrap().take().is_none() {
            return;
        }
        secret::set_token(None);
        log::line("auth-sign-in-lost reason=unauthorized");
        self.wake_scanner();
        self.refresh_tray();
        self.post_signed_out();
        report_lost_sign_in();
    }

    /// Asks the main thread to show "Sunshine is signed out".
    fn post_signed_out(&self) {
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), WM_SIGNED_OUT, WPARAM(0), LPARAM(0));
            }
        }
    }

    /// Asks the main thread to show "Sunshine saw something concerning".
    pub fn review_notice(&self) {
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), WM_REVIEW, WPARAM(0), LPARAM(0));
            }
        }
    }

    /// Where a model's file is: the server's download when there is one, else the installer's copy.
    pub fn model_path(&self, kind: Kind) -> PathBuf {
        let st = self.state.lock().unwrap();
        modelsync::resolve(st.models.get(kind.slot()), &models_dir(), kind.bundled())
    }

    /// Asks the server for its detection tuning and models on the first sync after a start (which, on a first
    /// install, is the sync right after sign-in, while onboarding goes on), then once a day; a model left behind is
    /// asked again on the next sync. On the sync thread.
    fn sync_tuning(&self, api: &Api, started: &mut bool) {
        let now = now_ms();
        let due = self.state.lock().unwrap().tuning_checked_at.is_none_or(|t| now - t >= TUNING_INTERVAL_MS);
        let retry = self.models_retry.swap(false, Ordering::Relaxed);
        if *started && !due {
            if retry {
                self.sync_models(api);
            }
            return;
        }
        *started = true;
        self.sync_tuning_now(api, now);
        self.sync_models(api);
    }

    /// The head's file (`core::head`), once the server has given one.
    pub fn head_path(&self) -> Option<PathBuf> {
        let st = self.state.lock().unwrap();
        st.models.get(head::SLOT).map(|i| models_dir().join(&i.file)).filter(|p| p.is_file())
    }

    /// Brings each model up to date from its server slot (`core::modelsync`). The installer's copy is hashed once, so
    /// a server holding the same file costs no download. Skipped on a metered connection, as iOS waits for Wi-Fi.
    fn sync_models(&self, api: &Api) {
        let Ok(_one) = self.models_lock.try_lock() else {
            log::line("models-check-skipped already-running");
            return;
        };
        let dir = models_dir();
        let metered = system::metered() && !self.state.lock().unwrap().developer.metered_downloads;
        let mut installed_any = false;
        // Marqo and Freepik always (the installer has them); MobileNet once it's the chosen closer look.
        let chosen = {
            let st = self.state.lock().unwrap();
            Kind::stage2(Effective::new(st.tuning.as_ref(), st.thresholds, &st.developer).pipeline.model)
        };
        let kinds = Kind::ALL.into_iter().filter(|k| *k != Kind::Mobilenet || chosen == Kind::Mobilenet);
        for (kind, slot) in kinds.map(|k| (Some(k), k.slot())).chain([(None, head::SLOT)]) {
            let mut current = self.state.lock().unwrap().models.get(slot).cloned();
            if current.is_none()
                && let Some(sha256) = kind.and_then(|k| modelsync::file_sha256(&k.bundled()))
            {
                current = Some(Installed { version: "installer".into(), sha256, file: String::new() });
            }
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

    /// The tuning, once: a few KB. A server with none clears it; a failed request or a file that doesn't decode
    /// keeps the last good one.
    fn sync_tuning_now(&self, api: &Api, now: i64) {
        let result = api.tuning();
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
    }

    /// Settings → Developer → Sync now: the tuning and the models, now, on the calling thread. `None` when signed out.
    pub fn sync_now(&self) -> Option<String> {
        let (base, token) = self.creds()?;
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        self.sync_tuning_now(&api, now_ms());
        self.sync_models(&api);
        self.tuning_note.lock().unwrap().clone()
    }

    /// Settings → Developer → Check models: each model's slot, now, on the calling thread.
    pub fn check_models(&self) {
        if let Some((base, token)) = self.creds() {
            let api = Api { base: &base, token: Some(&token), transport: &self.http };
            self.sync_models(&api);
        }
    }

    /// Settings → Developer → Delete download: back to the installer's copy of that model.
    pub fn delete_model(&self, slot: &str) -> bool {
        let mut st = self.state.lock().unwrap();
        let Some(installed) = st.models.remove(slot) else { return false };
        self.save_state(&st);
        drop(st);
        if !installed.file.is_empty() {
            // The scanner lets go of the file on its next tick; `prune` removes it if this can't yet.
            let _ = std::fs::remove_file(models_dir().join(&installed.file));
        }
        self.model_notes
            .lock()
            .unwrap()
            .insert(slot.to_string(), format!("{} deleted, the installer's copy", iso(now_ms())));
        log::line(format!("model-deleted slot={slot}"));
        self.models_gen.fetch_add(1, Ordering::Relaxed);
        true
    }

    /// A deliberate "off" (Quit, uninstall): partners are told, then the last heartbeat says not sharing. Blocks for
    /// the network calls, so never call it on the window thread.
    pub fn report_off(&self, reason: &str) {
        if let Some((base, token)) = self.creds() {
            let api = Api { base: &base, token: Some(&token), transport: &self.http };
            let r = api.set_monitoring("screen", "off");
            // emailed=false with ok=true is the server's one-email-per-30-minutes limit.
            let emailed = r.as_ref().is_ok_and(|e| *e);
            log::line(format!("monitoring-screen-off reason={reason} ok={} emailed={emailed}", r.is_ok()));
            // Only an "off" partners heard about is reported back "on" at the next start.
            if r.is_ok() {
                let mut st = self.state.lock().unwrap();
                st.reported_off = true;
                self.save_state(&st);
            }
        }
        self.flush_now(false, reason);
    }

    /// Closes the agent from any thread (the window thread removes the tray icon and ends the message loop).
    pub fn request_exit(&self) {
        QUITTING.store(true, Ordering::Relaxed);
        let h = self.hwnd.load(Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as *mut core::ffi::c_void)), WM_QUIT_READY, WPARAM(0), LPARAM(0));
            }
        }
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

    /// One sync with the pending events and a heartbeat, now, on the calling thread.
    pub fn flush_now(&self, sharing: bool, reason: &str) -> Option<FlushOutcome> {
        self.flush_with_tuning(sharing, reason, None)
    }

    /// `flush_now`, then (from the sync thread, which passes `tuning_started`) the tuning check when it's due.
    fn flush_with_tuning(
        &self,
        sharing: bool,
        reason: &str,
        tuning_started: Option<&mut bool>,
    ) -> Option<FlushOutcome> {
        // Taken first and alone, before any other lock: syncs go out one at a time, in order.
        let _one = self.flush_lock.lock().unwrap();
        let (base, token) = self.creds()?;
        let api = Api { base: &base, token: Some(&token), transport: &self.http };
        let outcome = flush(&self.queue, &api, Some(self.heartbeat(sharing)));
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
        if matches!(outcome, FlushOutcome::Ok { .. }) {
            self.send_false_alarms(&api);
        }
        if outcome == FlushOutcome::Unauthorized {
            self.sign_in_lost();
        } else if let (FlushOutcome::Ok { .. }, Some(started)) = (&outcome, tuning_started) {
            self.sync_tuning(&api, started);
        }
        Some(outcome)
    }

    /// Sunshine Shield's False Alarm: marks those alerts on the server now that they've synced. One that can't be sent
    /// (offline) waits for the next sync; one the server doesn't know or has already reported is dropped.
    fn send_false_alarms(&self, api: &Api) {
        let ids = self.state.lock().unwrap().shield_false_alarms.clone();
        if ids.is_empty() {
            return;
        }
        let left: Vec<String> = ids
            .into_iter()
            .filter(|id| {
                matches!(api.mark_false_alarm(id), Err(ApiError::Transport | ApiError::Http { status: 500.., .. }))
            })
            .collect();
        log::line(format!("shield-false-alarm-sent left={}", left.len()));
        let mut st = self.state.lock().unwrap();
        st.shield_false_alarms = left;
        self.save_state(&st);
    }

    /// Signed in: store the token and server, set the time zone, send what's queued, and start scanning.
    pub fn finish_sign_in(&self, server: ServerConfig, token: String) -> bool {
        if !secret::set_token(Some(&token)) {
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
        if let Ok(tz) = iana_time_zone::get_timezone()
            && let Ok(s) = api.update_settings(&serde_json::json!({ "tz": tz }))
        {
            self.cache_settings(&s);
        }
        log::line("auth-signed-in");
        self.request_flush("sign-in");
        self.wake_scanner();
        self.refresh_tray();
        true
    }

    /// Forgets the token and anything queued for this account. Nothing is reported (see `sign_out_reported`).
    pub fn sign_out_local(&self, reason: &str) {
        secret::set_token(None);
        *self.token.lock().unwrap() = None;
        self.queue.lock().unwrap().clear();
        {
            let mut st = self.state.lock().unwrap();
            st.onboarding_complete = false;
            st.reported_off = false;
            self.save_state(&st);
        }
        log::line(format!("auth-signed-out reason={reason}"));
        self.wake_scanner();
        self.refresh_tray();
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

/// Downloaded models (`%LOCALAPPDATA%\\Sunshine\\models`); the installer's copies stay next to the exe.
fn models_dir() -> PathBuf {
    system::data_dir().join("models")
}

// MARK: - Threads

fn scanner_loop() {
    let a = agent();
    unsafe {
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
    }
    let mut scanner = Scanner::new();
    let timer = unsafe { CreateWaitableTimerExW(None, PCWSTR::null(), 0, TIMER_ALL_ACCESS.0) };
    let Ok(timer) = timer else {
        log::line("timer-create-failed");
        return;
    };
    let wake = HANDLE(a.wake as *mut core::ffi::c_void);
    let mut armed: Option<i32> = None;
    let mut was_paused = false;
    let mut tuning: Option<Tuning> = None;
    let mut models_gen: Option<u64> = None;
    // The start of the current stats minute: wall clock, the scanner's counters and this process's CPU time.
    let mut minute: Option<(i64, Stats, f64)> = None;
    let mut watch = crate::core::shield::Watch::default();
    let mut was_shielded = false;
    let mut test_was: Option<bool> = None;
    loop {
        if let Some(reason) = a.pause_reason() {
            if !was_paused {
                // Nothing on screen to see: no timer at all until something wakes us, and give memory back.
                unsafe {
                    let _ = CancelWaitableTimer(timer);
                }
                armed = None;
                // A pause isn't scanning time: the next minute starts when scanning resumes.
                minute = None;
                scanner.release();
                system::trim_working_set();
                log::line(format!("scan-paused {reason}"));
                *a.stats.lock().unwrap() = scanner.stats.clone();
                a.refresh_tray();
            }
            was_paused = true;
            unsafe {
                WaitForSingleObject(wake, INFINITE);
            }
            continue;
        }
        if was_paused {
            log::line("scan-resumed");
            was_paused = false;
        }
        let (thresholds, latest, developer, shield_on) = {
            let st = a.state.lock().unwrap();
            (st.thresholds, (st.tuning != tuning).then(|| st.tuning.clone()), st.developer.clone(), st.shield)
        };
        if let Some(latest) = latest {
            tuning = latest;
            scanner.set_keywords(tuning.clone().unwrap_or_default().keywords());
        }
        let effective = Effective::new(tuning.as_ref(), thresholds, &developer);
        // The interval (5 s by default), doubled with Battery Saver on (Energy Saver on Windows 11 24H2 and later sets the
        // same flag, per Microsoft's energy saver guidance). One second of slack lets Windows coalesce the
        // wake-up with others.
        let base = effective.interval_ms as i32;
        let interval = if system::battery_saver_on() { base * 2 } else { base };
        if armed != Some(interval) {
            let due = -(interval as i64) * 10_000;
            unsafe {
                let _ = SetWaitableTimerEx(timer, &due, interval, None, None, None, 1_000);
            }
            armed = Some(interval);
        }
        if a.displays_changed.swap(false, Ordering::Relaxed) {
            scanner.displays_changed();
        }
        let generation = a.models_gen.load(Ordering::Relaxed);
        if models_gen != Some(generation) {
            models_gen = Some(generation);
            scanner.set_model_paths(Kind::ALL.map(|k| a.model_path(k)));
            scanner.set_head(a.head_path());
        }
        if a.reset_episodes.swap(false, Ordering::Relaxed) {
            scanner.reset_episodes();
        }
        // Test mode on or off, so a log shows whether a test run could have flagged (Dec 17: Windows sees only the
        // word "dog" or example.com, not dog photos).
        let test_mode = a.test_mode();
        if test_was != Some(test_mode) {
            if test_was.is_some() || test_mode {
                log::line(format!("test-mode {}", if test_mode { "on" } else { "off" }));
            }
            test_was = Some(test_mode);
        }
        scanner.keep_frames = developer.upload_flagged;
        let mut tick = scanner.tick(&effective, test_mode);
        let recheck = tick.recheck;
        if !tick.shots.is_empty() {
            upload_shots(std::mem::take(&mut tick.shots), std::mem::take(&mut tick.shot_meta));
        }
        // Sunshine Shield goes up on the first sight at urgent, before the second look, unless it was closed within the
        // tuning's window (the owner, Dec 17).
        let now = now_ms();
        if shield_on
            && let Some(test) = tick.urgent_seen
            && shield::may_raise(now, effective.shield_window_ms)
            && !shield::UP.swap(true, Ordering::Relaxed)
        {
            log::line(format!("shield-asked test={test} score={:.2}", tick.sexual));
            a.post(WM_SHIELD, test as usize);
        }
        let shielded = shield::UP.load(Ordering::Relaxed);
        if shielded && !was_shielded {
            // A new cover (from a scan or the Developer button): watch from scratch.
            watch = crate::core::shield::Watch::default();
        }
        was_shielded = shielded;
        if shielded {
            // Behind the cover: has the content passed?
            let flagged = tick.urgent_seen.is_some() || tick.raw >= effective.cuts.thresholds.digest;
            let passed = watch.observe(flagged, tick.changed);
            if shield::PASSED.swap(passed, Ordering::Relaxed) != passed {
                log::line(format!("shield-passed {passed}"));
            }
        }
        if let Some(test) = tick.warn.filter(|_| !shielded) {
            log::line(format!("content-warning test={test} score={:.2}", tick.sexual));
            a.warn(test);
        }
        // Seen while the cover is up: reported at digest level with the Shield note, never urgent.
        let events: Vec<_> = tick.events.into_iter().map(|e| if shielded { shield::mark(e) } else { e }).collect();
        let capturing = scanner.capturing();
        let first = !a.scanned.swap(true, Ordering::Relaxed);
        if a.capturing.swap(capturing, Ordering::Relaxed) != capturing || first {
            log::line(format!("capturing={capturing}"));
            a.refresh_tray();
            // The server opens or closes a gap from the heartbeat, so tell it now (as iOS does on sharing start/stop).
            a.request_flush(if first { "start" } else { "capture" });
        }
        *a.stats.lock().unwrap() = scanner.stats.clone();
        let now = now_ms();
        match &minute {
            Some((at, before, cpu)) if now - at >= STATS_INTERVAL_MS => {
                let summary =
                    minute_summary(now - at, before, &scanner.stats, system::process_cpu_ms() - cpu, interval);
                log::line(summary["line"].as_str().unwrap_or_default());
                *a.minute_stats.lock().unwrap() = Some(summary);
                minute = Some((now, scanner.stats.clone(), system::process_cpu_ms()));
            }
            Some(_) => {}
            None => minute = Some((now, scanner.stats.clone(), system::process_cpu_ms())),
        }
        // A new review-level event (one the episode rule sent) gets the gentler notification; urgent scans have the
        // warning above.
        let review = events.iter().find(|e| e.is_review() && !shielded).map(|e| e.score);
        for e in events {
            // Scores and model outputs only, never content: they explain a flag when calibrating.
            let why = if e.category == "sexual" { scanner.flag_why.as_str() } else { "test text" };
            log::line(format!("flag category={} tier={} score={:.2} {why}", e.category, e.tier, e.score));
            if a.queue.lock().unwrap().enqueue(e) {
                a.request_flush("urgent");
            }
        }
        if let Some(score) = review {
            log::line(format!("review-notice score={score:.2}"));
            a.review_notice();
        }
        // A held capture is looked at again soon, so what's still on screen confirms itself (`core::confirm`); the
        // interval's timer keeps its own schedule.
        let wait = if shielded {
            crate::core::shield::SCAN_MS
        } else if recheck {
            confirm::RECHECK_MS as u32
        } else {
            INFINITE
        };
        unsafe {
            WaitForMultipleObjects(&[timer, wake], false, wait);
        }
    }
}

/// Settings → Developer → Upload flagged captures (`core::flagged`): the flagged screen of a scan, as a JPEG with its
/// scores, off the scan thread. The server takes them only from a developer account; a failure is logged and dropped.
fn upload_shots(shots: Vec<(usize, crate::core::screen::Frame)>, meta: serde_json::Map<String, serde_json::Value>) {
    std::thread::spawn(move || {
        let a = agent();
        let Some((base, token)) = a.creds() else { return };
        let api = Api { base: &base, token: Some(&token), transport: &a.http };
        let version = a.state.lock().unwrap().tuning.as_ref().and_then(|t| t.version.clone());
        for (display, frame) in &shots {
            let Some(jpeg) = crate::core::flagged::jpeg(frame) else {
                log::line("flagged-upload-skipped encode");
                continue;
            };
            let mut m = meta.clone();
            m.insert("taken_at".into(), iso(now_ms()).into());
            m.insert("app_version".into(), env!("CARGO_PKG_VERSION").into());
            m.insert("tuning".into(), version.clone().unwrap_or_else(|| "-".into()).into());
            m.insert("display".into(), (*display).into());
            let body = crate::core::flagged::body("windows", "screen", &jpeg, m);
            match api.upload_flagged(&body) {
                Ok(()) => log::line(format!("flagged-upload-ok bytes={}", jpeg.len())),
                Err(e) => log::line(format!("flagged-upload-failed {e:?}")),
            }
        }
    });
}

/// The scan thread's `stats` line, once a minute while scanning (as iOS logs one while frames are classified).
const STATS_INTERVAL_MS: i64 = 60_000;

/// One minute of scanning, from two snapshots of the scanner's counters and this process's CPU time: what ran, how
/// often and for how long, and the CPU it cost. `interval` is the scan timer's period in ms. Scores and timings only.
fn minute_summary(wall_ms: i64, a: &Stats, b: &Stats, cpu_ms: f64, interval: i32) -> serde_json::Value {
    let secs = wall_ms as f64 / 1000.0;
    let cpu_pct = cpu_ms / wall_ms.max(1) as f64 * 100.0;
    let cores = std::thread::available_parallelism().map_or(1, |n| n.get()) as f64;
    let (mb, _) = system::memory_mb();
    let d = |x: u64, y: u64| y.saturating_sub(x);
    let avg = |ms: f64, n: u64| if n == 0 { 0.0 } else { ms / n as f64 };
    let frames = d(a.frames_analyzed, b.frames_analyzed);
    let marqo = d(a.regions_scored, b.regions_scored);
    let marqo_ms = b.marqo_ms - a.marqo_ms;
    let s2 = d(a.stage2_runs, b.stage2_runs);
    let s2_ms = b.stage2_ms - a.stage2_ms;
    let s2_loads = d(a.stage2_loads, b.stage2_loads);
    let s2_load_ms = b.stage2_load_ms - a.stage2_load_ms;
    let marqo_loads = d(a.marqo_loads, b.marqo_loads);
    let ocr = d(a.ocr_runs, b.ocr_runs);
    let ocr_ms = b.ocr_ms - a.ocr_ms;
    let cues = [
        d(a.cue_marqo, b.cue_marqo),
        d(a.cue_skin, b.cue_skin),
        d(a.cue_window, b.cue_window),
        d(a.cue_always, b.cue_always),
        d(a.cue_vision, b.cue_vision),
    ];
    // Freepik's neutral overruling the add-on (beta.11): looks that removed its flag, skipped looks the spot's last
    // such verdict stood in for, and the rule's cut-off (`nv=off` when it's off or the closer look isn't Freepik).
    let (overruled, stand_ins) = (d(a.overruled, b.overruled), d(a.stand_ins, b.stand_ins));
    let power = if system::battery_saver_on() {
        "saver"
    } else if system::on_battery() {
        "battery"
    } else {
        "ac"
    };
    let model = b.pipeline.split_whitespace().next().unwrap_or("s2=?").to_string();
    let line = format!(
        "stats secs={secs:.0} cpu={cpu_pct:.1}% cpu-all={:.2}% mem={mb:.0}MB ticks={} changed={} frames={frames} frame-ms={:.1} \
         marqo={marqo}x{:.0}ms loads={marqo_loads} {model} runs={s2}x{:.0}ms loads={s2_loads}x{:.0}ms \
         cues=m{}/s{}/w{}/a{}/v{} skipped={} overruled={overruled} stand-ins={stand_ins} nv={} ocr={ocr}x{:.0}ms \
         window={} seen={} interval={}s power={power}",
        cpu_pct / cores,
        d(a.ticks, b.ticks),
        d(a.changed_ticks, b.changed_ticks),
        avg(b.frame_ms - a.frame_ms, frames),
        avg(marqo_ms, marqo),
        avg(s2_ms, s2),
        avg(s2_load_ms, s2_loads),
        cues[0],
        cues[1],
        cues[2],
        cues[3],
        cues[4],
        d(a.closer_skipped, b.closer_skipped),
        b.neutral_rule,
        avg(ocr_ms, ocr),
        d(a.window_passes, b.window_passes),
        d(a.seen_hits, b.seen_hits),
        interval / 1000,
    );
    serde_json::json!({
        "at": iso(now_ms()),
        "seconds": secs,
        "cpuPct": cpu_pct,
        "cpuPctAll": cpu_pct / cores,
        "memMb": mb,
        "ticks": d(a.ticks, b.ticks),
        "changedTicks": d(a.changed_ticks, b.changed_ticks),
        "frames": frames,
        "frameMs": b.frame_ms - a.frame_ms,
        "marqo": { "runs": marqo, "ms": marqo_ms, "loads": marqo_loads },
        "stage2": { "model": model, "runs": s2, "ms": s2_ms, "loads": s2_loads, "loadMs": s2_load_ms,
                    "cues": { "marqo": cues[0], "skin": cues[1], "window": cues[2], "always": cues[3],
                              "vision": cues[4] },
                    "skipped": d(a.closer_skipped, b.closer_skipped),
                    "overruled": overruled, "standIns": stand_ins, "neutralRule": b.neutral_rule },
        "ocr": { "runs": ocr, "ms": ocr_ms },
        "windowPasses": d(a.window_passes, b.window_passes),
        "seenHits": d(a.seen_hits, b.seen_hits),
        "intervalSeconds": interval / 1000,
        "power": power,
        "pipeline": b.pipeline,
        "line": line,
    })
}

fn sync_loop(rx: std::sync::mpsc::Receiver<SyncMsg>) {
    let a = agent();
    // Back on after a deliberate quit: partners were told it went off, so tell them it's on again.
    if a.signed_in()
        && a.state.lock().unwrap().reported_off
        && let Some((base, token)) = a.creds()
    {
        let api = Api { base: &base, token: Some(&token), transport: &a.http };
        if api.set_monitoring("screen", "on").is_ok() {
            let mut st = a.state.lock().unwrap();
            st.reported_off = false;
            a.save_state(&st);
        }
    }
    // The first flush comes from the scanner after its first tick, so the first heartbeat reports real capture
    // state instead of opening a gap at every start.
    let mut tuning_started = false;
    loop {
        let reason = match rx.recv_timeout(FLUSH_INTERVAL) {
            Ok(SyncMsg::Flush(r)) => r,
            Err(RecvTimeoutError::Timeout) => "timer",
            Err(RecvTimeoutError::Disconnected) => return,
        };
        if a.signed_in() {
            // Paused (locked, display off) isn't a gap: the screen just has nothing to show.
            let sharing =
                a.capturing.load(Ordering::Relaxed) || a.pause_reason().is_some() || !a.scanned.load(Ordering::Relaxed);
            a.flush_with_tuning(sharing, reason, Some(&mut tuning_started));
        }
    }
}

// MARK: - Window and tray

fn tray_icon(rgb: [u8; 3]) -> HICON {
    sun_icon(unsafe { GetSystemMetrics(SM_CXSMICON) }.max(16) as u32, rgb)
}

/// The small Shield as an icon `size` pixels square, the shield in `rgb` (the tray; Dec 18, before the sun alone).
pub fn sun_icon(size: u32, rgb: [u8; 3]) -> HICON {
    let rgba = small_icon_rgba(size, rgb);
    // Straight (not premultiplied) BGRA: that's what 32-bit icon colour bitmaps hold.
    let bgra: Vec<u8> = rgba.chunks(4).flat_map(|p| [p[2], p[1], p[0], p[3]]).collect();
    unsafe {
        let bi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: size as i32,
                biHeight: -(size as i32),
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits = std::ptr::null_mut();
        let color = CreateDIBSection(None, &bi, DIB_RGB_COLORS, &mut bits, None, 0).unwrap_or_default();
        if !bits.is_null() {
            std::ptr::copy_nonoverlapping(bgra.as_ptr(), bits as *mut u8, bgra.len());
        }
        // An all-zero AND mask: the alpha channel does the shaping. One bit per pixel, rows padded to 16 bits.
        let zeros = vec![0u8; (size as usize).div_ceil(16) * 2 * size as usize];
        let mask = CreateBitmap(size as i32, size as i32, 1, 1, Some(zeros.as_ptr() as *const core::ffi::c_void));
        let info = ICONINFO { fIcon: true.into(), xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color };
        let icon = CreateIconIndirect(&info).unwrap_or_default();
        let _ = DeleteObject(color.into());
        let _ = DeleteObject(mask.into());
        icon
    }
}

/// (icon colour, menu/tooltip line) for the current state.
fn tray_status() -> ([u8; 3], String) {
    let a = agent();
    // The shield's colour: the icon's sand when all is well.
    const AMBER: [u8; 3] = [233, 168, 94];
    const GREY: [u8; 3] = [154, 148, 138];
    const CORAL: [u8; 3] = [207, 102, 74];
    match a.pause_reason() {
        Some("signed out") => (GREY, "Sunshine: not signed in".into()),
        Some(r) => (AMBER, format!("Sunshine: paused while {r}")),
        None if !a.capturing.load(Ordering::Relaxed) => (CORAL, "Sunshine: can't see the screen".into()),
        None => (AMBER, "Sunshine: monitoring on".into()),
    }
}

fn tray_data(hwnd: HWND) -> NOTIFYICONDATAW {
    let (rgb, tip) = tray_status();
    let mut nid = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        uFlags: NIF_ICON | NIF_MESSAGE | NIF_TIP,
        uCallbackMessage: WM_TRAY,
        hIcon: tray_icon(rgb),
        ..Default::default()
    };
    for (d, s) in nid.szTip.iter_mut().zip(tip.encode_utf16().take(127)) {
        *d = s;
    }
    nid
}

fn tray_add(hwnd: HWND) {
    let mut nid = tray_data(hwnd);
    unsafe {
        let _ = Shell_NotifyIconW(NIM_ADD, &nid);
        nid.Anonymous.uVersion = NOTIFYICON_VERSION_4;
        let _ = Shell_NotifyIconW(NIM_SETVERSION, &nid);
        let _ = DestroyIcon(nid.hIcon);
    }
}

fn tray_update(hwnd: HWND) {
    let nid = tray_data(hwnd);
    unsafe {
        let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
        let _ = DestroyIcon(nid.hIcon);
    }
}

/// "Get this content off your screen", the iOS warning's copy, as the tray icon's notification (a toast on Windows 10
/// and 11). Generic text only: it can show on the lock screen. Every urgent scan posts one; partners' emails follow
/// the episode window instead.
fn content_warning(hwnd: HWND, test: bool) {
    let mut nid = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        uFlags: NIF_INFO,
        dwInfoFlags: NIIF_WARNING,
        ..Default::default()
    };
    let body = if test { "Test mode" } else { "Your partners have been alerted." };
    for (d, s) in nid.szInfoTitle.iter_mut().zip("Get this content off your screen".encode_utf16().take(63)) {
        *d = s;
    }
    for (d, s) in nid.szInfo.iter_mut().zip(body.encode_utf16().take(255)) {
        *d = s;
    }
    let ok = unsafe { Shell_NotifyIconW(NIM_MODIFY, &nid) }.as_bool();
    REVIEW_SHOWN.store(false, Ordering::Relaxed);
    log::line(format!("content-warning-posted test={test} ok={ok}"));
}

/// "Sunshine is signed out" for a sign-in lost without the user choosing it (Dec 16), as the Mac and iPhone say it.
/// Clicking it opens the window, which is on Sign in.
fn signed_out_notice(hwnd: HWND) {
    let mut nid = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        uFlags: NIF_INFO,
        dwInfoFlags: NIIF_WARNING,
        ..Default::default()
    };
    for (d, s) in nid.szInfoTitle.iter_mut().zip("Sunshine is signed out".encode_utf16().take(63)) {
        *d = s;
    }
    for (d, s) in nid.szInfo.iter_mut().zip("Sign in again to keep monitoring on.".encode_utf16().take(255)) {
        *d = s;
    }
    let ok = unsafe { Shell_NotifyIconW(NIM_MODIFY, &nid) }.as_bool();
    REVIEW_SHOWN.store(false, Ordering::Relaxed);
    log::line(format!("sign-in-notice-posted ok={ok}"));
}

/// "Sunshine saw something concerning" for a new review-level event (once per episode, as the event is): gentler than
/// the warning, and generic text only for the lock screen. Clicking it opens Reports.
fn review_notice(hwnd: HWND) {
    let mut nid = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        uFlags: NIF_INFO,
        dwInfoFlags: NIIF_INFO,
        ..Default::default()
    };
    for (d, s) in nid.szInfoTitle.iter_mut().zip("Sunshine saw something concerning".encode_utf16().take(63)) {
        *d = s;
    }
    for (d, s) in nid.szInfo.iter_mut().zip("It will be in your next report.".encode_utf16().take(255)) {
        *d = s;
    }
    let ok = unsafe { Shell_NotifyIconW(NIM_MODIFY, &nid) }.as_bool();
    REVIEW_SHOWN.store(ok, Ordering::Relaxed);
    log::line(format!("review-notice-posted ok={ok}"));
}

fn tray_remove(hwnd: HWND) {
    let nid = NOTIFYICONDATAW { cbSize: size_of::<NOTIFYICONDATAW>() as u32, hWnd: hwnd, uID: 1, ..Default::default() };
    unsafe {
        let _ = Shell_NotifyIconW(NIM_DELETE, &nid);
    }
}

fn show_menu(hwnd: HWND) {
    let (_, status) = tray_status();
    unsafe {
        let Ok(menu) = CreatePopupMenu() else { return };
        let status = HSTRING::from(status.trim_start_matches("Sunshine: "));
        let _ = AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, &status);
        let _ = AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null());
        let _ = AppendMenuW(menu, MF_STRING, ID_OPEN, w!("Open Sunshine"));
        let _ = AppendMenuW(menu, MF_STRING, ID_QUIT, w!("Quit Sunshine"));
        let _ = SetMenuDefaultItem(menu, ID_OPEN as u32, 0);
        let mut pt = POINT::default();
        let _ = GetCursorPos(&mut pt);
        // Required so the menu closes when the user clicks elsewhere.
        let _ = SetForegroundWindow(hwnd);
        let _ = TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, pt.x, pt.y, None, hwnd, None);
        let _ = PostMessageW(Some(hwnd), WM_NULL, WPARAM(0), LPARAM(0));
        let _ = DestroyMenu(menu);
    }
}

/// Tells the server, by install ID and without a token, that this PC lost its sign-in: partners hear of it unless it's
/// signed back in soon. On its own thread; failures are only logged.
fn report_lost_sign_in() {
    std::thread::spawn(|| {
        let a = agent();
        let Some(base) = a.state.lock().unwrap().server.as_ref().map(|s| s.base_url.clone()) else { return };
        let api = Api { base: &base, token: None, transport: &a.http };
        let r = api.report_lost_sign_in(&a.install_id, "windows");
        log::line(format!("lost-sign-in-reported ok={}", r.is_ok()));
    });
}

pub fn open_settings() {
    if let Err(e) = std::process::Command::new(system::exe_path()).arg("--settings").spawn() {
        log::line(format!("settings-spawn-failed {e}"));
    }
}

/// The settings window on Reports: a new window opens there (`--reports`); one already open comes forward and goes
/// there on its next status poll (`REPORTS_ASKS`).
fn open_reports() {
    REPORTS_ASKS.fetch_add(1, Ordering::Relaxed);
    if let Err(e) = std::process::Command::new(system::exe_path()).args(["--settings", "--reports"]).spawn() {
        log::line(format!("settings-spawn-failed {e}"));
    }
}

/// Quit from the tray. Signed in, it's a deliberate "off": confirm, tell partners, then send the last heartbeat.
/// The network calls run on a worker so the tray and shutdown messages stay answered; `QUIT_DEADLINE` caps the wait.
fn quit(hwnd: HWND) {
    let a = agent();
    if QUITTING.swap(true, Ordering::Relaxed) {
        return;
    }
    if a.signed_in() {
        let answer = unsafe {
            MessageBoxW(
                Some(hwnd),
                w!("Monitoring stops and your partners are emailed."),
                w!("Quit Sunshine?"),
                MB_OKCANCEL | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_SETFOREGROUND,
            )
        };
        if answer != IDOK {
            QUITTING.store(false, Ordering::Relaxed);
            return;
        }
        std::thread::spawn(|| {
            let a = agent();
            a.report_off("quit");
            a.request_exit();
        });
        unsafe {
            SetTimer(Some(hwnd), QUIT_TIMER, QUIT_DEADLINE_MS, None);
        }
        return;
    }
    finish_quit(hwnd);
}

/// Checks for a newer version now and then, for as long as the agent runs.
fn update_loop() {
    std::thread::sleep(UPDATE_FIRST_CHECK);
    loop {
        let failed = check_for_update();
        std::thread::sleep(if failed { UPDATE_RETRY } else { UPDATE_INTERVAL });
    }
}

/// A signed, newer installer is downloaded (not on a metered connection, as models) and run silently. The installer
/// stops this agent with `--stop-for-update`, replaces the files and starts the new version; if it fails, it starts
/// this one again (`sunshine.iss`). Signed in or not: an update never changes the sign-in. Skipped while Settings →
/// Automatic updates is off. Returns true when the check or download failed, so it's tried again soon.
fn check_for_update() -> bool {
    let a = agent();
    if a.state.lock().unwrap().updates_off {
        log::line("update-skipped off");
        return false;
    }
    let dir = system::data_dir().join("updates");
    let m = match update::check(&a.http, env!("CARGO_PKG_VERSION"), &update::PUBLIC_KEY) {
        Ok(Check::Current) => {
            update::prune(&dir, None);
            log::line("update-current");
            return false;
        }
        Ok(Check::Newer(m)) => m,
        Err(e) => {
            log::line(format!("update-failed {e}"));
            return true;
        }
    };
    if system::metered() && !a.state.lock().unwrap().developer.metered_downloads {
        log::line(format!("update-deferred version={} metered=1", m.version));
        return false;
    }
    let path = match update::download(&a.http, &m, &dir) {
        Ok(path) => path,
        Err(e) => {
            log::line(format!("update-failed version={} {e}", m.version));
            return true;
        }
    };
    update::prune(&dir, Some(&m.file));
    if QUITTING.load(Ordering::Relaxed) {
        return false;
    }
    log::line(format!("update-installing version={}", m.version));
    let install_log = system::data_dir().join("update-install.log");
    let started = std::process::Command::new(&path)
        .args(["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/SP-"])
        .arg(format!("/LOG={}", install_log.display()))
        .spawn();
    if let Err(e) = started {
        log::line(format!("update-failed version={} launch {e}", m.version));
        return true;
    }
    false
}

fn finish_quit(hwnd: HWND) {
    log::line("agent-quit");
    unsafe {
        let _ = DestroyWindow(hwnd);
    }
}

static TASKBAR_CREATED: OnceLock<u32> = OnceLock::new();

extern "system" fn wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let a = agent();
    match msg {
        WM_TRAY => {
            match (lparam.0 & 0xffff) as u32 {
                NIN_SELECT | NIN_KEYSELECT => open_settings(),
                NIN_BALLOONUSERCLICK if REVIEW_SHOWN.swap(false, Ordering::Relaxed) => open_reports(),
                NIN_BALLOONUSERCLICK if !a.signed_in() => open_settings(),
                WM_CONTEXTMENU => show_menu(hwnd),
                _ => {}
            }
            LRESULT(0)
        }
        WM_COMMAND => {
            match wparam.0 & 0xffff {
                ID_OPEN => open_settings(),
                ID_QUIT => quit(hwnd),
                _ => {}
            }
            LRESULT(0)
        }
        WM_WTSSESSION_CHANGE => {
            match wparam.0 as u32 {
                WTS_SESSION_LOCK => a.locked.store(true, Ordering::Relaxed),
                WTS_SESSION_UNLOCK | WTS_SESSION_LOGON => a.locked.store(false, Ordering::Relaxed),
                // Kept apart from locked: an RDP connect into an unlocked session never sends UNLOCK.
                WTS_CONSOLE_DISCONNECT | WTS_REMOTE_DISCONNECT => a.disconnected.store(true, Ordering::Relaxed),
                WTS_CONSOLE_CONNECT | WTS_REMOTE_CONNECT => a.disconnected.store(false, Ordering::Relaxed),
                _ => {}
            }
            a.wake_scanner();
            a.refresh_tray();
            LRESULT(0)
        }
        WM_POWERBROADCAST => {
            match wparam.0 as u32 {
                PBT_POWERSETTINGCHANGE => {
                    let s = unsafe { &*(lparam.0 as *const POWERBROADCAST_SETTING) };
                    if s.PowerSetting == GUID_CONSOLE_DISPLAY_STATE {
                        a.display_off.store(s.Data[0] == 0, Ordering::Relaxed);
                    }
                }
                PBT_APMSUSPEND => a.suspended.store(true, Ordering::Relaxed),
                PBT_APMRESUMEAUTOMATIC | PBT_APMRESUMESUSPEND => {
                    a.suspended.store(false, Ordering::Relaxed);
                    a.displays_changed.store(true, Ordering::Relaxed);
                }
                _ => {}
            }
            a.wake_scanner();
            a.refresh_tray();
            LRESULT(1)
        }
        WM_DISPLAYCHANGE => {
            shield::displays_changed();
            a.displays_changed.store(true, Ordering::Relaxed);
            a.wake_scanner();
            LRESULT(0)
        }
        WM_REFRESH => {
            tray_update(hwnd);
            LRESULT(0)
        }
        WM_WARN => {
            content_warning(hwnd, wparam.0 == 1);
            LRESULT(0)
        }
        WM_SHIELD => {
            shield::raise(wparam.0 == 1);
            LRESULT(0)
        }
        WM_REVIEW => {
            review_notice(hwnd);
            LRESULT(0)
        }
        WM_SIGNED_OUT => {
            signed_out_notice(hwnd);
            open_settings();
            LRESULT(0)
        }
        WM_QUIT_READY => {
            finish_quit(hwnd);
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == QUIT_TIMER => {
            log::line("quit-deadline");
            finish_quit(hwnd);
            LRESULT(0)
        }
        WM_DESTROY => {
            tray_remove(hwnd);
            unsafe { PostQuitMessage(0) };
            LRESULT(0)
        }
        // Shutdown and sign-out of Windows aren't "off": nothing is reported, so overnight isn't a gap.
        WM_QUERYENDSESSION => LRESULT(1),
        _ if Some(&msg) == TASKBAR_CREATED.get() => {
            tray_add(hwnd);
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) },
    }
}

pub fn run() {
    unsafe {
        // One agent per Windows session. A second start (Start menu, autostart race) opens the settings window.
        let _mutex = CreateMutexW(None, true, w!("Local\\SoulairAgent"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            open_settings();
            return;
        }
        // Physical pixels everywhere, so window rectangles line up with captured frames.
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    }
    system::migrate_data_dir();
    system::set_background_qos();
    system::register_autostart();
    system::register_url_scheme();

    let (tx, rx) = channel();
    let wake = unsafe { CreateEventW(None, false, false, PCWSTR::null()) }.expect("event");
    let state = State::load(&Agent::state_path());
    let agent = Agent {
        http: WinHttp::new().expect("WinHTTP"),
        token: Mutex::new(if state.server.is_some() { secret::token() } else { None }),
        state: Mutex::new(state),
        queue: Mutex::new(SyncQueue::load(Some(system::data_dir().join("queue.json")))),
        stats: Mutex::new(Stats::default()),
        sync_info: Mutex::new(SyncInfo::default()),
        sign_in: Mutex::new(SignIn::default()),
        locked: AtomicBool::new(false),
        disconnected: AtomicBool::new(false),
        flush_lock: Mutex::new(()),
        display_off: AtomicBool::new(false),
        suspended: AtomicBool::new(false),
        displays_changed: AtomicBool::new(false),
        capturing: AtomicBool::new(false),
        scanned: AtomicBool::new(false),
        wake: wake.0 as usize,
        sync_tx: Mutex::new(tx),
        hwnd: AtomicIsize::new(0),
        models_gen: AtomicU64::new(0),
        models_retry: AtomicBool::new(false),
        model_notes: Mutex::new(BTreeMap::new()),
        tuning_note: Mutex::new(None),
        reset_episodes: AtomicBool::new(false),
        models_lock: Mutex::new(()),
        minute_stats: Mutex::new(None),
        install_id: install_id(&system::machine_guid(), &system::user_sid()),
        os: system::os_version(),
    };
    if AGENT.set(agent).is_err() {
        return;
    }
    let a = self::agent();
    log::line(format!("agent-start version={} os={} signed_in={}", env!("CARGO_PKG_VERSION"), a.os, a.signed_in()));

    std::thread::Builder::new().name("scan".into()).spawn(scanner_loop).expect("thread");
    std::thread::Builder::new().name("sync".into()).spawn(move || sync_loop(rx)).expect("thread");
    std::thread::Builder::new().name("pipe".into()).spawn(|| ipc::serve(local_api::handle)).expect("thread");
    std::thread::Builder::new().name("update".into()).spawn(update_loop).expect("thread");

    unsafe {
        let instance = GetModuleHandleW(None).unwrap_or_default();
        let class = WNDCLASSW {
            lpfnWndProc: Some(wndproc),
            hInstance: instance.into(),
            lpszClassName: w!("SoulairAgent"),
            ..Default::default()
        };
        RegisterClassW(&class);
        let _ = TASKBAR_CREATED.set(RegisterWindowMessageW(w!("TaskbarCreated")));
        // A real (never shown) top-level window: message-only windows miss session, power and taskbar broadcasts.
        let Ok(hwnd) = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w!("SoulairAgent"),
            w!("SoulairAgent"),
            WS_POPUP,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(instance.into()),
            None,
        ) else {
            log::line("window-create-failed");
            return;
        };
        a.hwnd.store(hwnd.0 as isize, Ordering::Relaxed);
        let _ = WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION);
        let _ =
            RegisterPowerSettingNotification(HANDLE(hwnd.0), &GUID_CONSOLE_DISPLAY_STATE, DEVICE_NOTIFY_WINDOW_HANDLE);
        tray_add(hwnd);
        shield::restore_after_restart();

        let set_up = a.state.lock().unwrap().onboarding_complete;
        if !a.signed_in() && set_up && a.state.lock().unwrap().server.is_some() {
            // Set up before, but the token is gone: say why the window opened on Sign in (Dec 16).
            log::line("auth-sign-in-lost reason=no-token");
            signed_out_notice(hwnd);
            report_lost_sign_in();
        }
        if !a.signed_in() || !set_up {
            open_settings();
        }

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}
