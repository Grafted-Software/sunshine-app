//! The Windows client. One exe, several roles: the agent (no arguments), the settings window (`--settings`, plus
//! `--reports` to open on Reports), the sign-in hand-off (`sunshine://auth?…`, started by Windows from the browser
//! redirect), and the installer's `--stop-for-update` and `--uninstall`.

pub mod agent;
pub mod capture;
pub mod http;
pub mod ipc;
pub mod lifecycle;
pub mod local_api;
pub mod log;
pub mod models;
pub mod ocr;
pub mod scan;
pub mod secret;
pub mod settings;
pub mod shield;
pub mod system;

use windows::Win32::UI::WindowsAndMessaging::{
    ASFW_ANY, AllowSetForegroundWindow, SW_RESTORE, SetForegroundWindow, ShowWindow,
};

pub fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Some(url) = args.iter().find(|a| a.starts_with("sunshine:")) {
        // Started by the browser, so this process may take the foreground: pass that on to the agent (which opens the
        // settings window), and bring an already-open window forward ourselves.
        unsafe {
            let _ = AllowSetForegroundWindow(ASFW_ANY);
        }
        // The agent holds the PKCE verifier; give it the code and exit.
        let r = ipc::call(&ipc::Request {
            method: "POST".into(),
            path: "/local/auth-callback".into(),
            body: Some(serde_json::json!({ "url": url })),
        });
        log::line(format!("auth-handoff delivered={}", r.is_some()));
        unsafe {
            if let Some(h) = system::settings_window() {
                let _ = ShowWindow(h, SW_RESTORE);
                let _ = SetForegroundWindow(h);
            }
        }
    } else if args.iter().any(|a| a == "--uninstall") {
        lifecycle::uninstall();
    } else if args.iter().any(|a| a == "--stop-for-update") {
        lifecycle::stop_for_update();
    } else if args.iter().any(|a| a == "--settings") {
        settings::run(args.iter().any(|a| a == "--reports"));
    } else {
        agent::run();
    }
}
