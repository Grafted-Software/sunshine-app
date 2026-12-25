//! Blocking client for the Sunshine server. The HTTP transport is a trait so the Windows build uses WinHTTP (system
//! proxy and certificate store, nothing extra to ship) and the tests use a fake.

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use super::model::{DeviceInfo, ServerInfo, ServerSettings, SyncBody};
use super::tuning::Tuning;

pub trait Transport: Send + Sync {
    /// Returns the status and body, or `Err` when there was no response at all.
    fn send(&self, method: &str, url: &str, bearer: Option<&str>, body: Option<&[u8]>) -> Result<(u16, Vec<u8>), ()>;

    /// A GET whose 2xx body goes to `sink` in chunks (false stops it and fails the call); returns the status. The
    /// default goes through `send`; WinHTTP streams.
    fn download(&self, url: &str, bearer: Option<&str>, sink: &mut dyn FnMut(&[u8]) -> bool) -> Result<u16, ()> {
        let (status, body) = self.send("GET", url, bearer, None)?;
        if (200..300).contains(&status) && !sink(&body) {
            return Err(());
        }
        Ok(status)
    }
}

#[derive(Debug, PartialEq)]
pub enum ApiError {
    /// 401. On a call with a token the caller signs out.
    Unauthorized,
    /// Any other non-2xx. `code` is the server's `{error}` string when present.
    Http { status: u16, code: Option<String> },
    /// No response, or one that couldn't be decoded.
    Transport,
}

#[derive(Deserialize)]
struct ErrorBody {
    error: String,
}

#[derive(Deserialize)]
struct TokenResponse {
    token: String,
}

#[derive(Deserialize)]
struct SyncResponse {
    settings: ServerSettings,
}

#[derive(Deserialize)]
struct MonitoringResponse {
    emailed: bool,
}

pub struct Api<'a> {
    pub base: &'a str,
    pub token: Option<&'a str>,
    pub transport: &'a dyn Transport,
}

/// RFC 3986 unreserved characters pass through; everything else is %XX.
pub fn percent_encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// One query parameter from a URL, percent-decoded (`+` is a space). For the `sunshine://auth?code=…` callback.
pub fn query_param(url: &str, key: &str) -> Option<String> {
    let q = url.split_once('?')?.1;
    let raw = q.split('&').find_map(|kv| kv.strip_prefix(key)?.strip_prefix('='))?;
    let b = raw.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let hex = (b[i] == b'%' && i + 2 < b.len())
            .then(|| std::str::from_utf8(&b[i + 1..i + 3]).ok().and_then(|h| u8::from_str_radix(h, 16).ok()))
            .flatten();
        match hex {
            Some(v) => {
                out.push(v);
                i += 3;
            }
            None => {
                out.push(if b[i] == b'+' { b' ' } else { b[i] });
                i += 1;
            }
        }
    }
    String::from_utf8(out).ok()
}

