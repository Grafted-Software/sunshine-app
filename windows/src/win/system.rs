//! Small Win32 helpers: paths, process QoS, registry, identity, foreground window, power.

use std::path::PathBuf;

use crate::core::screen::Foreground;

use super::scan::bounds;

use windows::Win32::Foundation::{CloseHandle, FILETIME, HANDLE, HLOCAL, HWND, LocalFree, RECT};
use windows::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS, DwmGetWindowAttribute};
use windows::Win32::Security::Authorization::ConvertSidToStringSidW;
use windows::Win32::Security::{GetTokenInformation, TOKEN_QUERY, TOKEN_USER, TokenUser};
use windows::Win32::System::Com::{COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE, CoInitializeEx};
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::System::ProcessStatus::{
    GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX,
};
use windows::Win32::System::Registry::*;
use windows::Win32::System::RemoteDesktop::ProcessIdToSessionId;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{HSTRING, PCWSTR, PWSTR, w};

fn local_app_data() -> PathBuf {
    std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir)
}

/// `%LOCALAPPDATA%\Sunshine`, created on first use. Up to 0.1.0-beta.15 it was `%LOCALAPPDATA%\Soulair`; until the
/// agent has moved that folder (`migrate_data_dir`), the old one is still used, so nothing is split across the two.
pub fn data_dir() -> PathBuf {
    let base = local_app_data();
    let dir = base.join("Sunshine");
    if !dir.exists() {
        let old = base.join("Soulair");
        if old.exists() {
            return old;
        }
    }
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// Moves the pre-0.1.0-beta.16 data folder (`%LOCALAPPDATA%\Soulair`: sign-in token, state, queue, downloaded models,
/// WebView2 profile) to `%LOCALAPPDATA%\Sunshine`, and its log to `sunshine.log`. Run by the agent once it holds the
/// agent mutex, before it reads anything. A rename moves it all at once; if anything in it is still open (a settings
/// window from the old version), the rename fails, the old folder keeps being used, and the next start tries again.
pub fn migrate_data_dir() {
    let base = local_app_data();
    let (old, new) = (base.join("Soulair"), base.join("Sunshine"));
    if !old.exists() || new.exists() {
        return;
    }
    if std::fs::rename(&old, &new).is_ok() {
        for (from, to) in [("soulair.log", "sunshine.log"), ("soulair.log.1", "sunshine.log.1")] {
            let _ = std::fs::rename(new.join(from), new.join(to));
        }
        super::log::line("data folder moved from Soulair to Sunshine");
    }
}

pub fn exe_path() -> String {
    std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default()
}

pub fn session_id() -> u32 {
    let mut id = 0;
    unsafe {
        let _ = ProcessIdToSessionId(GetCurrentProcessId(), &mut id);
    }
    id
}

/// The agent runs as a background utility: EcoQoS (Windows 11 schedules it on efficiency cores at low clocks; Windows
/// 10 1709+ treats it as throttleable), below-normal CPU priority, and low memory priority so its pages are the first
/// trimmed under pressure.
pub fn set_background_qos() {
    unsafe {
        let process = GetCurrentProcess();
        let throttle = PROCESS_POWER_THROTTLING_STATE {
            Version: PROCESS_POWER_THROTTLING_CURRENT_VERSION,
            ControlMask: PROCESS_POWER_THROTTLING_EXECUTION_SPEED | PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION,
            StateMask: PROCESS_POWER_THROTTLING_EXECUTION_SPEED | PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION,
        };
        let _ = SetProcessInformation(
            process,
            ProcessPowerThrottling,
            &throttle as *const _ as *const core::ffi::c_void,
            size_of::<PROCESS_POWER_THROTTLING_STATE>() as u32,
        );
        let memory = MEMORY_PRIORITY_INFORMATION { MemoryPriority: MEMORY_PRIORITY_LOW };
        let _ = SetProcessInformation(
            process,
            ProcessMemoryPriority,
            &memory as *const _ as *const core::ffi::c_void,
            size_of::<MEMORY_PRIORITY_INFORMATION>() as u32,
        );
        let _ = SetPriorityClass(process, BELOW_NORMAL_PRIORITY_CLASS);
    }
}

/// The settings window is interactive, so it undoes what it inherited from the agent.
pub fn set_foreground_qos() {
    unsafe {
        let _ = SetPriorityClass(GetCurrentProcess(), NORMAL_PRIORITY_CLASS);
    }
}

/// Gives pages back to the system while monitoring is paused (locked, display off).
pub fn trim_working_set() {
    unsafe {
        let _ = SetProcessWorkingSetSize(GetCurrentProcess(), usize::MAX, usize::MAX);
    }
}

/// (working set, private bytes) in MB, for Diagnostics.
pub fn memory_mb() -> (f64, f64) {
    let mut c = PROCESS_MEMORY_COUNTERS_EX { cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32, ..Default::default() };
    unsafe {
        let _ = GetProcessMemoryInfo(GetCurrentProcess(), &mut c as *mut _ as *mut PROCESS_MEMORY_COUNTERS, c.cb);
    }
    (c.WorkingSetSize as f64 / 1_048_576.0, c.PrivateUsage as f64 / 1_048_576.0)
}

fn set_hkcu(subkey: &str, name: Option<&str>, value: &str) -> bool {
    let data: Vec<u16> = value.encode_utf16().chain([0]).collect();
    let name = name.map(HSTRING::from);
    unsafe {
        RegSetKeyValueW(
            HKEY_CURRENT_USER,
            &HSTRING::from(subkey),
            name.as_ref().map_or(PCWSTR::null(), |n| PCWSTR(n.as_ptr())),
            REG_SZ.0,
            Some(data.as_ptr() as *const core::ffi::c_void),
            (data.len() * 2) as u32,
        )
        .is_ok()
    }
}

fn get_reg_string(root: HKEY, subkey: &str, name: &str) -> Option<String> {
    let mut buf = [0u16; 256];
    let mut size = (buf.len() * 2) as u32;
    unsafe {
        RegGetValueW(
            root,
            &HSTRING::from(subkey),
            &HSTRING::from(name),
            RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
            None,
            Some(buf.as_mut_ptr() as *mut core::ffi::c_void),
            Some(&mut size),
        )
        .ok()
        .ok()?;
    }
    let len = (size as usize / 2).saturating_sub(1);
    Some(String::from_utf16_lossy(&buf[..len]))
}

fn get_reg_dword(root: HKEY, subkey: &str, name: &str) -> Option<u32> {
    let mut v = 0u32;
    let mut size = 4u32;
    unsafe {
        RegGetValueW(
            root,
            &HSTRING::from(subkey),
            &HSTRING::from(name),
            RRF_RT_REG_DWORD,
            None,
            Some(&mut v as *mut u32 as *mut core::ffi::c_void),
            Some(&mut size),
        )
        .ok()
        .ok()?;
    }
    Some(v)
}

/// Windows' app mode is dark (Settings → Personalization → Colors); light when it can't be read.
pub fn apps_dark() -> bool {
    get_reg_dword(
        HKEY_CURRENT_USER,
        r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        "AppsUseLightTheme",
    ) == Some(0)
}

const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";

/// Starts the agent at sign-in. Re-asserted on every start; there is deliberately no switch for it in the UI.
/// Up to 0.1.0-beta.15 the value was named "Soulair" and pointed at `Soulair.exe`; it's removed here, so an updated
/// install doesn't start twice (or start a missing exe) at sign-in.
pub fn register_autostart() -> bool {
    delete_hkcu_value(RUN_KEY, "Soulair");
    set_hkcu(RUN_KEY, Some("Sunshine"), &format!("\"{}\"", exe_path()))
}

fn delete_hkcu_value(key: &str, name: &str) {
    unsafe {
        let _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(key), &HSTRING::from(name));
    }
}

