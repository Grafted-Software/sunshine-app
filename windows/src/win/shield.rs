//! Sunshine Shield (Dec 17): when a scan sees something at urgent, before its second look, cover every monitor with a
//! topmost window that takes focus, and mute every output device, until the user picks Return. The cover can list the
//! open apps and close one, or open Task Manager.
//!
//! Everything here runs on the agent's main (window) thread. The cover windows are left out of screen capture
//! (`WDA_EXCLUDEFROMCAPTURE`), so the scan keeps seeing what's behind them: the second look and the reports work as
//! before, and an alert seen while the cover is up goes out at digest level with the Shield note
//! (`OutgoingEvent::shielded`). Logs carry counts only, never app names or titles.

use std::cell::RefCell;
use std::sync::atomic::{AtomicBool, Ordering};

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DwmGetWindowAttribute};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
use windows::Win32::Media::Audio::{DEVICE_STATE_ACTIVE, IMMDeviceEnumerator, MMDeviceEnumerator, eRender};
use windows::Win32::System::Com::{
    CLSCTX_ALL, COINIT_APARTMENTTHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::{
    AttachThreadInput, GetCurrentProcessId, GetCurrentThreadId, OpenProcess, PROCESS_TERMINATE, TerminateProcess,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{SetFocus, VK_RETURN, VK_SPACE, VK_TAB};
use windows::Win32::UI::Shell::{QUNS_RUNNING_D3D_FULL_SCREEN, SHQueryUserNotificationState, ShellExecuteW};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{BOOL, HSTRING, PCWSTR, w};

use super::agent::agent;
use super::{log, system};

/// The cover is up (or going up). Read by the scan thread to mark events and skip the content warning.
pub static UP: AtomicBool = AtomicBool::new(false);

const CLASS: PCWSTR = w!("SunshineShield");
/// Puts the cover back on top of any other always-on-top window.
const TOP_TIMER: usize = 1;
const TOP_EVERY_MS: u32 = 2_000;
/// After asking an app to close, look again this soon and offer Force close if it's still open.
const CLOSE_TIMER: usize = 2;
const CLOSE_WAIT_MS: u32 = 3_000;
const MAX_APPS: usize = 8;

/// Closing these would take down the taskbar or every Store app, or is Sunshine itself.
const KEEP: [&str; 5] = ["explorer", "applicationframehost", "sunshine", "textinputhost", "shellexperiencehost"];

// Calm sunshine (`Theme`): cream, ink, muted and amber. COLORREF is 0x00BBGGRR.
const CREAM: COLORREF = COLORREF(0x00F0_F7FB);
const INK: COLORREF = COLORREF(0x0017_1A1C);
const MUTED: COLORREF = COLORREF(0x005F_686E);
const AMBER: COLORREF = COLORREF(0x003D_A3E8);
const CARD: COLORREF = COLORREF(0x00FF_FFFF);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Action {
    Return,
    ToggleApps,
    TaskManager,
    Close(usize),
    Force(usize),
}

#[derive(Clone, PartialEq, Eq)]
enum AppState {
    Open,
    Closing,
    /// Still open after a polite close: offer Force close.
    Stuck,
    /// Sunshine can't close it (an admin app): use Task Manager.
    Refused,
}

struct App {
    pid: u32,
    name: String,
    windows: Vec<HWND>,
    state: AppState,
}

#[derive(Default)]
struct Cover {
    windows: Vec<HWND>,
    /// Output devices this cover muted (their IDs), to unmute on Return.
    muted: Vec<String>,
    apps: Option<Vec<App>>,
    /// Keyboard focus among the buttons, once Tab is pressed; none at first, so a key meant for a game does nothing.
    focus: Option<usize>,
    /// Task Manager was opened: the cover stops forcing itself on top until it's clicked again.
    yielded: bool,
    up_at: i64,
}

thread_local! {
    static COVER: RefCell<Option<Cover>> = const { RefCell::new(None) };
    /// Each button's place on the last paint, per window, for clicks.
    static HITS: RefCell<Vec<(HWND, RECT, Action)>> = const { RefCell::new(Vec::new()) };
}

/// Puts the cover up on every monitor and mutes every output device. Nothing if it's already up.
pub fn raise(test: bool) {
    if COVER.with(|c| c.borrow().is_some()) {
        return;
    }
    UP.store(true, Ordering::Relaxed);
    // An exclusive full-screen game owns the display and can't be covered: minimise it first (Dec 17 review).
    let exclusive = unsafe { SHQueryUserNotificationState() }.is_ok_and(|s| s == QUNS_RUNNING_D3D_FULL_SCREEN);
    let front = unsafe { GetForegroundWindow() };
    if exclusive && !front.0.is_null() {
        unsafe {
            let _ = ShowWindow(front, SW_MINIMIZE);
        }
    }
    let muted = mute_all();
    remember_muted(&muted);
    let mut cover = Cover { muted, up_at: crate::core::time::now_ms(), ..Default::default() };
    cover.windows = open_windows();
    let n = cover.windows.len();
    COVER.with(|c| *c.borrow_mut() = Some(cover));
    if n == 0 {
        log::line("shield-no-window");
        lower("no-window");
        return;
    }
    let focused = take_focus();
    unsafe {
        // A game may have trapped the pointer in its window.
        let _ = ClipCursor(None);
    }
    log::line(format!(
        "shield-up test={test} monitors={n} focus={focused} exclusive={exclusive} muted={}",
        COVER.with(|c| c.borrow().as_ref().map_or(0, |c| c.muted.len()))
    ));
}

/// Takes the cover down and gives the sound back.
pub fn lower(reason: &str) {
    let Some(cover) = COVER.with(|c| c.borrow_mut().take()) else { return };
    HITS.with(|h| h.borrow_mut().clear());
    for h in &cover.windows {
        unsafe {
            let _ = DestroyWindow(*h);
        }
    }
    unmute(&cover.muted);
    remember_muted(&[]);
    UP.store(false, Ordering::Relaxed);
    let secs = (crate::core::time::now_ms() - cover.up_at) / 1000;
    log::line(format!("shield-down reason={reason} secs={secs}"));
}

/// Monitors came or went: cover the new set.
pub fn displays_changed() {
    let old = COVER.with(|c| c.borrow_mut().as_mut().map(|c| std::mem::take(&mut c.windows)));
    let Some(old) = old else { return };
    for h in old {
        unsafe {
            let _ = DestroyWindow(h);
        }
    }
    let windows = open_windows();
    COVER.with(|c| {
        if let Some(c) = c.borrow_mut().as_mut() {
            c.windows = windows;
        }
    });
    take_focus();
}

/// At agent start: unmute what a cover muted before Sunshine stopped (a crash or an update while it was up).
pub fn restore_after_restart() {
    let left = agent().state.lock().unwrap().shield_muted.clone();
    if !left.is_empty() {
        unmute(&left);
        remember_muted(&[]);
        log::line(format!("shield-unmuted-after-restart devices={}", left.len()));
    }
}

fn remember_muted(ids: &[String]) {
    let a = agent();
    let mut st = a.state.lock().unwrap();
    if st.shield_muted != ids {
        st.shield_muted = ids.to_vec();
        a.save_state(&st);
    }
}

// ---- Sound -------------------------------------------------------------------------------------------------------

fn enumerator() -> Option<IMMDeviceEnumerator> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()
    }
}