impl Api<'_> {
    pub fn url(&self, path: &str) -> String {
        format!("{}/{}", self.base.trim_end_matches('/'), path.trim_start_matches('/'))
    }

    /// Sends one request and maps the status. Returns the body of a 2xx.
    pub fn raw(&self, method: &str, path: &str, body: Option<&[u8]>) -> Result<Vec<u8>, ApiError> {
        let (status, data) = self.raw_status(method, path, body)?;
        if status == 401 {
            return Err(ApiError::Unauthorized);
        }
        if !(200..300).contains(&status) {
            let code = serde_json::from_slice::<ErrorBody>(&data).ok().map(|e| e.error);
            return Err(ApiError::Http { status, code });
        }
        Ok(data)
    }

    /// Status and body without mapping, for the settings window's proxy.
    pub fn raw_status(&self, method: &str, path: &str, body: Option<&[u8]>) -> Result<(u16, Vec<u8>), ApiError> {
        self.transport.send(method, &self.url(path), self.token, body).map_err(|_| ApiError::Transport)
    }

    fn call<T: DeserializeOwned>(
        &self,
        method: &str,
        path: &str,
        body: Option<&impl Serialize>,
    ) -> Result<T, ApiError> {
        let bytes = body.map(|b| serde_json::to_vec(b).expect("serializable"));
        let data = self.raw(method, path, bytes.as_deref())?;
        serde_json::from_slice(&data).map_err(|_| ApiError::Transport)
    }

    pub fn info(&self) -> Result<ServerInfo, ApiError> {
        self.call("GET", "v1/info", None::<&()>)
    }

    pub fn login(&self, username: &str, password: &str, device: &DeviceInfo) -> Result<String, ApiError> {
        let body = serde_json::json!({ "username": username, "password": password, "device": device });
        self.call::<TokenResponse>("POST", "v1/auth/login", Some(&body)).map(|r| r.token)
    }

    /// 403 `signup_closed`, 409 `username_taken` and 400 `invalid` arrive as `Http`.
    pub fn register(
        &self,
        username: &str,
        password: &str,
        name: &str,
        email: Option<&str>,
        device: &DeviceInfo,
    ) -> Result<String, ApiError> {
        let mut body =
            serde_json::json!({ "username": username, "password": password, "name": name, "device": device });
        if let Some(email) = email {
            body["email"] = email.into(); // omitted when absent; the server rejects null
        }
        self.call::<TokenResponse>("POST", "v1/auth/register", Some(&body)).map(|r| r.token)
    }

    /// The page the browser opens for managed sign-in.
    pub fn workos_start_url(&self, challenge: &str, device: &DeviceInfo) -> String {
        format!(
            "{}?challenge={}&platform={}&name={}&install_id={}",
            self.url("v1/auth/workos/start"),
            percent_encode(challenge),
            device.platform,
            percent_encode(&device.name),
            percent_encode(&device.install_id)
        )
    }

    pub fn workos_token(&self, code: &str, verifier: &str) -> Result<String, ApiError> {
        let body = serde_json::json!({ "code": code, "verifier": verifier });
        self.call::<TokenResponse>("POST", "v1/auth/workos/token", Some(&body)).map(|r| r.token)
    }

    pub fn sync(&self, body: &SyncBody) -> Result<ServerSettings, ApiError> {
        self.call::<SyncResponse>("POST", "v1/sync", Some(body)).map(|r| r.settings)
    }

    pub fn update_settings(&self, update: &serde_json::Value) -> Result<ServerSettings, ApiError> {
        self.call("PUT", "v1/settings", Some(update))
    }

    /// `POST /v1/monitoring` for "screen" or "account". Returns whether partners were emailed.
    /// Public, no token: this install lost its sign-in without the user choosing it (a refused or missing token). The
    /// server treats it as a sign-out (Dec 16).
    pub fn report_lost_sign_in(&self, install_id: &str, platform: &str) -> Result<(), ApiError> {
        let body = serde_json::json!({ "install_id": install_id, "platform": platform });
        self.raw("POST", "v1/devices/lost-sign-in", Some(&serde_json::to_vec(&body).expect("serializable"))).map(|_| ())
    }

    pub fn set_monitoring(&self, source: &str, state: &str) -> Result<bool, ApiError> {
        let body = serde_json::json!({ "source": source, "state": state });
        self.call::<MonitoringResponse>("POST", "v1/monitoring", Some(&body)).map(|r| r.emailed)
    }

    /// The server's detection tuning (`GET /v1/config`). `Ok(None)` when it has none (404), so the caller can tell
    /// "none" (clear it) from a failed request or a file that doesn't decode (keep the last good one).
    pub fn tuning(&self) -> Result<Option<Tuning>, ApiError> {
        self.tuning_for("windows")
    }

    /// `tuning` for another client of this core (`android` reads `tuning-android.json`).
    pub fn tuning_for(&self, client: &str) -> Result<Option<Tuning>, ApiError> {
        match self.raw("GET", &format!("v1/config?client={client}"), None) {
            Ok(data) => Tuning::parse(&data).map(Some).ok_or(ApiError::Transport),
            Err(ApiError::Http { status: 404, .. }) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Marks one of the user's alerts as a false alarm (Sunshine Shield's False Alarm). Already reported (409) is as
    /// done as it can be.
    pub fn mark_false_alarm(&self, id: &str) -> Result<(), ApiError> {
        let body = br#"{"false_alarm":true}"#;
        match self.raw("POST", &format!("/v1/reports/{}/false-alarm", percent_encode(id)), Some(body)) {
            Ok(_) | Err(ApiError::Http { status: 409, .. }) => Ok(()),
            Err(e) => Err(e),
        }
    }

    /// Settings → Developer → Upload flagged captures (`core::flagged`). 403 for any account but a developer's.
    pub fn upload_flagged(&self, body: &[u8]) -> Result<(), ApiError> {
        self.raw("POST", "v1/dev/captures", Some(body)).map(|_| ())
    }

    pub fn delete_account(&self) -> Result<(), ApiError> {
        self.raw("DELETE", "v1/account", None).map(|_| ())
    }
}

