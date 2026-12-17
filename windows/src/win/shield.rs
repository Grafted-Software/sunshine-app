//! Sunshine Shield (Dec 17, the owner's design): when a scan sees something at urgent, before its second look, cover
//! every monitor with a topmost window that takes focus and mute every output device. The cover counts the seconds
//! while it waits for the content to pass behind it, then offers Close Shield. From the cover the user can close an
//! app (then Close Shield is offered too) or call it a False Alarm (asked to confirm), which marks the alerts it
//! covered on the server.
//!
//! The cover windows run on the agent's main (window) thread and are left out of screen capture
//! (`WDA_EXCLUDEFROMCAPTURE`), so the scan keeps seeing what's behind them. Alerts seen while the cover is up go out
//! at digest level with the Shield note (`OutgoingEvent::shielded`). Once it's closed, monitoring goes on as usual and
//! the cover doesn't go up again for the tuning's `shieldWindowMinutes`. A cover raised by test mode or the Developer
//! button marks nothing. Logs carry counts only, never app names or titles.

use std::cell::RefCell;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};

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

use crate::core::model::OutgoingEvent;
use crate::core::time::now_ms;

use super::agent::{agent, sun_icon};
use super::{log, system};

/// The cover is up (or going up). Read by the scan thread to mark events, skip the warning and scan sooner.
pub static UP: AtomicBool = AtomicBool::new(false);
/// The scan says the content behind the cover has passed (`core::shield::Watch`).
pub static PASSED: AtomicBool = AtomicBool::new(false);
/// This cover came from test mode or the Developer button: its alerts aren't marked, nothing goes on the report.
static TEST: AtomicBool = AtomicBool::new(false);
/// When the cover was last closed (ms), for `shieldWindowMinutes`; 0 = not since the agent started.
static CLOSED_AT: AtomicI64 = AtomicI64::new(0);
/// The alerts this cover marked, for False Alarm.
static EVENTS: Mutex<Vec<String>> = Mutex::new(Vec::new());

const CLASS: PCWSTR = w!("SunshineShield");
/// Puts the cover back on top of any other always-on-top window, and moves the seconds counter on.
const TICK_TIMER: usize = 1;
const TICK_MS: u32 = 1_000;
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

/// Whether the cover may go up now (not within `window_ms` of being closed).
pub fn may_raise(now: i64, window_ms: i64) -> bool {
    let closed = CLOSED_AT.load(Ordering::Relaxed);
    crate::core::shield::may_raise(now, (closed > 0).then_some(closed), window_ms)
}