/// Mutes every active output device that wasn't muted already, and returns their IDs.
fn mute_all() -> Vec<String> {
    let mut muted = Vec::new();
    let Some(e) = enumerator() else { return muted };
    unsafe {
        let Ok(devices) = e.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE) else { return muted };
        for i in 0..devices.GetCount().unwrap_or(0) {
            let Ok(device) = devices.Item(i) else { continue };
            let Ok(id) = device.GetId() else { continue };
            let id_string = id.to_string().unwrap_or_default();
            CoTaskMemFree(Some(id.0 as *const core::ffi::c_void));
            let Ok(volume) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) else { continue };
            if volume.GetMute().is_ok_and(|m| m.as_bool()) {
                continue;
            }
            if volume.SetMute(true, std::ptr::null()).is_ok() {
                muted.push(id_string);
            }
        }
    }
    muted
}

fn unmute(ids: &[String]) {
    if ids.is_empty() {
        return;
    }
    let Some(e) = enumerator() else { return };
    for id in ids {
        unsafe {
            let Ok(device) = e.GetDevice(&HSTRING::from(id.as_str())) else { continue };
            if let Ok(volume) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                let _ = volume.SetMute(false, std::ptr::null());
            }
        }
    }
}

// ---- Windows -----------------------------------------------------------------------------------------------------