/// `sunshine://` (the scheme the server's WorkOS callback redirects to) opens this exe with the URL.
pub fn register_url_scheme() -> bool {
    let exe = exe_path();
    set_hkcu(r"Software\Classes\sunshine", None, "URL:Sunshine")
        && set_hkcu(r"Software\Classes\sunshine", Some("URL Protocol"), "")
        && set_hkcu(r"Software\Classes\sunshine\DefaultIcon", None, &format!("\"{exe}\",0"))
        && set_hkcu(r"Software\Classes\sunshine\shell\open\command", None, &format!("\"{exe}\" \"%1\""))
}

/// Undoes `register_autostart` and `register_url_scheme` (uninstall).
pub fn unregister() {
    delete_hkcu_value(RUN_KEY, "Sunshine");
    delete_hkcu_value(RUN_KEY, "Soulair");
    unsafe {
        let _ = RegDeleteTreeW(HKEY_CURRENT_USER, &HSTRING::from(r"Software\Classes\sunshine"));
    }
}

pub fn machine_guid() -> String {
    get_reg_string(HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography", "MachineGuid").unwrap_or_default()
}

pub fn user_sid() -> String {
    unsafe { process_user_sid(GetCurrentProcess()) }
}

/// The user SID of the process with this id, or empty when it can't be read (another user's process, usually).
pub fn user_sid_of(pid: u32) -> String {
    unsafe {
        let Ok(h) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else { return String::new() };
        let sid = process_user_sid(h);
        let _ = CloseHandle(h);
        sid
    }
}

unsafe fn process_user_sid(process: HANDLE) -> String {
    unsafe {
        let mut token = HANDLE::default();
        if OpenProcessToken(process, TOKEN_QUERY, &mut token).is_err() {
            return String::new();
        }
        let mut buf = vec![0u8; 256];
        let mut len = 0u32;
        let ok = GetTokenInformation(
            token,
            TokenUser,
            Some(buf.as_mut_ptr() as *mut core::ffi::c_void),
            buf.len() as u32,
            &mut len,
        )
        .is_ok();
        let _ = CloseHandle(token);
        if !ok {
            return String::new();
        }
        let user = &*(buf.as_ptr() as *const TOKEN_USER);
        let mut s = PWSTR::null();
        if ConvertSidToStringSidW(user.User.Sid, &mut s).is_err() {
            return String::new();
        }
        let out = s.to_string().unwrap_or_default();
        let _ = LocalFree(Some(HLOCAL(s.0 as *mut core::ffi::c_void)));
        out
    }
}

/// "Windows 11 24H2 (26100.2033)", at most 40 characters for the heartbeat.
pub fn os_version() -> String {
    let key = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion";
    let build: u32 =
        get_reg_string(HKEY_LOCAL_MACHINE, key, "CurrentBuildNumber").and_then(|b| b.parse().ok()).unwrap_or(0);
    let ubr = get_reg_dword(HKEY_LOCAL_MACHINE, key, "UBR").unwrap_or(0);
    let display = get_reg_string(HKEY_LOCAL_MACHINE, key, "DisplayVersion").unwrap_or_default();
    let name = if build >= 22000 { "Windows 11" } else { "Windows 10" };
    let s = format!("{name} {display} ({build}.{ubr})").replace("  ", " ");
    s.chars().take(40).collect()
}

/// The PC's name, as shown in Settings → Devices.
pub fn device_name() -> String {
    let n = std::env::var("COMPUTERNAME").unwrap_or_default();
    let n: String = n.trim().chars().take(60).collect();
    if n.is_empty() { "Windows PC".into() } else { n }
}

/// Opens a web address in the default browser. Anything but http(s) is ignored: ShellExecute would also run `file:`
/// paths and other protocol handlers.
pub fn open_url(url: &str) {
    let lower = url.to_ascii_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") {
        shell_open(url);
    }
}

