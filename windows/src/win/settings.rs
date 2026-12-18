//! The settings window: a WebView2 page (`ui/`) in its own process, so its memory is only in use while the window is
//! open. The page holds no state and no token: `/api/*` requests are forwarded to the agent over the pipe.

use std::borrow::Cow;

use tao::dpi::LogicalSize;
use tao::event::{Event, WindowEvent};
use tao::event_loop::{ControlFlow, EventLoop};
use tao::window::{Icon, WindowBuilder};
use windows::Win32::Foundation::{ERROR_ALREADY_EXISTS, GetLastError};
use windows::Win32::System::Threading::{CreateMutexW, OpenMutexW, SYNCHRONIZATION_SYNCHRONIZE};
use windows::Win32::UI::WindowsAndMessaging::{
    MB_ICONINFORMATION, MB_OK, MessageBoxW, SW_RESTORE, SetForegroundWindow, ShowWindow,
};
use windows::core::w;
use wry::http::{Request, Response, header};
use wry::{WebContext, WebViewBuilder};

use crate::core::shield::small_icon_rgba;

use super::ipc;
use super::system;

const ORIGIN: &str = "http://soulair.localhost";
const CSP: &str = "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'";

fn asset(path: &str) -> Option<(&'static str, &'static [u8])> {
    Some(match path {
        "/" | "/index.html" => ("text/html; charset=utf-8", include_bytes!("../../ui/index.html")),
        "/app.js" => ("text/javascript; charset=utf-8", include_bytes!("../../ui/app.js")),
        "/style.css" => ("text/css; charset=utf-8", include_bytes!("../../ui/style.css")),
        "/shield.svg" => ("image/svg+xml", include_bytes!("../../ui/shield.svg")),
        _ => return None,
    })
}

fn respond(status: u16, content_type: &str, body: Vec<u8>) -> Response<Cow<'static, [u8]>> {
    Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, content_type)
        .header(header::CACHE_CONTROL, "no-store")
        .header("Content-Security-Policy", CSP)
        .body(Cow::Owned(body))
        .unwrap()
}

/// Static files from the binary, or a request forwarded to the agent.
fn handle(req: Request<Vec<u8>>) -> Response<Cow<'static, [u8]>> {
    let path = req.uri().path();
    // Opened here, not by the agent: Windows only lets the process the user is clicking in bring a window forward.
    if path == "/api/local/open-logs" {
        system::open_folder(&system::data_dir());
        return respond(200, "application/json", b"{}".to_vec());
    }
    if let Some(rest) = path.strip_prefix("/api") {
        let path = match req.uri().query() {
            Some(q) => format!("{rest}?{q}"),
            None => rest.to_string(),
        };
        let body = serde_json::from_slice(req.body()).ok();
        let r = ipc::call(&ipc::Request { method: req.method().as_str().to_string(), path, body });
        let (status, body) = match r {
            Some(r) => (r.status, r.body),
            None => (503, serde_json::json!({ "error": "agent" })),
        };
        if rest == "/local/signin/browser"
            && let Some(url) = body.get("url").and_then(|u| u.as_str())
        {
            system::open_url(url);
        }
        return respond(status, "application/json", serde_json::to_vec(&body).unwrap_or_default());
    }
    match asset(path) {
        Some((ct, bytes)) => respond(200, ct, bytes.to_vec()),
        None => respond(404, "text/plain", b"not found".to_vec()),
    }
}

/// `reports`: open on the Reports page (from the review notification). A window already open just comes forward; the
/// agent's `reportsAsk` takes it there.
pub fn run(reports: bool) {
    system::set_foreground_qos();
    unsafe {
        let _mutex = CreateMutexW(None, true, w!("Local\\SoulairSettings"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            if let Some(h) = system::settings_window() {
                let _ = ShowWindow(h, SW_RESTORE);
                let _ = SetForegroundWindow(h);
            }
            return;
        }
        // The page is only a view onto the agent; make sure there is one.
        if OpenMutexW(SYNCHRONIZATION_SYNCHRONIZE, false, w!("Local\\SoulairAgent")).is_err() {
            let _ = std::process::Command::new(system::exe_path()).spawn();
        }
    }

    let event_loop = EventLoop::new();
    let icon = Icon::from_rgba(small_icon_rgba(64, [232, 163, 61]), 64, 64).ok();
    let window = WindowBuilder::new()
        .with_title(system::SETTINGS_TITLE)
        .with_inner_size(LogicalSize::new(560.0, 780.0))
        .with_min_inner_size(LogicalSize::new(420.0, 520.0))
        .with_window_icon(icon)
        .build(&event_loop)
        .expect("window");

    let mut context = WebContext::new(Some(system::data_dir().join("WebView2")));
    let webview = WebViewBuilder::new_with_web_context(&mut context)
        // Cream, so there's no white flash before the page paints.
        .with_background_color((251, 247, 240, 255))
        .with_asynchronous_custom_protocol("soulair".into(), |_id, req, responder| {
            std::thread::spawn(move || responder.respond(handle(req)));
        })
        .with_url(if reports { format!("{ORIGIN}/#reports") } else { format!("{ORIGIN}/") })
        // Anything outside the app opens in the default browser.
        .with_navigation_handler(|url| {
            let inside = url.starts_with(ORIGIN);
            if !inside {
                system::open_url(&url);
            }
            inside
        })
        .with_new_window_req_handler(|url, _| {
            system::open_url(&url);
            wry::NewWindowResponse::Deny
        })
        .with_devtools(cfg!(debug_assertions))
        .build(&window);
    let Ok(webview) = webview else {
        // No WebView2 runtime (LTSC, offline Windows 10): say how to get it rather than vanish.
        unsafe {
            MessageBoxW(
                None,
                w!(
                    "Sunshine's settings need the Microsoft Edge WebView2 Runtime. Select OK to download it, then open Sunshine again."
                ),
                w!("Sunshine"),
                MB_OK | MB_ICONINFORMATION,
            );
        }
        system::open_url("https://go.microsoft.com/fwlink/p/?LinkId=2124703");
        return;
    };

    event_loop.run(move |event, _, control_flow| {
        let _keep = &webview;
        *control_flow = ControlFlow::Wait;
        if let Event::WindowEvent { event: WindowEvent::CloseRequested, .. } = event {
            *control_flow = ControlFlow::Exit;
        }
    });
}