fn register_class() {
    static DONE: AtomicBool = AtomicBool::new(false);
    if DONE.swap(true, Ordering::Relaxed) {
        return;
    }
    unsafe {
        let instance = GetModuleHandleW(None).unwrap_or_default();
        let class = WNDCLASSW {
            lpfnWndProc: Some(wndproc),
            hInstance: instance.into(),
            lpszClassName: CLASS,
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            ..Default::default()
        };
        RegisterClassW(&class);
    }
}

fn monitors() -> Vec<RECT> {
    extern "system" fn each(m: HMONITOR, _: HDC, _: *mut RECT, data: LPARAM) -> BOOL {
        let list = unsafe { &mut *(data.0 as *mut Vec<RECT>) };
        let mut info = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() };
        if unsafe { GetMonitorInfoW(m, &mut info) }.as_bool() {
            list.push(info.rcMonitor);
        }
        true.into()
    }
    let mut list: Vec<RECT> = Vec::new();
    unsafe {
        let _ = EnumDisplayMonitors(None, None, Some(each), LPARAM(&mut list as *mut Vec<RECT> as isize));
    }
    list
}

/// One borderless, always-on-top window over each monitor, left out of capture.
fn open_windows() -> Vec<HWND> {
    register_class();
    let instance = unsafe { GetModuleHandleW(None).unwrap_or_default() };
    let mut out = Vec::new();
    for r in monitors() {
        let made = unsafe {
            CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
                CLASS,
                w!("Sunshine Shield"),
                WS_POPUP | WS_VISIBLE,
                r.left,
                r.top,
                r.right - r.left,
                r.bottom - r.top,
                None,
                None,
                Some(instance.into()),
                None,
            )
        };
        let Ok(h) = made else { continue };
        unsafe {
            // Windows 10 2004 and later; earlier, the scan sees the cover instead (still covered, nothing reported).
            if SetWindowDisplayAffinity(h, WDA_EXCLUDEFROMCAPTURE).is_err() {
                log::line("shield-capture-exclusion-failed");
            }
            let _ = SetTimer(Some(h), TOP_TIMER, TOP_EVERY_MS, None);
        }
        out.push(h);
    }
    out
}

/// Brings the cover in front with keyboard focus. Windows lets a background app take the foreground only in some
/// cases; joining the front window's input queue for the call is the usual way. Returns whether it worked.
fn take_focus() -> bool {
    let Some(target) = COVER.with(|c| c.borrow().as_ref().and_then(|c| c.windows.first().copied())) else {
        return false;
    };
    unsafe {
        let front = GetForegroundWindow();
        let front_thread = GetWindowThreadProcessId(front, None);
        let ours = GetCurrentThreadId();
        let joined = front_thread != 0 && front_thread != ours && AttachThreadInput(ours, front_thread, true).as_bool();
        let _ = SetForegroundWindow(target);
        let _ = BringWindowToTop(target);
        let _ = SetFocus(Some(target));
        if joined {
            let _ = AttachThreadInput(ours, front_thread, false);
        }
        GetForegroundWindow() == target
    }
}