/// Public: whether 13 to 17 can join from here. The page asks before there is a sign-in.
pub const AGE_RULES: &str = "/v1/age-rules";

/// The server routes the settings window may call through the agent. Anything else is refused, so the page can't
/// reach routes that need the agent's own bookkeeping (sync, monitoring, account deletion, auth).
pub fn proxy_allowed(method: &str, path: &str) -> bool {
    let id =
        |s: &str| (1..=64).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    match (method, path) {
        ("GET" | "PUT", "/v1/settings") => true,
        ("GET", AGE_RULES) | ("PUT", "/v1/age") => true,
        ("POST" | "DELETE", "/v1/test-mode") => true,
        ("GET" | "POST", "/v1/partners") => true,
        ("GET", "/v1/devices") => true,
        ("GET", "/v1/reports") => true,
        ("POST", "/v1/reports/send-now") => true,
        // Marking one alert as a false alarm (or taking the mark back).
        ("POST", p) => p.strip_prefix("/v1/reports/").and_then(|r| r.strip_suffix("/false-alarm")).is_some_and(id),
        ("DELETE", p) => p.strip_prefix("/v1/partners/").or_else(|| p.strip_prefix("/v1/devices/")).is_some_and(id),
        _ => false,
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::sync::Mutex;

    /// (method, url, bearer, body) of one request.
    pub type Seen = (String, String, Option<String>, Option<String>);

    /// Replies with queued responses and records each request.
    #[derive(Default)]
    pub struct Fake {
        pub replies: Mutex<Vec<Result<(u16, String), ()>>>,
        pub seen: Mutex<Vec<Seen>>,
    }

    impl Fake {
        pub fn reply(&self, status: u16, body: &str) {
            self.replies.lock().unwrap().push(Ok((status, body.to_string())));
        }
    }

    impl Transport for Fake {
        fn send(
            &self,
            method: &str,
            url: &str,
            bearer: Option<&str>,
            body: Option<&[u8]>,
        ) -> Result<(u16, Vec<u8>), ()> {
            self.seen.lock().unwrap().push((
                method.into(),
                url.into(),
                bearer.map(Into::into),
                body.map(|b| String::from_utf8_lossy(b).into_owned()),
            ));
            let r = self.replies.lock().unwrap().remove(0);
            r.map(|(s, b)| (s, b.into_bytes()))
        }
    }

    #[test]
    fn maps_errors_and_sends_bearer() {
        let f = Fake::default();
        let api = Api { base: "https://x.test/", token: Some("tok"), transport: &f };
        f.reply(401, "{}");
        assert_eq!(api.update_settings(&serde_json::json!({})), Err(ApiError::Unauthorized));
        f.reply(409, r#"{"error":"too_many_devices"}"#);
        assert_eq!(api.delete_account(), Err(ApiError::Http { status: 409, code: Some("too_many_devices".into()) }));
        f.replies.lock().unwrap().push(Err(()));
        assert_eq!(api.info(), Err(ApiError::Transport));
        let seen = f.seen.lock().unwrap();
        assert_eq!(seen[0].1, "https://x.test/v1/settings");
        assert_eq!(seen[0].2.as_deref(), Some("tok"));
    }

    #[test]
    fn lost_sign_in_sends_install_id_without_a_token() {
        let f = Fake::default();
        let api = Api { base: "https://x.test", token: None, transport: &f };
        f.reply(200, r#"{"ok":true}"#);
        assert_eq!(api.report_lost_sign_in("abcdefgh", "windows"), Ok(()));
        let seen = f.seen.lock().unwrap();
        assert_eq!(seen[0].1, "https://x.test/v1/devices/lost-sign-in");
        assert_eq!(seen[0].2, None);
        assert!(seen[0].3.as_deref().unwrap().contains(r#""install_id":"abcdefgh""#));
    }

    #[test]
    fn register_omits_missing_email() {
        let f = Fake::default();
        let api = Api { base: "http://h", token: None, transport: &f };
        f.reply(201, r#"{"token":"t"}"#);
        let d = DeviceInfo { platform: "windows", name: "PC".into(), install_id: "abcdefgh".into() };
        assert_eq!(api.register("me", "password12", "Me", None, &d).unwrap(), "t");
        let body = f.seen.lock().unwrap()[0].3.clone().unwrap();
        assert!(!body.contains("email"));
        assert!(body.contains(r#""platform":"windows""#));
    }

    #[test]
    fn workos_url_is_encoded() {
        let f = Fake::default();
        let api = Api { base: "https://s.test", token: None, transport: &f };
        let d = DeviceInfo { platform: "windows", name: "Alex's PC".into(), install_id: "abc123ab".into() };
        assert_eq!(
            api.workos_start_url("ch_-", &d),
            "https://s.test/v1/auth/workos/start?challenge=ch_-&platform=windows&name=Alex%27s%20PC&install_id=abc123ab"
        );
    }

    #[test]
    fn query_params() {
        assert_eq!(query_param("sunshine://auth?code=abc_-123", "code").as_deref(), Some("abc_-123"));
        assert_eq!(query_param("sunshine://auth?error=access%20denied&x=1", "error").as_deref(), Some("access denied"));
        assert_eq!(query_param("sunshine://auth?xcode=1", "code"), None);
        assert_eq!(query_param("sunshine://auth?code=a%2", "code").as_deref(), Some("a%2"));
        assert_eq!(query_param("sunshine://auth?error=%é1", "error").as_deref(), Some("%é1"));
    }

    #[test]
    fn proxy_allowlist() {
        assert!(proxy_allowed("PUT", "/v1/settings"));
        assert!(proxy_allowed("GET", "/v1/age-rules"));
        assert!(proxy_allowed("PUT", "/v1/age"));
        assert!(!proxy_allowed("GET", "/v1/age"));
        assert!(proxy_allowed("GET", "/v1/reports"));
        assert!(!proxy_allowed("POST", "/v1/reports"));
        assert!(proxy_allowed("POST", "/v1/reports/0f3c-9a_1/false-alarm"));
        assert!(!proxy_allowed("POST", "/v1/reports/../account/false-alarm"));
        assert!(!proxy_allowed("POST", "/v1/reports//false-alarm"));
        assert!(!proxy_allowed("DELETE", "/v1/reports/abc/false-alarm"));
        assert!(proxy_allowed("DELETE", "/v1/partners/abc-123"));
        assert!(!proxy_allowed("DELETE", "/v1/partners/../account"));
        assert!(!proxy_allowed("DELETE", "/v1/account"));
        assert!(!proxy_allowed("POST", "/v1/sync"));
        assert!(!proxy_allowed("POST", "/v1/monitoring"));
    }
}
