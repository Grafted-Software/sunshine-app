//! What the installer and uninstaller run: `Sunshine.exe --stop-for-update` before replacing files, and
//! `Sunshine.exe --uninstall` before removing them.

use std::time::Duration;

use windows::Win32::Foundation::{CloseHandle, LPARAM, WAIT_TIMEOUT, WPARAM};
use windows::Win32::System::Threading::{OpenMutexW, ReleaseMutex, SYNCHRONIZATION_SYNCHRONIZE, WaitForSingleObject};
use windows::Win32::UI::WindowsAndMessaging::{PostMessageW, WM_CLOSE};
use windows::core::w;

use crate::core::api::Api;
use crate::core::model::Heartbeat;
use crate::core::queue::{SyncQueue, flush};
use crate::core::state::State;
use crate::core::time::{iso, now_ms};

use super::http::WinHttp;
use super::ipc::{Request, call};
use super::{log, secret, system};

const EXIT_WAIT: Duration = Duration::from_secs(30);

fn ask_agent(path: &str) -> bool {
    call(&Request { method: "POST".into(), path: path.into(), body: None }).is_some()
}

/// Waits until the running agent (the holder of its single-instance mutex) has exited.
fn wait_for_agent_exit() {
    unsafe {
        let Ok(h) = OpenMutexW(SYNCHRONIZATION_SYNCHRONIZE, false, w!("Local\\SoulairAgent")) else { return };
        // Returns when the agent's process ends (the mutex is then abandoned to us).
        if WaitForSingleObject(h, EXIT_WAIT.as_millis() as u32) != WAIT_TIMEOUT {
            let _ = ReleaseMutex(h);
        } else {
            log::line("agent-exit-timeout");
        }
        let _ = CloseHandle(h);
    }
}

/// An open settings window would keep Sunshine.exe locked while files are replaced or removed.
fn close_settings_window() {
    unsafe {
        if let Some(h) = system::settings_window() {
            let _ = PostMessageW(Some(h), WM_CLOSE, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn stop_for_update() {
    close_settings_window();
    if ask_agent("/local/stop-for-update") {
        wait_for_agent_exit();
    }
}

/// Uninstalling is a deliberate "off": partners are told, as with Quit. A running agent does it (it holds the
/// queue); otherwise this process does it from the saved state. Then autostart and the URL scheme are removed.
/// The data folder stays, so a reinstall picks up the same sign-in.
pub fn uninstall() {
    close_settings_window();
    if ask_agent("/local/uninstall") {
        wait_for_agent_exit();
    } else {
        report_off_directly();
    }
    system::unregister();
    log::line("uninstalled");
}

fn report_off_directly() {
    let state = State::load(&system::data_dir().join("state.json"));
    let (Some(server), Some(token)) = (state.server, secret::token()) else { return };
    let Some(http) = WinHttp::new() else { return };
    let api = Api { base: &server.base_url, token: Some(&token), transport: &http };
    let r = api.set_monitoring("screen", "off");
    let emailed = r.as_ref().is_ok_and(|e| *e);
    log::line(format!("monitoring-screen-off reason=uninstall-direct ok={} emailed={emailed}", r.is_ok()));
    let queue = std::sync::Mutex::new(SyncQueue::load(Some(system::data_dir().join("queue.json"))));
    let heartbeat = Heartbeat {
        at: iso(now_ms()),
        sharing: false,
        os: system::os_version(),
        app_version: env!("CARGO_PKG_VERSION").chars().take(20).collect(),
    };
    let _ = flush(&queue, &api, Some(heartbeat));
}
