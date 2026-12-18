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
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DwmGetWindowAttribute};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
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
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SetFocus, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent, VK_DOWN, VK_NEXT, VK_PRIOR, VK_RETURN, VK_SPACE, VK_TAB,
    VK_UP,
};
use windows::Win32::UI::Shell::{QUNS_RUNNING_D3D_FULL_SCREEN, SHQueryUserNotificationState, ShellExecuteW};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{BOOL, HSTRING, PCWSTR, w};
use windows_numerics::{Matrix3x2, Vector2};

use crate::core::model::OutgoingEvent;
use crate::core::shield::{Seg, mark, svg_path};
use crate::core::time::now_ms;

use super::agent::agent;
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
/// The list scrolls past `LIST_ROWS`; this many at most are listed (Task Manager has the rest).
const MAX_APPS: usize = 40;
/// The app list's most rows on screen at once (the owner, Dec 17: a fixed height that scrolls).
const LIST_ROWS: usize = 5;

/// Closing these would take down the taskbar or every Store app, or is Sunshine itself.
const KEEP: [&str; 5] = ["explorer", "applicationframehost", "sunshine", "textinputhost", "shellexperiencehost"];

/// Windows is in dark app mode (read on raise and when it changes).
static DARK_MODE: AtomicBool = AtomicBool::new(false);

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
    /// The button under the mouse, and on which monitor's window (the owner, Dec 18: buttons answer the mouse).
    hover: Option<(HWND, Action)>,
    /// Task Manager was opened: the cover stops forcing itself on top until it's clicked again.
    yielded: bool,
    up_at: i64,
    /// The first app row shown, and how many rows the last paint had room for.
    scroll: usize,
    shown: usize,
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
    read_mode();
    let muted = mute_all();
    remember_muted(&muted);
    // The open apps are always listed (the owner, Dec 17).
    let mut cover = Cover { muted, up_at: now_ms(), apps: Some(open_apps()), ..Default::default() };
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
    // Only a real cover starts `shieldWindowMinutes`: a test one closed a minute ago mustn't keep the next test (or
    // real content) from raising it.
    if !TEST.load(Ordering::Relaxed) {
        CLOSED_AT.store(now_ms(), Ordering::Relaxed);
    }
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
        c.scroll = c.scroll.min(apps.len().saturating_sub(c.shown.max(1)));
    });
    repaint_all();
}