/// Opens one of Sunshine's own folders in File Explorer.
pub fn open_folder(path: &std::path::Path) {
    if path.is_dir() {
        shell_open(&path.display().to_string());
    }
}

fn shell_open(target: &str) {
    unsafe {
        // ShellExecute wants COM on the calling thread; already-initialised is fine.
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
        ShellExecuteW(None, w!("open"), &HSTRING::from(target), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL);
    }
}

/// The internet connection is metered (a phone hotspot, a capped plan): Windows' own rule for deferring big downloads,
/// as iOS keeps model downloads to Wi-Fi. Unknown counts as not metered.
pub fn metered() -> bool {
    use windows::Networking::Connectivity::{NetworkCostType, NetworkInformation};
    let cost = NetworkInformation::GetInternetConnectionProfile().and_then(|p| p.GetConnectionCost());
    cost.and_then(|c| c.NetworkCostType()).is_ok_and(|t| t == NetworkCostType::Fixed || t == NetworkCostType::Variable)
}

/// This process's CPU time so far (kernel + user), in ms, for the per-minute `stats` line.
pub fn process_cpu_ms() -> f64 {
    let (mut created, mut exited, mut kernel, mut user) =
        (FILETIME::default(), FILETIME::default(), FILETIME::default(), FILETIME::default());
    let ok = unsafe { GetProcessTimes(GetCurrentProcess(), &mut created, &mut exited, &mut kernel, &mut user) }.is_ok();
    let t = |f: FILETIME| ((f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64) as f64 / 10_000.0;
    if ok { t(kernel) + t(user) } else { 0.0 }
}

/// On battery (not plugged in).
pub fn on_battery() -> bool {
    let mut s = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut s).is_ok() && s.ACLineStatus == 0 }
}