/// An alert seen while the cover is up: digest level with the Shield note, remembered for False Alarm. A test cover
/// leaves it as it is.
pub fn mark(e: OutgoingEvent) -> OutgoingEvent {
    if TEST.load(Ordering::Relaxed) || e.category == "test" {
        return e;
    }
    EVENTS.lock().unwrap().push(e.id.clone());
    e.shielded()
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Action {
    CloseShield,
    ToggleApps,
    FalseAlarm,
    ConfirmFalseAlarm,
    Cancel,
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
    /// Output devices this cover muted (their IDs), to unmute when it closes.
    muted: Vec<String>,
    apps: Option<Vec<App>>,
    /// An app was closed from the cover: Close Shield is offered.
    closed_app: bool,
    /// False Alarm was picked: asking to confirm.
    confirming: bool,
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
    static ICON: RefCell<Option<(u32, HICON)>> = const { RefCell::new(None) };
}

/// Puts the cover up on every monitor and mutes every output device. Nothing if it's already up.
pub fn raise(test: bool) {
    if COVER.with(|c| c.borrow().is_some()) {
        return;
    }
    UP.store(true, Ordering::Relaxed);
    TEST.store(test, Ordering::Relaxed);
    EVENTS.lock().unwrap().clear();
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
    let mut cover = Cover { muted, up_at: now_ms(), ..Default::default() };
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

/// Takes the cover down and gives the sound back; monitoring goes on as usual, as a new episode, so what's still on
/// screen is a normal alert. `false_alarm`: mark the alerts it covered.
fn lower(reason: &str) {
    let Some(cover) = COVER.with(|c| c.borrow_mut().take()) else { return };
    HITS.with(|h| h.borrow_mut().clear());
    for h in &cover.windows {
        unsafe {
            let _ = DestroyWindow(*h);
        }
    }
    unmute(&cover.muted);
    remember_muted(&[]);
    let marked = std::mem::take(&mut *EVENTS.lock().unwrap());
    let a = agent();
    if reason == "false-alarm" && !marked.is_empty() {
        let mut st = a.state.lock().unwrap();
        st.shield_false_alarms.extend(marked.iter().cloned());
        a.save_state(&st);
        drop(st);
        a.request_flush("false-alarm");
    }
    a.reset_episodes.store(true, Ordering::Relaxed);
    CLOSED_AT.store(now_ms(), Ordering::Relaxed);
    PASSED.store(false, Ordering::Relaxed);
    UP.store(false, Ordering::Relaxed);
    let secs = (now_ms() - cover.up_at) / 1000;
    log::line(format!("shield-down reason={reason} secs={secs} alerts={}", marked.len()));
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
            let _ = SetTimer(Some(h), TICK_TIMER, TICK_MS, None);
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

fn with_cover(f: impl FnOnce(&mut Cover)) {
    COVER.with(|c| {
        if let Some(c) = c.borrow_mut().as_mut() {
            f(c);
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

/// "chrome" → "Chrome": the program's file name, never a window title (a title can show what was on screen).
fn display_name(stem: &str) -> String {
    let mut c = stem.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

fn close_app(i: usize) {
    let mut asked = false;
    with_cover(|c| {
        let Some(app) = c.apps.as_mut().and_then(|a| a.get_mut(i)) else { return };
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
    with_cover(|c| {
        if let Some(app) = c.apps.as_mut().and_then(|a| a.get_mut(i)) {
            app.state = if ok { AppState::Closing } else { AppState::Refused };
        }
    });
    refresh_apps();
}

/// Looks at the open apps again: closed ones drop out (and Close Shield is offered), ones still closing are offered
/// Force close.
fn refresh_apps() {
    let now = open_apps();
    with_cover(|c| {
        let Some(apps) = c.apps.as_mut() else { return };
        let before = std::mem::take(apps);
        if before.iter().any(|o| o.state == AppState::Closing && !now.iter().any(|a| a.pid == o.pid)) {
            c.closed_app = true;
        }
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
    with_cover(|c| {
        c.yielded = true;
        // Still covering, but no longer above everything, so Task Manager can come up in front.
        for h in &c.windows {
            unsafe {
                let _ = SetWindowPos(*h, Some(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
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
        Action::CloseShield => lower("closed"),
        Action::ConfirmFalseAlarm => lower("false-alarm"),
        Action::ToggleApps => {
            let open = COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.apps.is_some()));
            let apps = if open { None } else { Some(open_apps()) };
            with_cover(|c| {
                c.apps = apps;
                c.focus = None;
            });
            repaint_all();
        }
        Action::FalseAlarm | Action::Cancel => {
            with_cover(|c| {
                c.confirming = action == Action::FalseAlarm;
                c.focus = None;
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

/// The sun mark, `size` pixels square, kept for the next paint at the same size.
fn sun(size: u32) -> HICON {
    ICON.with(|i| {
        let mut i = i.borrow_mut();
        match *i {
            Some((s, icon)) if s == size => icon,
            _ => {
                if let Some((_, old)) = i.take() {
                    unsafe {
                        let _ = DestroyIcon(old);
                    }
                }
                let icon = sun_icon(size, [0xE8, 0xA3, 0x3D]);
                *i = Some((size, icon));
                icon
            }
        }
    })
}

/// A shield outline in amber, `size` pixels square, at (x, y).
fn shield_mark(hdc: HDC, x: i32, y: i32, size: i32) {
    let p = |fx: f32, fy: f32| POINT { x: x + (fx * size as f32) as i32, y: y + (fy * size as f32) as i32 };
    let points = [p(0.5, 0.04), p(0.9, 0.18), p(0.86, 0.56), p(0.5, 0.96), p(0.14, 0.56), p(0.1, 0.18)];
    unsafe {
        let fill = CreateSolidBrush(AMBER);
        let pen = CreatePen(PS_SOLID, 1, AMBER);
        let (ob, op) = (SelectObject(hdc, fill.into()), SelectObject(hdc, pen.into()));
        let _ = Polygon(hdc, &points);
        SelectObject(hdc, ob);
        SelectObject(hdc, op);
        let _ = DeleteObject(fill.into());
        let _ = DeleteObject(pen.into());
    }
}

/// A row of buttons centred at `y`; returns their places.
#[allow(clippy::too_many_arguments)]
fn button_row(
    hdc: HDC,
    h: HWND,
    w: i32,
    y: i32,
    buttons: &[(&str, Action, bool)],
    focus: Option<usize>,
    first: usize,
    f: HFONT,
    s: f32,
    hits: &mut Vec<(HWND, RECT, Action)>,
) {
    let (bw, bh, gap) = ((210.0 * s) as i32, (44.0 * s) as i32, (14.0 * s) as i32);
    let n = buttons.len() as i32;
    let mut x = (w - (bw * n + gap * (n - 1))) / 2;
    for (i, (label, action, primary)) in buttons.iter().enumerate() {
        let r = RECT { left: x, top: y, right: x + bw, bottom: y + bh };
        button(hdc, r, label, *primary, focus == Some(first + i), f, s);
        hits.push((h, r, *action));
        x += bw + gap;
    }
}

/// The same panel on every monitor, centred: the sun and shield marks, what Sunshine is doing, the seconds counter,
/// and the choices.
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
    let w = client.right - client.left;
    let column = |y: i32, height: f32, width: f32| RECT {
        left: (w - px(width)) / 2,
        top: y,
        right: (w + px(width)) / 2,
        bottom: y + px(height),
    };
    let (focus, confirming, closed_app, up_at, apps) = COVER.with(|c| {
        let c = c.borrow();
        let c = c.as_ref();
        (
            c.and_then(|c| c.focus),
            c.is_some_and(|c| c.confirming),
            c.is_some_and(|c| c.closed_app),
            c.map_or(now_ms(), |c| c.up_at),
            c.and_then(|c| {
                c.apps.as_ref().map(|a| a.iter().map(|a| (a.name.clone(), a.state.clone())).collect::<Vec<_>>())
            }),
        )
    });
    let passed = PASSED.load(Ordering::Relaxed);
    let mut hits = Vec::new();
    let mut y = client.bottom / 5;

    // The marks: the sun and a shield, side by side.
    let mark = px(56.0);
    let x = (w - mark * 2 - px(16.0)) / 2;
    unsafe {
        let _ = DrawIconEx(hdc, x, y, sun(mark as u32), mark, mark, 0, None, DI_NORMAL);
    }
    shield_mark(hdc, x + mark + px(16.0), y, mark);
    y += mark + px(24.0);

    // The owner's words (Dec 17).
    text(
        hdc,
        "Sunshine is blocking the content on your screen",
        column(y, 44.0, 1000.0),
        title,
        INK,
        DT_CENTER | DT_SINGLELINE,
    );
    y += px(56.0);
    let secs = (now_ms() - up_at).max(0) / 1000;
    let line = if passed {
        format!("{secs}s · The content has passed. You can close this shield.")
    } else {
        format!("{secs}s waiting for explicit content to pass, then you can close this shield")
    };
    text(hdc, &line, column(y, 28.0, 760.0), body, MUTED, DT_CENTER | DT_SINGLELINE);
    y += px(52.0);

    if confirming {
        text(
            hdc,
            "Mark this as a false alarm and close the shield?",
            column(y, 28.0, 760.0),
            strong,
            INK,
            DT_CENTER | DT_SINGLELINE,
        );
        y += px(40.0);
        let buttons = [("Yes, a false alarm", Action::ConfirmFalseAlarm, true), ("Cancel", Action::Cancel, false)];
        button_row(hdc, h, w, y, &buttons, focus, 0, strong, s, &mut hits);
    } else {
        let mut buttons: Vec<(&str, Action, bool)> = Vec::new();
        if passed || closed_app {
            buttons.push(("Close Shield", Action::CloseShield, true));
        }
        buttons.push((if apps.is_some() { "Hide apps" } else { "Close an App" }, Action::ToggleApps, false));
        buttons.push(("False Alarm", Action::FalseAlarm, false));
        button_row(hdc, h, w, y, &buttons, focus, 0, strong, s, &mut hits);
        let mut n = buttons.len();
        y += px(60.0);
        if let Some(apps) = apps {
            if apps.is_empty() {
                text(hdc, "No other apps are open.", column(y, 24.0, 640.0), body, MUTED, DT_CENTER | DT_SINGLELINE);
                y += px(36.0);
            }
            for (i, (name, state)) in apps.iter().enumerate() {
                let row = column(y, 44.0, 600.0);
                unsafe {
                    let card = CreateSolidBrush(CARD);
                    FillRect(hdc, &row, card);
                    let _ = DeleteObject(card.into());
                }
                let name_r = RECT { left: row.left + px(16.0), right: row.right - px(260.0), ..row };
                text(hdc, name, name_r, strong, INK, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
                let right = RECT {
                    left: row.right - px(246.0),
                    top: row.top + px(6.0),
                    right: row.right - px(8.0),
                    bottom: row.bottom - px(6.0),
                };
                match state {
                    AppState::Open => {
                        button(hdc, right, "Close", false, focus == Some(n), small, s);
                        hits.push((h, right, Action::Close(i)));
                        n += 1;
                    }
                    AppState::Closing => {
                        text(hdc, "Closing…", right, small, MUTED, DT_CENTER | DT_VCENTER | DT_SINGLELINE)
                    }
                    AppState::Stuck => {
                        button(hdc, right, "Force close (unsaved work is lost)", false, focus == Some(n), small, s);
                        hits.push((h, right, Action::Force(i)));
                        n += 1;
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
            y += px(8.0);
            button_row(
                hdc,
                h,
                w,
                y,
                &[("Open Task Manager", Action::TaskManager, false)],
                focus,
                n,
                small,
                s,
                &mut hits,
            );
            y += px(52.0);
            text(
                hdc,
                "Task Manager also opens with Ctrl+Shift+Esc.",
                column(y, 22.0, 640.0),
                small,
                MUTED,
                DT_CENTER | DT_SINGLELINE,
            );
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
                with_cover(|c| c.focus = Some(c.focus.map_or(0, |f| (f + 1) % list.len())));
                repaint_all();
            } else if key == VK_RETURN.0 || key == VK_SPACE.0 {
                // Only a button chosen with Tab: a key meant for the game behind never closes the cover.
                if let Some(a) =
                    COVER.with(|c| c.borrow().as_ref().and_then(|c| c.focus)).and_then(|f| list.get(f).copied())
                {
                    act(a);
                }
            }
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == TICK_TIMER => {
            if !COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.yielded)) {
                on_top(h);
            }
            // The seconds counter, and Close Shield once the content has passed.
            unsafe {
                let _ = InvalidateRect(Some(h), None, false);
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
                let back =
                    COVER.with(|c| c.borrow_mut().as_mut().is_some_and(|c| std::mem::replace(&mut c.yielded, false)));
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
        // Alt+F4 doesn't close the cover: its buttons do.
        WM_CLOSE => LRESULT(0),
        _ => unsafe { DefWindowProcW(h, msg, wparam, lparam) },
    }
}