/// Moves the app list by `rows` (negative: up), within its ends.
fn scroll_apps(rows: i32) {
    with_cover(|c| {
        let len = c.apps.as_ref().map_or(0, |a| a.len());
        let max = len.saturating_sub(c.shown.max(1)) as i32;
        c.scroll = (c.scroll as i32 + rows).clamp(0, max.max(0)) as usize;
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
//
// The landing page's look (Dec 17, the owner): a rounded card on the cream page (or the grey one in dark mode), the
// owner's Shield mark, amber pill buttons and outlined ones. Follows Windows' app mode, light or dark. Shapes are
// drawn antialiased with Direct2D into an offscreen bitmap; the text goes on top with GDI's ClearType.

/// One palette, 0xRRGGBB (the landing page's `--bg`, `--card`, `--ink`, `--muted`, `--line`, `--amber`, `--chip`).
struct Palette {
    bg: u32,
    card: u32,
    ink: u32,
    muted: u32,
    line: u32,
    amber: u32,
    chip: u32,
}

const LIGHT: Palette = Palette {
    bg: 0xFBF7F0,
    card: 0xFFFFFF,
    ink: 0x1C1A17,
    muted: 0x6E655A,
    line: 0xE9E0D2,
    amber: 0xE8A33D,
    chip: 0xF4ECDD,
};
const DARK: Palette = Palette {
    bg: 0x1F1F23,
    card: 0x2C2C31,
    ink: 0xECE8E2,
    muted: 0xA9A49E,
    line: 0x3B3B41,
    amber: 0xF0B457,
    chip: 0x38383E,
};
/// Text on amber, in both modes.
const ON_AMBER: u32 = 0x1C1A17;

fn palette() -> &'static Palette {
    if DARK_MODE.load(Ordering::Relaxed) { &DARK } else { &LIGHT }
}

/// Reads Windows' app mode again (on raise, and when the user changes it).
fn read_mode() {
    DARK_MODE.store(system::apps_dark(), Ordering::Relaxed);
}

fn gdi(rgb: u32) -> COLORREF {
    COLORREF(((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF))
}

fn d2d(rgb: u32, a: f32) -> D2D1_COLOR_F {
    let c = |shift: u32| ((rgb >> shift) & 0xFF) as f32 / 255.0;
    D2D1_COLOR_F { r: c(16), g: c(8), b: c(0), a }
}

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

fn text(hdc: HDC, s: &str, r: RECT, f: HFONT, color: u32, format: DRAW_TEXT_FORMAT) {
    let mut wide: Vec<u16> = s.encode_utf16().collect();
    let mut r = r;
    unsafe {
        let old = SelectObject(hdc, f.into());
        SetTextColor(hdc, gdi(color));
        SetBkMode(hdc, TRANSPARENT);
        DrawTextW(hdc, &mut wide, &mut r, format);
        SelectObject(hdc, old);
    }
}

/// The size `s` takes in font `f`: wrapped to `width` when `wrap`.
fn measure(hdc: HDC, s: &str, f: HFONT, width: i32, wrap: bool) -> (i32, i32) {
    let mut wide: Vec<u16> = s.encode_utf16().collect();
    let mut r = RECT { left: 0, top: 0, right: width, bottom: 0 };
    let format = DT_CALCRECT | DT_CENTER | if wrap { DT_WORDBREAK } else { DT_SINGLELINE };
    unsafe {
        let old = SelectObject(hdc, f.into());
        DrawTextW(hdc, &mut wide, &mut r, format);
        SelectObject(hdc, old);
    }
    (r.right - r.left, r.bottom - r.top)
}

/// What a paint lays out: shapes for Direct2D first, then the text over them.
enum Shape {
    /// A rounded box: fill (with alpha), border colour and width (0 = none).
    Round { r: RECT, radius: f32, fill: Option<(u32, f32)>, border: Option<(u32, f32, f32)> },
    /// The Shield mark in this square.
    Mark(RECT),
}

struct Text {
    s: String,
    r: RECT,
    font: usize,
    color: u32,
    format: DRAW_TEXT_FORMAT,
}

struct Frame {
    shapes: Vec<Shape>,
    texts: Vec<Text>,
}

impl Frame {
    fn text(&mut self, s: impl Into<String>, r: RECT, font: usize, color: u32, format: DRAW_TEXT_FORMAT) {
        self.texts.push(Text { s: s.into(), r, font, color, format });
    }

    /// A pill button: amber when `primary`, else outlined; a ring when it has the keyboard focus, and a shade under the
    /// mouse.
    #[allow(clippy::too_many_arguments)]
    fn pill(&mut self, r: RECT, label: &str, primary: bool, focused: bool, hovered: bool, font: usize, s: f32) {
        let p = palette();
        let radius = (r.bottom - r.top) as f32 / 2.0;
        if focused {
            let o = (4.0 * s) as i32;
            let ring = RECT { left: r.left - o, top: r.top - o, right: r.right + o, bottom: r.bottom + o };
            self.shapes.push(Shape::Round {
                r: ring,
                radius: radius + o as f32,
                fill: None,
                border: Some((p.amber, 1.0, 2.0 * s)),
            });
        }
        if primary {
            self.shapes.push(Shape::Round { r, radius, fill: Some((p.amber, 1.0)), border: None });
            if hovered {
                // The ink over the amber: a deeper amber in light mode, a brighter one in dark.
                self.shapes.push(Shape::Round { r, radius, fill: Some((p.ink, 0.12)), border: None });
            }
        } else {
            self.shapes.push(Shape::Round {
                r,
                radius,
                fill: Some((if hovered { p.chip } else { p.card }, 1.0)),
                border: Some((p.ink, if hovered { 0.45 } else { 0.22 }, 1.0 * s)),
            });
        }
        let color = if primary { ON_AMBER } else { p.ink };
        self.text(label, r, font, color, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    }
}

/// Direct2D's factory and a render target bound to the paint's bitmap, made once on the cover's thread.
struct Painter {
    _factory: ID2D1Factory,
    target: ID2D1DCRenderTarget,
    /// The mark's three outlines, in its own units.
    mark: Option<[ID2D1PathGeometry; 3]>,
}

thread_local! {
    static PAINTER: RefCell<Option<Painter>> = const { RefCell::new(None) };
}

fn painter() -> Option<Painter> {
    let factory: ID2D1Factory = unsafe { D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None) }.ok()?;
    let props = D2D1_RENDER_TARGET_PROPERTIES {
        r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
        pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE },
        // In pixels: the layout is already scaled for the monitor's DPI.
        dpiX: 96.0,
        dpiY: 96.0,
        usage: D2D1_RENDER_TARGET_USAGE_NONE,
        minLevel: D2D1_FEATURE_LEVEL_DEFAULT,
    };
    let target = unsafe { factory.CreateDCRenderTarget(&props) }.ok()?;
    let mark = [mark::OUTER, mark::OUTLINE, mark::INNER].map(|d| geometry(&factory, d));
    let mark = match mark {
        [Some(a), Some(b), Some(c)] => Some([a, b, c]),
        _ => None,
    };
    Some(Painter { _factory: factory, target, mark })
}

fn geometry(factory: &ID2D1Factory, d: &str) -> Option<ID2D1PathGeometry> {
    let pt = |x: f32, y: f32| Vector2 { X: x, Y: y };
    unsafe {
        let g = factory.CreatePathGeometry().ok()?;
        let sink = g.Open().ok()?;
        let mut open = false;
        for seg in svg_path(d) {
            match seg {
                Seg::Move(x, y) => {
                    if open {
                        sink.EndFigure(D2D1_FIGURE_END_OPEN);
                    }
                    sink.BeginFigure(pt(x, y), D2D1_FIGURE_BEGIN_FILLED);
                    open = true;
                }
                Seg::Line(x, y) => sink.AddLine(pt(x, y)),
                Seg::Cubic(c) => sink.AddBezier(&D2D1_BEZIER_SEGMENT {
                    point1: pt(c[0], c[1]),
                    point2: pt(c[2], c[3]),
                    point3: pt(c[4], c[5]),
                }),
                Seg::Close => {
                    sink.EndFigure(D2D1_FIGURE_END_CLOSED);
                    open = false;
                }
            }
        }
        if open {
            sink.EndFigure(D2D1_FIGURE_END_OPEN);
        }
        sink.Close().ok()?;
        Some(g)
    }
}

/// `k` units to a pixel, from the mark's origin to (x, y), then turned `deg` about the mark's centre.
fn mark_transform(k: f32, x: f32, y: f32, deg: f32) -> Matrix3x2 {
    let (sin, cos) = deg.to_radians().sin_cos();
    let c = mark::UNITS / 2.0;
    Matrix3x2 {
        M11: k * cos,
        M12: k * sin,
        M21: -k * sin,
        M22: k * cos,
        M31: k * (c - c * cos + c * sin) + x,
        M32: k * (c - c * sin - c * cos) + y,
    }
}

fn rect_f(r: &RECT) -> D2D_RECT_F {
    D2D_RECT_F { left: r.left as f32, top: r.top as f32, right: r.right as f32, bottom: r.bottom as f32 }
}

/// Draws the shapes into `hdc` (all of `size`); false when Direct2D isn't there, for the GDI fallback.
fn draw_shapes(hdc: HDC, size: RECT, bg: u32, shapes: &[Shape]) -> bool {
    PAINTER.with(|cell| {
        let mut cell = cell.borrow_mut();
        if cell.is_none() {
            *cell = painter();
            if cell.is_none() {
                log::line("shield-d2d-unavailable");
                return false;
            }
        }
        let p = cell.as_ref().unwrap();
        let ok = unsafe { draw_with(p, hdc, size, bg, shapes) };
        if !ok {
            // The device was lost (a driver reset): start again on the next paint.
            *cell = None;
        }
        ok
    })
}

unsafe fn draw_with(p: &Painter, hdc: HDC, size: RECT, bg: u32, shapes: &[Shape]) -> bool {
    let t = &p.target;
    unsafe {
        if t.BindDC(hdc, &size).is_err() {
            return false;
        }
        t.BeginDraw();
        t.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
        t.Clear(Some(&d2d(bg, 1.0)));
        let identity = Matrix3x2 { M11: 1.0, M12: 0.0, M21: 0.0, M22: 1.0, M31: 0.0, M32: 0.0 };
        let brush = |rgb: u32, a: f32| t.CreateSolidColorBrush(&d2d(rgb, a), None).ok();
        for shape in shapes {
            match shape {
                Shape::Round { r, radius, fill, border } => {
                    let rr = D2D1_ROUNDED_RECT { rect: rect_f(r), radiusX: *radius, radiusY: *radius };
                    if let Some(b) = fill.and_then(|(c, a)| brush(c, a)) {
                        t.FillRoundedRectangle(&rr, &b);
                    }
                    if let Some((c, a, width)) = border
                        && let Some(b) = brush(*c, *a)
                    {
                        // Inset by half the stroke so the border sits inside the box.
                        let h = width / 2.0;
                        let inner = D2D1_ROUNDED_RECT {
                            rect: D2D_RECT_F {
                                left: rr.rect.left + h,
                                top: rr.rect.top + h,
                                right: rr.rect.right - h,
                                bottom: rr.rect.bottom - h,
                            },
                            radiusX: (radius - h).max(0.0),
                            radiusY: (radius - h).max(0.0),
                        };
                        t.DrawRoundedRectangle(&inner, &b, *width, None);
                    }
                }
                Shape::Mark(r) => {
                    let Some([outer, outline, inner]) = &p.mark else { continue };
                    let (l, top, rr, bottom) = mark::BOUNDS;
                    // The shield's own box fills the square's height, centred across.
                    let side = (r.bottom - r.top) as f32;
                    let k = side / (bottom - top);
                    let x = r.left as f32 + ((r.right - r.left) as f32 - (rr - l) * k) / 2.0 - l * k;
                    let y = r.top as f32 - top * k;
                    let half = |left: bool| {
                        let mid = x + mark::UNITS / 2.0 * k;
                        if left {
                            D2D_RECT_F {
                                left: x + l * k - 2.0,
                                top: r.top as f32 - 2.0,
                                right: mid,
                                bottom: r.bottom as f32 + 2.0,
                            }
                        } else {
                            D2D_RECT_F {
                                left: mid,
                                top: r.top as f32 - 2.0,
                                right: x + rr * k + 2.0,
                                bottom: r.bottom as f32 + 2.0,
                            }
                        }
                    };
                    for left in [true, false] {
                        let pick = |c: (u32, u32)| if left { c.0 } else { c.1 };
                        t.PushAxisAlignedClip(&half(left), D2D1_ANTIALIAS_MODE_ALIASED);
                        t.SetTransform(&mark_transform(k, x, y, 0.0));
                        if let Some(b) = brush(pick(mark::OUTER_FILL), 1.0) {
                            t.FillGeometry(outer, &b, None);
                        }
                        if let Some(b) = brush(pick(mark::OUTLINE_STROKE), 1.0) {
                            t.DrawGeometry(outline, &b, mark::OUTLINE_WIDTH, None);
                        }
                        if let Some(b) = brush(pick(mark::INNER_FILL), 1.0) {
                            t.FillGeometry(inner, &b, None);
                        }
                        t.SetTransform(&identity);
                        t.PopAxisAlignedClip();
                    }
                    if let Some(b) = brush(mark::SUN, 1.0) {
                        let (x0, y0, x1, y1) = mark::RAY;
                        let ray = D2D1_ROUNDED_RECT {
                            rect: D2D_RECT_F { left: x0, top: y0, right: x1, bottom: y1 },
                            radiusX: (x1 - x0) / 2.0,
                            radiusY: (x1 - x0) / 2.0,
                        };
                        for i in 0..mark::RAYS {
                            t.SetTransform(&mark_transform(k, x, y, 360.0 / mark::RAYS as f32 * i as f32));
                            t.FillRoundedRectangle(&ray, &b);
                        }
                        t.SetTransform(&mark_transform(k, x, y, 0.0));
                        let c = mark::UNITS / 2.0;
                        t.FillEllipse(
                            &D2D1_ELLIPSE {
                                point: Vector2 { X: c, Y: c },
                                radiusX: mark::SUN_RADIUS,
                                radiusY: mark::SUN_RADIUS,
                            },
                            &b,
                        );
                        t.SetTransform(&identity);
                    }
                }
            }
        }
        t.EndDraw(None, None).is_ok()
    }
}

/// Without Direct2D: square-cornered GDI boxes, so the buttons still show.
fn draw_shapes_gdi(hdc: HDC, size: RECT, bg: u32, shapes: &[Shape]) {
    unsafe {
        let b = CreateSolidBrush(gdi(bg));
        FillRect(hdc, &size, b);
        let _ = DeleteObject(b.into());
        for shape in shapes {
            if let Shape::Round { r, fill, border, radius } = shape {
                let fill = CreateSolidBrush(gdi(fill.map_or(bg, |f| f.0)));
                let pen = CreatePen(PS_SOLID, border.map_or(0, |b| b.2 as i32), gdi(border.map_or(bg, |b| b.0)));
                let (ob, op) = (SelectObject(hdc, fill.into()), SelectObject(hdc, pen.into()));
                let d = (*radius * 2.0) as i32;
                let _ = RoundRect(hdc, r.left, r.top, r.right, r.bottom, d, d);
                SelectObject(hdc, ob);
                SelectObject(hdc, op);
                let _ = DeleteObject(fill.into());
                let _ = DeleteObject(pen.into());
            }
        }
    }
}

/// The same card on every monitor, centred: the Shield mark, what Sunshine is doing, the seconds counter, and the
/// choices.
fn paint(h: HWND) {
    let mut ps = PAINTSTRUCT::default();
    let hdc = unsafe { BeginPaint(h, &mut ps) };
    let mut client = RECT::default();
    unsafe {
        let _ = GetClientRect(h, &mut client);
    }
    let (w, height) = (client.right - client.left, client.bottom - client.top);
    // Offscreen, so the counter's repaint each second doesn't flicker.
    let mem = unsafe { CreateCompatibleDC(Some(hdc)) };
    let bitmap = unsafe { CreateCompatibleBitmap(hdc, w.max(1), height.max(1)) };
    let old_bitmap = unsafe { SelectObject(mem, bitmap.into()) };

    let s = unsafe { GetDpiForWindow(h) }.max(96) as f32 / 96.0;
    let px = |v: f32| (v * s) as i32;
    // Title, body, label (buttons, app names), small.
    let fonts = [font(px(28.0), 600), font(px(16.0), 400), font(px(16.0), 600), font(px(14.0), 400)];
    let (title, body, label, small) = (0, 1, 2, 3);
    let p = palette();

    let (focus, hover, confirming, closed_app, up_at, apps, scroll) = COVER.with(|c| {
        let c = c.borrow();
        let c = c.as_ref();
        (
            c.and_then(|c| c.focus),
            c.and_then(|c| c.hover).filter(|(w, _)| *w == h).map(|(_, a)| a),
            c.is_some_and(|c| c.confirming),
            c.is_some_and(|c| c.closed_app),
            c.map_or(now_ms(), |c| c.up_at),
            c.and_then(|c| c.apps.as_ref())
                .map(|a| a.iter().map(|a| (a.name.clone(), a.state.clone())).collect::<Vec<_>>())
                .unwrap_or_default(),
            c.map_or(0, |c| c.scroll),
        )
    });
    let passed = PASSED.load(Ordering::Relaxed);

    // One size whatever is open (the owner, Dec 17): wide enough for the app list, and tall enough for it below.
    let card_w = px(680.0).min(w - px(48.0));
    let pad = px(44.0);
    let inner = card_w - pad * 2;
    let card_x = (w - card_w) / 2;
    let left = card_x + pad;
    let mut f = Frame { shapes: Vec::new(), texts: Vec::new() };
    let mut hits = Vec::new();
    // Laid out from y = 0 inside the card, then moved down to centre the card.
    let mut y = pad;

    let mark = px(132.0);
    f.shapes.push(Shape::Mark(RECT {
        left: card_x + (card_w - mark) / 2,
        top: y,
        right: card_x + (card_w + mark) / 2,
        bottom: y + mark,
    }));
    y += mark + px(28.0);

    // The owner's words (Dec 17), the last three on the second line (Dec 18).
    let heading = "Sunshine is blocking the content\non your screen";
    let (_, th) = measure(mem, heading, fonts[title], inner, true);
    f.text(heading, RECT { left, top: y, right: left + inner, bottom: y + th }, title, p.ink, DT_CENTER | DT_WORDBREAK);
    y += th + px(12.0);

    let secs = (now_ms() - up_at).max(0) / 1000;
    let line = if passed {
        format!("{secs}s · The content has passed. You can close this shield.")
    } else {
        format!("{secs}s waiting for explicit content to pass, then you can close this shield")
    };
    let (_, lh) = measure(mem, &line, fonts[body], inner, true);
    // While False Alarm asks to confirm, its question stands where the counter was, so nothing moves.
    if confirming {
        let ask = "Mark this as a false alarm and close the shield?";
        f.text(ask, RECT { left, top: y, right: left + inner, bottom: y + lh }, label, p.ink, DT_CENTER | DT_WORDBREAK);
    } else {
        f.text(
            line,
            RECT { left, top: y, right: left + inner, bottom: y + lh },
            body,
            p.muted,
            DT_CENTER | DT_WORDBREAK,
        );
    }
    y += lh + px(32.0);
    // The card is one size (the owner, Dec 17): the buttons, then the app list, always there, at most LIST_ROWS rows
    // tall (fewer on a short screen), scrolling past that, then Task Manager.
    let list_top_gap = px(24.0) + px(20.0);
    let tail = px(8.0) + px(46.0) + px(12.0) + px(22.0);
    let fixed = y + px(46.0) + list_top_gap + tail + pad;
    let shown = (2..=LIST_ROWS).rev().find(|&r| fixed + px(60.0) * r as i32 <= height - px(48.0)).unwrap_or(2);
    with_cover(|c| c.shown = shown);
    let card_h_fixed = fixed + px(60.0) * shown as i32;

    // A centred row of pills sized to their labels.
    let row = |f: &mut Frame,
               hits: &mut Vec<(HWND, RECT, Action)>,
               y: i32,
               buttons: &[(&str, Action, bool)],
               first: usize| {
        let (bh, gap, side) = (px(46.0), px(12.0), px(26.0));
        let widths: Vec<i32> =
            buttons.iter().map(|b| measure(mem, b.0, fonts[label], 2000, false).0 + side * 2).collect();
        let total = widths.iter().sum::<i32>() + gap * (buttons.len() as i32 - 1);
        let mut x = card_x + (card_w - total) / 2;
        for (i, ((name, action, primary), bw)) in buttons.iter().zip(&widths).enumerate() {
            let r = RECT { left: x, top: y, right: x + bw, bottom: y + bh };
            f.pill(r, name, *primary, focus == Some(first + i), hover == Some(*action), label, s);
            hits.push((h, r, *action));
            x += bw + gap;
        }
        bh
    };

    let mut n;
    if confirming {
        let buttons = [("Yes, a false alarm", Action::ConfirmFalseAlarm, true), ("Cancel", Action::Cancel, false)];
        y += row(&mut f, &mut hits, y, &buttons, 0);
        n = buttons.len();
    } else {
        let mut buttons: Vec<(&str, Action, bool)> = Vec::new();
        if passed || closed_app {
            buttons.push(("Close Shield", Action::CloseShield, true));
        }
        buttons.push(("False Alarm", Action::FalseAlarm, false));
        y += row(&mut f, &mut hits, y, &buttons, 0);
        n = buttons.len();
    }

    y += px(24.0);
    f.shapes.push(Shape::Round {
        r: RECT { left, top: y, right: left + inner, bottom: y + px(1.0).max(1) },
        radius: 0.0,
        fill: Some((p.line, 1.0)),
        border: None,
    });
    y += px(20.0);
    let list_top = y;
    if apps.is_empty() {
        f.text(
            "No other apps are open.",
            RECT { left, top: y, right: left + inner, bottom: y + px(24.0) },
            body,
            p.muted,
            DT_CENTER | DT_SINGLELINE,
        );
    }
    let overflow = apps.len() > shown;
    let scroll = scroll.min(apps.len().saturating_sub(shown));
    // Room for the scroll bar on the right when the list is longer than its box.
    let rows_right = left + inner - if overflow { px(16.0) } else { 0 };
    for (i, (name, state)) in apps.iter().enumerate().skip(scroll).take(shown) {
        let r = RECT { left, top: y, right: rows_right, bottom: y + px(52.0) };
        f.shapes.push(Shape::Round { r, radius: px(16.0) as f32, fill: Some((p.chip, 1.0)), border: None });
        let action_w = px(if matches!(state, AppState::Stuck | AppState::Refused) { 300.0 } else { 120.0 });
        let name_r = RECT { left: r.left + px(18.0), right: r.right - action_w - px(24.0), ..r };
        f.text(name.clone(), name_r, label, p.ink, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
        let right = RECT {
            left: r.right - px(8.0) - action_w,
            top: r.top + px(8.0),
            right: r.right - px(8.0),
            bottom: r.bottom - px(8.0),
        };
        match state {
            AppState::Open => {
                f.pill(right, "Close", false, focus == Some(n), hover == Some(Action::Close(i)), small, s);
                hits.push((h, right, Action::Close(i)));
                n += 1;
            }
            // Where the Close button was (the owner, Dec 18).
            AppState::Closing => f.text("Closing…", right, small, p.muted, DT_CENTER | DT_VCENTER | DT_SINGLELINE),
            AppState::Stuck => {
                let hovered = hover == Some(Action::Force(i));
                f.pill(right, "Force close (unsaved work is lost)", false, focus == Some(n), hovered, small, s);
                hits.push((h, right, Action::Force(i)));
                n += 1;
            }
            AppState::Refused => {
                let wide = RECT { left: r.right - px(300.0), right: r.right - px(18.0), ..r };
                f.text("Use Task Manager to close it", wide, small, p.muted, DT_RIGHT | DT_VCENTER | DT_SINGLELINE)
            }
        }
        y += px(60.0);
    }
    let list_bottom = list_top + px(60.0) * shown as i32 - px(8.0);
    if overflow {
        // A thin track and thumb: where the shown rows sit in the whole list.
        let track = RECT { left: left + inner - px(6.0), top: list_top, right: left + inner, bottom: list_bottom };
        f.shapes.push(Shape::Round { r: track, radius: px(3.0) as f32, fill: Some((p.chip, 1.0)), border: None });
        let span = (list_bottom - list_top) as f32;
        let (t0, t1) = (scroll as f32 / apps.len() as f32, (scroll + shown) as f32 / apps.len() as f32);
        let thumb = RECT { top: list_top + (span * t0) as i32, bottom: list_top + (span * t1) as i32, ..track };
        f.shapes.push(Shape::Round { r: thumb, radius: px(3.0) as f32, fill: Some((p.muted, 0.6)), border: None });
    }
    y = list_top + px(60.0) * shown as i32 + px(8.0);
    y += row(&mut f, &mut hits, y, &[("Open Task Manager", Action::TaskManager, false)], n);
    y += px(12.0);
    f.text(
        "Task Manager also opens with Ctrl+Shift+Esc.",
        RECT { left, top: y, right: left + inner, bottom: y + px(22.0) },
        small,
        p.muted,
        DT_CENTER | DT_SINGLELINE,
    );
    y += px(22.0);
    let card_h = card_h_fixed.max(y + pad);

    // Centre the card: the same margin above and below (the owner, Dec 18).
    let dy = ((height - card_h) / 2).max(px(24.0));
    let shift = |r: &mut RECT| {
        r.top += dy;
        r.bottom += dy;
    };
    for shape in &mut f.shapes {
        match shape {
            Shape::Round { r, .. } | Shape::Mark(r) => shift(r),
        }
    }
    f.texts.iter_mut().for_each(|t| shift(&mut t.r));
    for (_, r, _) in &mut hits {
        shift(r);
    }
    let card = RECT { left: card_x, top: dy, right: card_x + card_w, bottom: dy + card_h };
    let radius = px(24.0) as f32;
    let mut shapes = Vec::with_capacity(f.shapes.len() + 4);
    // A soft shadow under the card in light mode, as the landing page's cards have.
    if !DARK_MODE.load(Ordering::Relaxed) {
        for (i, a) in [0.035_f32, 0.025, 0.015].iter().enumerate() {
            let o = px(4.0 + 6.0 * i as f32);
            let r = RECT {
                left: card.left - o / 2,
                top: card.top + o / 2,
                right: card.right + o / 2,
                bottom: card.bottom + o,
            };
            shapes.push(Shape::Round { r, radius: radius + o as f32 / 2.0, fill: Some((0x000000, *a)), border: None });
        }
    }
    shapes.push(Shape::Round { r: card, radius, fill: Some((p.card, 1.0)), border: Some((p.line, 1.0, 1.0 * s)) });
    shapes.append(&mut f.shapes);

    if !draw_shapes(mem, client, p.bg, &shapes) {
        draw_shapes_gdi(mem, client, p.bg, &shapes);
    }
    for t in &f.texts {
        text(mem, &t.s, t.r, fonts[t.font], t.color, t.format);
    }
    unsafe {
        let _ = BitBlt(hdc, 0, 0, w, height, Some(mem), 0, 0, SRCCOPY);
        SelectObject(mem, old_bitmap);
        let _ = DeleteObject(bitmap.into());
        let _ = DeleteDC(mem);
        for f in fonts {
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

/// `TrackMouseEvent`'s message (in windows-rs it sits under the common controls, a feature this crate doesn't use).
const WM_MOUSELEAVE: u32 = 0x02A3;

/// The button at the mouse position in `lparam`, on window `h`.
fn hit(h: HWND, lparam: LPARAM) -> Option<Action> {
    let (x, y) = ((lparam.0 & 0xffff) as i16 as i32, ((lparam.0 >> 16) & 0xffff) as i16 as i32);
    HITS.with(|all| {
        all.borrow()
            .iter()
            .find(|(w, r, _)| *w == h && x >= r.left && x < r.right && y >= r.top && y < r.bottom)
            .map(|(_, _, a)| *a)
    })
}

/// A new button under the mouse: repaint only when it changed.
fn set_hover(hover: Option<(HWND, Action)>) {
    let changed =
        COVER.with(|c| c.borrow_mut().as_mut().is_some_and(|c| std::mem::replace(&mut c.hover, hover) != hover));
    if changed {
        repaint_all();
    }
}

extern "system" fn wndproc(h: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match msg {
        WM_PAINT => {
            paint(h);
            LRESULT(0)
        }
        WM_ERASEBKGND => LRESULT(1),
        WM_LBUTTONUP => {
            if let Some(a) = hit(h, lparam) {
                act(a);
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            // Told when the mouse leaves the window, so a shaded button doesn't stay shaded.
            let mut track = TRACKMOUSEEVENT {
                cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                dwFlags: TME_LEAVE,
                hwndTrack: h,
                dwHoverTime: 0,
            };
            unsafe {
                let _ = TrackMouseEvent(&mut track);
            }
            set_hover(hit(h, lparam).map(|a| (h, a)));
            LRESULT(0)
        }
        WM_MOUSELEAVE => {
            if COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.hover.is_some_and(|(w, _)| w == h))) {
                set_hover(None);
            }
            LRESULT(0)
        }
        WM_SETCURSOR if (lparam.0 & 0xffff) as u32 == HTCLIENT => {
            // The hand over a button, the arrow elsewhere.
            let over = COVER.with(|c| c.borrow().as_ref().is_some_and(|c| c.hover.is_some_and(|(w, _)| w == h)));
            unsafe {
                let _ = SetCursor(LoadCursorW(None, if over { IDC_HAND } else { IDC_ARROW }).ok());
            }
            LRESULT(1)
        }
        WM_KEYDOWN => {
            let key = wparam.0 as u16;
            let list = actions();
            if key == VK_DOWN.0 || key == VK_UP.0 || key == VK_NEXT.0 || key == VK_PRIOR.0 {
                let page = LIST_ROWS as i32;
                scroll_apps(match key {
                    k if k == VK_DOWN.0 => 1,
                    k if k == VK_UP.0 => -1,
                    k if k == VK_NEXT.0 => page,
                    _ => -page,
                });
            } else if key == VK_TAB.0 && !list.is_empty() {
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
            // The app list again every 5 s (from the first window only), unless an app is closing: its 3 s check
            // turns it into Force close.
            let refresh = COVER.with(|c| {
                c.borrow().as_ref().is_some_and(|c| {
                    c.windows.first() == Some(&h)
                        && (now_ms() - c.up_at) / 1000 % 5 == 4
                        && !c.apps.as_ref().is_some_and(|a| a.iter().any(|a| a.state == AppState::Closing))
                })
            });
            if refresh {
                refresh_apps();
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
        WM_MOUSEWHEEL => {
            let delta = ((wparam.0 >> 16) & 0xffff) as i16 as i32;
            scroll_apps(-delta.signum());
            LRESULT(0)
        }
        // Light or dark app mode changed: follow it.
        WM_SETTINGCHANGE => {
            read_mode();
            repaint_all();
            unsafe { DefWindowProcW(h, msg, wparam, lparam) }
        }
        // Alt+F4 doesn't close the cover: its buttons do.
        WM_CLOSE => LRESULT(0),
        _ => unsafe { DefWindowProcW(h, msg, wparam, lparam) },
    }
}