pub fn battery_saver_on() -> bool {
    let mut s = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut s).is_ok() && s.SystemStatusFlag == 1 }
}

pub fn foreground() -> Option<Foreground> {
    unsafe {
        let mut hwnd = GetForegroundWindow();
        // While Sunshine Shield is up it has the foreground, so the title and the window that count are the ones under
        // it. Without this a test cover said "the content has passed" after two scans while the page was still there
        // (Dec 18, the owner's test with "dogs" in a search).
        if super::shield::UP.load(std::sync::atomic::Ordering::Relaxed) && is_ours(hwnd) {
            hwnd = under_cover()?;
        }
        if hwnd.0.is_null() || IsIconic(hwnd).as_bool() {
            return None;
        }
        let mut title = [0u16; 512];
        let n = GetWindowTextW(hwnd, &mut title);
        let title = String::from_utf16_lossy(&title[..n.max(0) as usize]);
        let mut rect = RECT::default();
        if DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut rect as *mut RECT as *mut core::ffi::c_void,
            size_of::<RECT>() as u32,
        )
        .is_err()
        {
            let _ = GetWindowRect(hwnd, &mut rect);
        }
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        Some(Foreground { title, app: process_stem(pid).unwrap_or_default(), rect: bounds(rect), address: None })
    }
}

fn is_ours(hwnd: HWND) -> bool {
    let mut pid = 0u32;
    unsafe { GetWindowThreadProcessId(hwnd, Some(&mut pid)) };
    pid == unsafe { GetCurrentProcessId() }
}

/// The top window another app shows, in Z order: what the user would see without Sunshine's windows.
fn under_cover() -> Option<HWND> {
    unsafe {
        let mut h = GetTopWindow(None).ok()?;
        loop {
            let ex = GetWindowLongW(h, GWL_EXSTYLE) as u32;
            let mut cloaked = 0u32;
            let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut u32 as *mut core::ffi::c_void, 4);
            if IsWindowVisible(h).as_bool()
                && !IsIconic(h).as_bool()
                && ex & WS_EX_TOOLWINDOW.0 == 0
                && cloaked == 0
                && GetWindowTextLengthW(h) > 0
                && !is_ours(h)
            {
                return Some(h);
            }
            h = GetWindow(h, GW_HWNDNEXT).ok()?;
        }
    }
}

/// The settings window's title. Another program can have a window with the same title (a well-known game-streaming
/// host is also called Sunshine), so the window is always found through `settings_window`.
pub const SETTINGS_TITLE: &str = "Sunshine";

/// This program's open settings window: a top-level window titled `SETTINGS_TITLE` whose process runs an exe with
/// this one's name (`Sunshine.exe`; a second launch and the installer's `--stop-for-update` run the same file).
/// Since the Nov 16 rename the title alone isn't unique, and an update closes the window it finds.
pub fn settings_window() -> Option<windows::Win32::Foundation::HWND> {
    let own = std::env::current_exe().ok()?.file_stem()?.to_string_lossy().to_lowercase();
    let title = HSTRING::from(SETTINGS_TITLE);
    let mut after = None;
    unsafe {
        loop {
            let h = FindWindowExW(None, after, PCWSTR::null(), &title).ok()?;
            let mut pid = 0u32;
            GetWindowThreadProcessId(h, Some(&mut pid));
            if process_stem(pid).as_deref() == Some(own.as_str()) {
                return Some(h);
            }
            after = Some(h);
        }
    }
}

pub fn process_stem(pid: u32) -> Option<String> {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(h, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).is_ok();
        let _ = CloseHandle(h);
        if !ok {
            return None;
        }
        let path = String::from_utf16_lossy(&buf[..len as usize]);
        let stem = std::path::Path::new(&path).file_stem()?.to_string_lossy().to_lowercase();
        Some(stem)
    }
}
