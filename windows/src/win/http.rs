//! `Transport` over WinHTTP: the system's proxy settings and certificate store, and no TLS library to ship.

use windows::Win32::Networking::WinHttp::*;
use windows::core::{HSTRING, PCWSTR};

use crate::core::api::Transport;
use crate::core::state::plain_http_allowed;

const MAX_BODY: usize = 2 * 1024 * 1024;

pub struct WinHttp {
    session: *mut core::ffi::c_void,
}

// WinHTTP handles may be used from any thread.
unsafe impl Send for WinHttp {}
unsafe impl Sync for WinHttp {}

struct Handle(*mut core::ffi::c_void);

impl Drop for Handle {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                let _ = WinHttpCloseHandle(self.0);
            }
        }
    }
}

/// (https, host, port, path-and-query)
fn split_url(url: &str) -> Option<(bool, String, u16, String)> {
    let (secure, rest) =
        if let Some(r) = url.strip_prefix("https://") { (true, r) } else { (false, url.strip_prefix("http://")?) };
    let (authority, path) = rest.find('/').map_or((rest, "/"), |i| (&rest[..i], &rest[i..]));
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, p)) if !h.ends_with(']') || authority.starts_with('[') => (h, p.parse().ok()?),
        _ => (authority, if secure { 443 } else { 80 }),
    };
    Some((secure, host.trim_matches(['[', ']']).to_string(), port, path.to_string()))
}

impl WinHttp {
    pub fn new() -> Option<WinHttp> {
        let agent = HSTRING::from(format!("Sunshine-Windows/{}", env!("CARGO_PKG_VERSION")));
        let session =
            unsafe { WinHttpOpen(&agent, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0) };
        if session.is_null() {
            return None;
        }
        // Resolve, connect, send, receive (ms): the server answers well within 30 s, like the iOS client's timeout.
        // Never follow redirects: the API doesn't use them, and one to another host would carry the bearer token.
        unsafe {
            let _ = WinHttpSetTimeouts(session, 10_000, 10_000, 30_000, 30_000);
            let never = WINHTTP_OPTION_REDIRECT_POLICY_NEVER.to_ne_bytes();
            if WinHttpSetOption(Some(session), WINHTTP_OPTION_REDIRECT_POLICY, Some(&never)).is_err() {
                let _ = WinHttpCloseHandle(session);
                return None;
            }
        }
        Some(WinHttp { session })
    }

    /// For public downloads with no bearer token (the eval harness's image lists): follows redirects, except from
    /// https to plain http. Image hosts such as Shutterstock's thumbnail servers answer with a 301 first.
    pub fn following_redirects() -> Option<WinHttp> {
        let http = WinHttp::new()?;
        let policy = WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP.to_ne_bytes();
        unsafe { WinHttpSetOption(Some(http.session), WINHTTP_OPTION_REDIRECT_POLICY, Some(&policy)).ok()? };
        Some(http)
    }
}

impl Drop for WinHttp {
    fn drop(&mut self) {
        unsafe {
            let _ = WinHttpCloseHandle(self.session);
        }
    }
}

impl WinHttp {
    /// One request. The body goes to `sink` in chunks (only for a 2xx when `only_ok`); `sink` returning false stops
    /// the read and fails the request.
    fn request(
        &self,
        method: &str,
        url: &str,
        bearer: Option<&str>,
        body: Option<&[u8]>,
        only_ok: bool,
        sink: &mut dyn FnMut(&[u8]) -> bool,
    ) -> Result<u16, ()> {
        // Also covers a server saved before plain http was limited to private addresses.
        if !plain_http_allowed(url) {
            return Err(());
        }
        let (secure, host, port, path) = split_url(url).ok_or(())?;
        unsafe {
            let connect = Handle(WinHttpConnect(self.session, &HSTRING::from(host), port, 0));
            if connect.0.is_null() {
                return Err(());
            }
            let flags = if secure { WINHTTP_FLAG_SECURE } else { WINHTTP_OPEN_REQUEST_FLAGS(0) };
            let request = Handle(WinHttpOpenRequest(
                connect.0,
                &HSTRING::from(method),
                &HSTRING::from(path),
                PCWSTR::null(),
                PCWSTR::null(),
                std::ptr::null(),
                flags,
            ));
            if request.0.is_null() {
                return Err(());
            }
            let mut headers = String::from("Accept: application/json\r\n");
            if body.is_some() {
                headers.push_str("Content-Type: application/json\r\n");
            }
            if let Some(token) = bearer {
                headers.push_str(&format!("Authorization: Bearer {token}\r\n"));
            }
            let headers: Vec<u16> = headers.encode_utf16().collect();
            let (ptr, len) =
                body.map_or((std::ptr::null(), 0), |b| (b.as_ptr() as *const core::ffi::c_void, b.len() as u32));
            WinHttpSendRequest(request.0, Some(&headers), Some(ptr), len, len, 0).map_err(|_| ())?;
            WinHttpReceiveResponse(request.0, std::ptr::null_mut()).map_err(|_| ())?;

            let mut status = 0u32;
            let mut size = 4u32;
            WinHttpQueryHeaders(
                request.0,
                WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                PCWSTR::null(),
                Some(&mut status as *mut u32 as *mut core::ffi::c_void),
                &mut size,
                std::ptr::null_mut(),
            )
            .map_err(|_| ())?;
            if only_ok && !(200..300).contains(&status) {
                return Ok(status as u16);
            }

            let mut buf = vec![0u8; 64 * 1024];
            loop {
                let mut read = 0u32;
                WinHttpReadData(request.0, buf.as_mut_ptr() as *mut core::ffi::c_void, buf.len() as u32, &mut read)
                    .map_err(|_| ())?;
                if read == 0 {
                    break;
                }
                if !sink(&buf[..read as usize]) {
                    return Err(());
                }
            }
            Ok(status as u16)
        }
    }
}

impl Transport for WinHttp {
    fn send(&self, method: &str, url: &str, bearer: Option<&str>, body: Option<&[u8]>) -> Result<(u16, Vec<u8>), ()> {
        let mut out = Vec::new();
        let status = self.request(method, url, bearer, body, false, &mut |chunk| {
            out.extend_from_slice(chunk);
            out.len() <= MAX_BODY
        })?;
        Ok((status, out))
    }

    /// Model files are ~100 MB: streamed to the caller, never held whole.
    fn download(&self, url: &str, bearer: Option<&str>, sink: &mut dyn FnMut(&[u8]) -> bool) -> Result<u16, ()> {
        self.request("GET", url, bearer, None, true, sink)
    }
}
