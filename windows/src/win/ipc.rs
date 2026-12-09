//! Agent ↔ settings window ↔ sign-in hand-off: one JSON request and one JSON response per connection on a message-mode
//! named pipe, per Windows session. The pipe's DACL admits only this Windows user and SYSTEM, remote clients are
//! refused, and a client checks the server runs as the same user before sending anything (passwords and sign-in
//! codes go over it, and another user could create the name first).

use serde::{Deserialize, Serialize};
use windows::Win32::Foundation::{
    CloseHandle, ERROR_MORE_DATA, ERROR_PIPE_BUSY, ERROR_PIPE_CONNECTED, HANDLE, INVALID_HANDLE_VALUE,
};
use windows::Win32::Storage::FileSystem::{
    FILE_FLAG_FIRST_PIPE_INSTANCE, FlushFileBuffers, PIPE_ACCESS_DUPLEX, ReadFile, WriteFile,
};
use windows::Win32::System::Pipes::*;
use windows::core::HSTRING;

use windows::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
use windows::Win32::Security::Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1};
use windows::Win32::Security::{PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES};
use windows::Win32::Storage::FileSystem::{CreateFileW, FILE_FLAGS_AND_ATTRIBUTES, FILE_SHARE_NONE, OPEN_EXISTING};

use super::system::{session_id, user_sid, user_sid_of};

const OUT_BUFFER: u32 = 1 << 20;

#[derive(Serialize, Deserialize, Debug)]
pub struct Request {
    pub method: String,
    pub path: String,
    #[serde(default)]
    pub body: Option<serde_json::Value>,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct Response {
    pub status: u16,
    pub body: serde_json::Value,
}

impl Response {
    pub fn ok(body: serde_json::Value) -> Response {
        Response { status: 200, body }
    }

    pub fn error(status: u16, code: &str) -> Response {
        Response { status, body: serde_json::json!({ "error": code }) }
    }
}

fn pipe_name() -> HSTRING {
    HSTRING::from(format!(r"\\.\pipe\soulair-agent-{}", session_id()))
}

/// Sends one request to the agent. `None` when the agent isn't running, or the pipe isn't served by this user.
pub fn call(req: &Request) -> Option<Response> {
    let input = serde_json::to_vec(req).ok()?;
    let name = pipe_name();
    unsafe {
        let open = || {
            CreateFileW(
                &name,
                (GENERIC_READ | GENERIC_WRITE).0,
                FILE_SHARE_NONE,
                None,
                OPEN_EXISTING,
                FILE_FLAGS_AND_ATTRIBUTES(0),
                None,
            )
        };
        // Every instance is busy: wait for one. Waiting clients all wake when one frees and only one gets it (the
        // settings window sends several requests at once), so keep trying until the deadline.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        let h = loop {
            match open() {
                Ok(h) => break h,
                Err(e) if e.code() == ERROR_PIPE_BUSY.to_hresult() => {
                    let left = deadline.saturating_duration_since(std::time::Instant::now()).as_millis() as u32;
                    if left == 0 {
                        return None;
                    }
                    // Fails at once if the instance vanished between the two calls; the loop then tries again.
                    let _ = WaitNamedPipeW(&name, left.min(500));
                }
                Err(_) => return None,
            }
        };
        let pipe = Pipe(h.0 as usize, false);
        SetNamedPipeHandleState(pipe.h(), Some(&PIPE_READMODE_MESSAGE), None, None).ok()?;
        let mut pid = 0u32;
        GetNamedPipeServerProcessId(pipe.h(), &mut pid).ok()?;
        if user_sid_of(pid) != user_sid() || user_sid().is_empty() {
            super::log::line("pipe-server-not-ours");
            return None;
        }
        let mut written = 0u32;
        WriteFile(pipe.h(), Some(&input), Some(&mut written), None).ok()?;
        serde_json::from_slice(&read_message(&pipe)?).ok()
    }
}

/// "This user and SYSTEM, full access; nobody else" (a protected DACL, so nothing is inherited).
fn pipe_security() -> Option<(SECURITY_ATTRIBUTES, PSECURITY_DESCRIPTOR)> {
    let sid = user_sid();
    if sid.is_empty() {
        return None;
    }
    let mut sd = PSECURITY_DESCRIPTOR::default();
    unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            &HSTRING::from(format!("D:P(A;;GA;;;{sid})(A;;GA;;;SY)")),
            SDDL_REVISION_1,
            &mut sd,
            None,
        )
        .ok()?;
    }
    let sa = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: sd.0,
        bInheritHandle: false.into(),
    };
    Some((sa, sd))
}

/// A pipe handle; the server end (`true`) is disconnected before closing.
struct Pipe(usize, bool);

impl Pipe {
    fn h(&self) -> HANDLE {
        HANDLE(self.0 as *mut core::ffi::c_void)
    }
}

impl Drop for Pipe {
    fn drop(&mut self) {
        unsafe {
            if self.1 {
                let _ = DisconnectNamedPipe(self.h());
            }
            let _ = CloseHandle(self.h());
        }
    }
}

/// Serves forever on the calling thread; each connection gets its own short-lived thread, so a slow server call
/// from the settings window never blocks a status poll.
pub fn serve(handler: fn(Request) -> Response) {
    // Kept for the life of the process: every instance uses it.
    let Some((sa, _sd)) = pipe_security() else {
        super::log::line("pipe-security-failed");
        return;
    };
    let mut first = true;
    loop {
        let flags = if first { PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE } else { PIPE_ACCESS_DUPLEX };
        let h = unsafe {
            CreateNamedPipeW(
                &pipe_name(),
                flags,
                PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                PIPE_UNLIMITED_INSTANCES,
                OUT_BUFFER,
                1 << 16,
                0,
                Some(&sa),
            )
        };
        if h == INVALID_HANDLE_VALUE {
            super::log::line("pipe-create-failed");
            std::thread::sleep(std::time::Duration::from_secs(5));
            continue;
        }
        first = false;
        let pipe = Pipe(h.0 as usize, true);
        let connected = unsafe { ConnectNamedPipe(pipe.h(), None) };
        if let Err(e) = connected
            && e.code() != ERROR_PIPE_CONNECTED.to_hresult()
        {
            continue;
        }
        std::thread::spawn(move || {
            let Some(req) = read_message(&pipe).and_then(|b| serde_json::from_slice::<Request>(&b).ok()) else {
                return;
            };
            let resp = serde_json::to_vec(&handler(req)).unwrap_or_default();
            let mut written = 0u32;
            unsafe {
                let _ = WriteFile(pipe.h(), Some(&resp), Some(&mut written), None);
                let _ = FlushFileBuffers(pipe.h());
            }
        });
    }
}

fn read_message(pipe: &Pipe) -> Option<Vec<u8>> {
    let mut msg = Vec::new();
    let mut buf = [0u8; 16 * 1024];
    loop {
        let mut n = 0u32;
        let r = unsafe { ReadFile(pipe.h(), Some(&mut buf), Some(&mut n), None) };
        msg.extend_from_slice(&buf[..n as usize]);
        match r {
            Ok(()) => return Some(msg),
            Err(e) if e.code() == ERROR_MORE_DATA.to_hresult() && msg.len() < (1 << 20) => continue,
            Err(_) => return None,
        }
    }
}