fn on_top(h: HWND) {
    unsafe {
        let _ = SetWindowPos(h, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
}

fn repaint_all() {
    COVER.with(|c| {
        if let Some(c) = c.borrow().as_ref() {
            for h in &c.windows {
                unsafe {
                    let _ = InvalidateRect(Some(*h), None, true);
                }
            }
        }
    });
}

// ---- Open apps ---------------------------------------------------------------------------------------------------

/// The apps with a window the user could see, by process, Sunshine and the shell left out.
fn open_apps() -> Vec<App> {
    extern "system" fn each(h: HWND, data: LPARAM) -> BOOL {
        let list = unsafe { &mut *(data.0 as *mut Vec<(u32, HWND)>) };
        unsafe {
            let ex = GetWindowLongW(h, GWL_EXSTYLE) as u32;
            let mut cloaked = 0u32;
            let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut u32 as *mut core::ffi::c_void, 4);
            if IsWindowVisible(h).as_bool()
                && GetWindow(h, GW_OWNER).is_err()
                && ex & WS_EX_TOOLWINDOW.0 == 0
                && cloaked == 0
                && GetWindowTextLengthW(h) > 0
            {
                let mut pid = 0u32;
                GetWindowThreadProcessId(h, Some(&mut pid));
                list.push((pid, h));
            }
        }
        true.into()
    }
    let mut found: Vec<(u32, HWND)> = Vec::new();
    unsafe {
        let _ = EnumWindows(Some(each), LPARAM(&mut found as *mut Vec<(u32, HWND)> as isize));
    }
    let own = unsafe { GetCurrentProcessId() };
    let mut apps: Vec<App> = Vec::new();
    for (pid, h) in found {
        if pid == own {
            continue;
        }
        if let Some(app) = apps.iter_mut().find(|a| a.pid == pid) {
            app.windows.push(h);
            continue;
        }
        let Some(stem) = system::process_stem(pid) else { continue };
        if KEEP.contains(&stem.as_str()) {
            continue;
        }
        apps.push(App { pid, name: display_name(&stem), windows: vec![h], state: AppState::Open });
    }
    apps.truncate(MAX_APPS);
    apps
}

/// "chrome" → "Chrome", "msedge" → "Msedge": the program's file name, never a window title (a title can show what
/// was on screen).
fn display_name(stem: &str) -> String {
    let mut c = stem.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

fn close_app(i: usize) {
    let mut asked = false;
    COVER.with(|c| {
        let mut c = c.borrow_mut();
        let Some(app) = c.as_mut().and_then(|c| c.apps.as_mut()).and_then(|a| a.get_mut(i)) else { return };
        // Asking politely lets the app save; an admin app refuses the message (UIPI), so Task Manager it is.
        asked = app.windows.iter().any(|h| unsafe { PostMessageW(Some(*h), WM_CLOSE, WPARAM(0), LPARAM(0)) }.is_ok());
        app.state = if asked { AppState::Closing } else { AppState::Refused };
    });
    log::line(format!("shield-close asked={asked}"));
    if asked && let Some(h) = COVER.with(|c| c.borrow().as_ref().and_then(|c| c.windows.first().copied())) {
        unsafe {
            let _ = SetTimer(Some(h), CLOSE_TIMER, CLOSE_WAIT_MS, None);
        }
    }
    repaint_all();
}

fn force_close(i: usize) {
    let pid = COVER.with(|c| c.borrow().as_ref().and_then(|c| c.apps.as_ref()).and_then(|a| a.get(i)).map(|a| a.pid));
    let Some(pid) = pid else { return };
    let ok = unsafe {
        match OpenProcess(PROCESS_TERMINATE, false, pid) {
            Ok(h) => {
                let ok = TerminateProcess(h, 1).is_ok();
                let _ = CloseHandle(h);
                ok
            }
            Err(_) => false,
        }
    };
    log::line(format!("shield-force-close ok={ok}"));
    COVER.with(|c| {
        if let Some(app) = c.borrow_mut().as_mut().and_then(|c| c.apps.as_mut()).and_then(|a| a.get_mut(i)) {
            app.state = if ok { AppState::Closing } else { AppState::Refused };
        }
    });
    refresh_apps();
}

/// Looks at the open apps again: closed ones drop out, ones still closing are offered Force close.
fn refresh_apps() {
    let now = open_apps();
    COVER.with(|c| {
        let mut c = c.borrow_mut();
        let Some(apps) = c.as_mut().and_then(|c| c.apps.as_mut()) else { return };
        let before = std::mem::take(apps);
        *apps = now
            .into_iter()
            .map(|mut a| {
                if let Some(old) = before.iter().find(|o| o.pid == a.pid) {
                    a.state = match old.state {
                        AppState::Closing => AppState::Stuck,
                        ref s => s.clone(),
                    };
                }
                a
            })
            .collect();
    });
    repaint_all();
}

fn open_task_manager() {
    COVER.with(|c| {
        if let Some(c) = c.borrow_mut().as_mut() {
            c.yielded = true;
            // Still covering, but no longer above everything, so Task Manager can come up in front.
            for h in &c.windows {
                unsafe {
                    let _ =
                        SetWindowPos(*h, Some(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }
    });
    unsafe {
        ShellExecuteW(None, w!("open"), w!("taskmgr.exe"), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL);
    }
    log::line("shield-task-manager");
}

fn act(action: Action) {
    match action {
        Action::Return => lower("return"),
        Action::ToggleApps => {
            let open = COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.apps.is_some()));
            let apps = if open { None } else { Some(open_apps()) };
            COVER.with(|c| {
                if let Some(c) = c.borrow_mut().as_mut() {
                    c.apps = apps;
                    c.focus = None;
                }
            });
            repaint_all();
        }
        Action::TaskManager => open_task_manager(),
        Action::Close(i) => close_app(i),
        Action::Force(i) => force_close(i),
    }
}

// ---- Drawing -----------------------------------------------------------------------------------------------------

fn font(px: i32, weight: i32) -> HFONT {
    unsafe {
        CreateFontW(
            -px,
            0,
            0,
            0,
            weight,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            0,
            w!("Segoe UI"),
        )
    }
}

fn text(hdc: HDC, s: &str, r: RECT, f: HFONT, color: COLORREF, format: DRAW_TEXT_FORMAT) {
    let mut wide: Vec<u16> = s.encode_utf16().collect();
    let mut r = r;
    unsafe {
        let old = SelectObject(hdc, f.into());
        SetTextColor(hdc, color);
        SetBkMode(hdc, TRANSPARENT);
        DrawTextW(hdc, &mut wide, &mut r, format);
        SelectObject(hdc, old);
    }
}

fn button(hdc: HDC, r: RECT, label: &str, primary: bool, focused: bool, f: HFONT, s: f32) {
    unsafe {
        let fill = CreateSolidBrush(if primary { AMBER } else { CARD });
        let pen =
            CreatePen(PS_SOLID, ((if focused { 3.0 } else { 1.0 }) * s) as i32, if focused { INK } else { AMBER });
        let (ob, op) = (SelectObject(hdc, fill.into()), SelectObject(hdc, pen.into()));
        let radius = (20.0 * s) as i32;
        let _ = RoundRect(hdc, r.left, r.top, r.right, r.bottom, radius, radius);
        SelectObject(hdc, ob);
        SelectObject(hdc, op);
        let _ = DeleteObject(fill.into());
        let _ = DeleteObject(pen.into());
    }
    text(hdc, label, r, f, INK, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
}

/// The same panel on every monitor, centred: the owner's warning, what Shield did, and the buttons.
fn paint(h: HWND) {
    let mut ps = PAINTSTRUCT::default();
    let hdc = unsafe { BeginPaint(h, &mut ps) };
    let mut client = RECT::default();
    unsafe {
        let _ = GetClientRect(h, &mut client);
        let bg = CreateSolidBrush(CREAM);
        FillRect(hdc, &client, bg);
        let _ = DeleteObject(bg.into());
    }
    let s = unsafe { GetDpiForWindow(h) }.max(96) as f32 / 96.0;
    let px = |v: f32| (v * s) as i32;
    let (title, body, small, strong) =
        (font(px(30.0), 700), font(px(16.0), 400), font(px(13.0), 400), font(px(15.0), 600));
    let (w, top) = (client.right - client.left, client.bottom / 4);
    let column = |y: i32, height: f32, width: f32| RECT {
        left: (w - px(width)) / 2,
        top: y,
        right: (w + px(width)) / 2,
        bottom: y + px(height),
    };
    let mut hits = Vec::new();
    let mut y = top;
    // The content warning's copy (the owner's words), then how to use the cover.
    text(hdc, "Get this content off your screen", column(y, 44.0, 900.0), title, INK, DT_CENTER | DT_SINGLELINE);
    y += px(56.0);
    text(
        hdc,
        "Sunshine Shield covered your screens and muted the sound. Close the app, or return when you're ready.",
        column(y, 48.0, 640.0),
        body,
        MUTED,
        DT_CENTER | DT_WORDBREAK,
    );
    y += px(72.0);
    let (focus, apps) = COVER.with(|c| {
        let c = c.borrow();
        let c = c.as_ref();
        (
            c.and_then(|c| c.focus),
            c.map(|c| c.apps.as_ref().map(|a| a.iter().map(|a| (a.name.clone(), a.state.clone())).collect::<Vec<_>>())),
        )
    });
    let apps = apps.flatten();
    let labels: [(&str, Action, bool); 3] = [
        ("Return", Action::Return, true),
        (if apps.is_some() { "Hide open apps" } else { "Close an app" }, Action::ToggleApps, false),
        ("Open Task Manager", Action::TaskManager, false),
    ];
    let (bw, bh, gap) = (px(190.0), px(44.0), px(14.0));
    let row_w = bw * 3 + gap * 2;
    let mut x = (w - row_w) / 2;
    for (i, (label, action, primary)) in labels.iter().enumerate() {
        let r = RECT { left: x, top: y, right: x + bw, bottom: y + bh };
        button(hdc, r, label, *primary, focus == Some(i), strong, s);
        hits.push((h, r, *action));
        x += bw + gap;
    }
    y += bh + px(12.0);
    text(
        hdc,
        "Task Manager also opens with Ctrl+Shift+Esc.",
        column(y, 22.0, 640.0),
        small,
        MUTED,
        DT_CENTER | DT_SINGLELINE,
    );
    y += px(40.0);
    if let Some(apps) = apps {
        if apps.is_empty() {
            text(hdc, "No other apps are open.", column(y, 24.0, 640.0), body, MUTED, DT_CENTER | DT_SINGLELINE);
        }
        for (i, (name, state)) in apps.iter().enumerate() {
            let row = column(y, 44.0, 560.0);
            unsafe {
                let card = CreateSolidBrush(CARD);
                FillRect(hdc, &row, card);
                let _ = DeleteObject(card.into());
            }
            let name_r = RECT { left: row.left + px(16.0), right: row.right - px(220.0), ..row };
            text(hdc, name, name_r, strong, INK, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
            let right = RECT {
                left: row.right - px(206.0),
                top: row.top + px(6.0),
                right: row.right - px(8.0),
                bottom: row.bottom - px(6.0),
            };
            let n = 3 + i;
            match state {
                AppState::Open => {
                    button(hdc, right, "Close", false, focus == Some(n), small, s);
                    hits.push((h, right, Action::Close(i)));
                }
                AppState::Closing => text(hdc, "Closing…", right, small, MUTED, DT_CENTER | DT_VCENTER | DT_SINGLELINE),
                AppState::Stuck => {
                    button(hdc, right, "Force close (unsaved work is lost)", false, focus == Some(n), small, s);
                    hits.push((h, right, Action::Force(i)));
                }
                AppState::Refused => text(
                    hdc,
                    "Use Task Manager to close it",
                    right,
                    small,
                    MUTED,
                    DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                ),
            }
            y += px(52.0);
        }
    }
    unsafe {
        for f in [title, body, small, strong] {
            let _ = DeleteObject(f.into());
        }
        let _ = EndPaint(h, &ps);
    }
    HITS.with(|all| {
        let mut all = all.borrow_mut();
        all.retain(|(w, _, _)| *w != h);
        all.extend(hits);
    });
}

/// The buttons in Tab order (the same on every window).
fn actions() -> Vec<Action> {
    let mut seen = Vec::new();
    HITS.with(|all| {
        for (_, _, a) in all.borrow().iter() {
            if !seen.contains(a) {
                seen.push(*a);
            }
        }
    });
    seen
}

extern "system" fn wndproc(h: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match msg {
        WM_PAINT => {
            paint(h);
            LRESULT(0)
        }
        WM_ERASEBKGND => LRESULT(1),
        WM_LBUTTONUP => {
            let (x, y) = ((lparam.0 & 0xffff) as i16 as i32, ((lparam.0 >> 16) & 0xffff) as i16 as i32);
            let hit = HITS.with(|all| {
                all.borrow()
                    .iter()
                    .find(|(w, r, _)| *w == h && x >= r.left && x < r.right && y >= r.top && y < r.bottom)
                    .map(|(_, _, a)| *a)
            });
            if let Some(a) = hit {
                act(a);
            }
            LRESULT(0)
        }
        WM_KEYDOWN => {
            let key = wparam.0 as u16;
            let list = actions();
            if key == VK_TAB.0 && !list.is_empty() {
                COVER.with(|c| {
                    if let Some(c) = c.borrow_mut().as_mut() {
                        c.focus = Some(c.focus.map_or(0, |f| (f + 1) % list.len()));
                    }
                });
                repaint_all();
            } else if key == VK_RETURN.0 || key == VK_SPACE.0 {
                // Only a button chosen with Tab: a key meant for the game behind never drops the cover.
                if let Some(a) =
                    COVER.with(|c| c.borrow().as_ref().and_then(|c| c.focus)).and_then(|f| list.get(f).copied())
                {
                    act(a);
                }
            }
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == TOP_TIMER => {
            if !COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.yielded)) {
                on_top(h);
            }
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == CLOSE_TIMER => {
            unsafe {
                let _ = KillTimer(Some(h), CLOSE_TIMER);
            }
            refresh_apps();
            LRESULT(0)
        }
        WM_ACTIVATE => {
            // Back on the cover after Task Manager: on top again.
            if (wparam.0 & 0xffff) as u32 != WA_INACTIVE {
                let back = COVER.with(|c| {
                    let mut c = c.borrow_mut();
                    c.as_mut().is_some_and(|c| std::mem::replace(&mut c.yielded, false))
                });
                if back {
                    COVER
                        .with(|c| c.borrow().as_ref().map(|c| c.windows.clone()))
                        .unwrap_or_default()
                        .into_iter()
                        .for_each(on_top);
                }
            }
            unsafe { DefWindowProcW(h, msg, wparam, lparam) }
        }
        // Alt+F4 doesn't drop the cover: Return does.
        WM_CLOSE => LRESULT(0),
        _ => unsafe { DefWindowProcW(h, msg, wparam, lparam) },
    }
}
