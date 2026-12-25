//! What the settings page (`windows/ui`, in the app's WebView) can ask: the same `/local/*` commands and allowlisted
//! `/v1/*` proxy as `windows/src/win/local_api.rs`, so the page runs unchanged. The token never reaches the page.
//! Windows-only commands (log folder, uninstall, update) aren't here; the page doesn't offer them on Android.

use serde_json::{Value, json};

use crate::agent::{Agent, SignIn, agent};
use std::sync::atomic::Ordering;

use crate::core::api::{AGE_RULES, Api, ApiError, proxy_allowed, query_param};
use crate::core::crypto::{pkce_challenge, pkce_verifier};
use crate::core::head;
use crate::core::kind::Kind;
use crate::core::model::ServerSettings;
use crate::core::state::{Developer, MANAGED_URL, ServerConfig, ServerMode, State, normalize_server_url};
use crate::core::time::iso;
use crate::core::tuning::Effective;
use crate::log;
use crate::monitor;

/// A reply to the page: the HTTP status it sees and the JSON body.
pub struct Response {
    pub status: u16,
    pub body: Value,
}

impl Response {
    fn ok(body: Value) -> Response {
        Response { status: 200, body }
    }

    fn error(status: u16, code: &str) -> Response {
        Response { status, body: json!({ "error": code }) }
    }
}

fn api_error(e: ApiError) -> Response {
    match e {
        ApiError::Unauthorized => Response::error(401, "unauthorized"),
        ApiError::Http { status, code } => Response::error(status, code.as_deref().unwrap_or("http")),
        ApiError::Transport => Response::error(503, "offline"),
    }
}

fn str_field<'a>(body: &'a Option<Value>, key: &str) -> Option<&'a str> {
    body.as_ref()?.get(key)?.as_str()
}

/// Pre-release builds (a version with a `-` suffix, or any 0.x beta from 0.3.1) show the Developer page, as on
/// Windows and TestFlight.
pub fn dev_build() -> bool {
    let v = env!("CARGO_PKG_VERSION");
    v.contains('-') || v.starts_with("0.")
}

pub fn handle(method: &str, full_path: &str, body: Option<Value>) -> Response {
    let (path, query) = full_path.split_once('?').unwrap_or((full_path, ""));
    let a = agent();
    match (method, path) {
        ("GET", "/local/status") => status(a, query.contains("log=1"), query.contains("dev=1")),
        ("POST", "/local/server") => choose_server(a, &body),
        ("POST", "/local/signin/browser") => sign_in_browser(a),
        ("POST", "/local/signin/password") => sign_in_password(a, &body, false),
        ("POST", "/local/register") => sign_in_password(a, &body, true),
        ("POST", "/local/auth-callback") => auth_callback(a, str_field(&body, "url").unwrap_or_default()),
        ("POST", "/local/onboarding-complete") => {
            let mut st = a.state.lock().unwrap();
            st.onboarding_complete = true;
            a.save_state(&st);
            Response::ok(json!({}))
        }
        ("POST", "/local/signout") => {
            a.sign_out_reported();
            Response::ok(json!({}))
        }
        ("POST", "/local/delete-account") => delete_account(a),
        ("PUT", "/local/developer") if dev_build() => set_developer(a, &body),
        ("POST", "/local/developer/reset-tuning") if dev_build() => {
            let mut st = a.state.lock().unwrap();
            st.developer = Developer {
                metered_downloads: st.developer.metered_downloads,
                upload_flagged: st.developer.upload_flagged,
                ..Default::default()
            };
            a.save_state(&st);
            log::line("developer-reset-tuning");
            Response::ok(json!({}))
        }
        ("POST", "/local/tuning/sync") if dev_build() => {
            std::thread::spawn(|| agent().sync_tuning(true));
            Response::ok(json!({}))
        }
        ("POST", "/local/models/check") if dev_build() => {
            std::thread::spawn(|| {
                let a = agent();
                if let Some((base, token)) = a.creds() {
                    a.sync_models(&Api { base: &base, token: Some(&token), transport: &a.http });
                }
            });
            Response::ok(json!({}))
        }
        ("POST", "/local/models/delete") if dev_build() => match str_field(&body, "slot") {
            Some(slot) if slot == head::SLOT || Kind::ALL.iter().any(|k| k.slot() == slot) => {
                Response::ok(json!({ "deleted": a.delete_model(slot) }))
            }
            _ => Response::error(400, "invalid"),
        },
        ("POST", "/local/episodes/reset") if dev_build() => {
            a.reset_episodes.store(true, Ordering::Relaxed);
            log::line("developer-reset-episodes");
            Response::ok(json!({}))
        }
        ("POST", "/local/reset") if dev_build() => {
            a.sign_out_reported();
            *a.sign_in.lock().unwrap() = SignIn::default();
            let fresh = State::default();
            a.save_state(&fresh);
            *a.state.lock().unwrap() = fresh;
            log::line("developer-reset");
            Response::ok(json!({}))
        }
        (m, p) if p.starts_with("/v1/") => proxy(a, m, p, body),
        _ => Response::error(404, "not_found"),
    }
}

/// The page's view of the app: the same shape as Windows' `status`, so its cards render.
fn status(a: &Agent, with_log: bool, dev: bool) -> Response {
    let st = a.state.lock().unwrap().clone();
    let sign_in = a.sign_in.lock().unwrap();
    let rss = memory_mb();
    let mut body = json!({
        "version": env!("CARGO_PKG_VERSION"),
        "devBuild": dev_build(),
        "signedIn": a.signed_in(),
        "onboardingComplete": st.onboarding_complete,
        "server": st.server,
        "managedUrl": MANAGED_URL,
        "signIn": {
            "server": sign_in.server,
            "auth": sign_in.auth,
            "awaitingBrowser": sign_in.verifier.is_some(),
            "error": sign_in.error,
        },
        "paused": monitor::pause_reason(a),
        "capturing": a.capturing.load(Ordering::Relaxed),
        "stats": *a.stats.lock().unwrap(),
        "accessibility": a.monitoring.load(Ordering::Relaxed),
        "testMode": a.test_mode(),
        "testUntil": st.test_until,
        "thresholds": st.thresholds,
        "queue": a.queue.lock().unwrap().len(),
        "sync": *a.sync_info.lock().unwrap(),
        "memory": { "workingSetMb": rss, "privateMb": rss },
        "os": a.device.os,
        "device": a.device.name,
        "reportsAsk": 0,
    });
    drop(sign_in);
    if dev_build() {
        body["developer"] = json!(st.developer);
    }
    if dev_build() && dev {
        let effective = Effective::new(st.tuning.as_ref(), st.thresholds, &st.developer);
        let p = effective.pipeline;
        body["effective"] = json!({
            "thresholds": effective.cuts.thresholds,
            "suggestive": effective.cuts.suggestive,
            "soulairVision": effective.cuts.vision,
            "windowSeconds": effective.window_ms / 1000,
            "intervalSeconds": effective.interval_ms / 1000,
            "sampleIntervalSeconds": effective.interval_ms / 1000,
            "stage2Mode": p.mode.key(),
            "stage2Model": p.model.key(),
            "marqoGate": (p.marqo_gate * 100.0).round() / 100.0,
            "skinGate": (p.skin_gate * 100.0).round() / 100.0,
            "stage2PerMinute": p.per_minute,
            "keepLoadedSeconds": p.keep_loaded_ms / 1000,
            "backoffMarqoHits": p.backoff_marqo_hits,
            "ocrIntervalSeconds": p.ocr_interval_ms / 1000,
            "ocrTitleSeconds": p.ocr_title_ms / 1000,
            "windowCheckSeconds": p.window_check_ms / 1000,
            "suggestiveHead": p.suggestive_head,
            "logRegions": p.log_regions,
            "urgentNeedsTwo": p.confirm.urgent,
            "reviewNeedsTwo": p.confirm.review,
            "nextCaptureConfirms": p.confirm.next,
            "neutralOverrules": effective.cuts.neutral_overrules.is_some(),
            "neutralOverrulesFrom": effective.cuts.neutral_overrules,
            "headVeto": effective.head.veto,
        });
        body["minute"] = a.minute_stats.lock().unwrap().clone().unwrap_or(Value::Null);
        body["tuning"] = json!({
            "version": st.tuning.as_ref().map(|t| t.version_label().to_string()),
            "checkedAt": st.tuning_checked_at.map(iso),
            "note": *a.tuning_note.lock().unwrap(),
            "json": st.tuning.as_ref().and_then(|t| serde_json::to_string_pretty(t).ok()),
        });
        let notes = a.model_notes.lock().unwrap().clone();
        body["models"] = json!(
            Kind::ALL
                .iter()
                .map(|k| (k.slot(), k.title()))
                .chain([(head::SLOT, "Head (on Freepik)")])
                .map(|(slot, title)| {
                    let installed = st.models.get(slot);
                    json!({
                        "slot": slot,
                        "title": title,
                        "version": installed.map(|i| i.version.clone()),
                        "source": if installed.is_some() { "server" } else { "not checked" },
                        "note": notes.get(slot),
                    })
                })
                .collect::<Vec<_>>()
        );
        body["metered"] = json!(a.metered.load(Ordering::Relaxed));
    }
    if with_log {
        body["log"] = json!(log::tail(60));
    }
    Response::ok(body)
}

/// Resident memory from `/proc/self/status`, in MB to one decimal.
fn memory_mb() -> f64 {
    let kb = std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| s.lines().find(|l| l.starts_with("VmRSS:"))?.split_whitespace().nth(1)?.parse::<f64>().ok())
        .unwrap_or(0.0);
    (kb / 1024.0 * 10.0).round() / 10.0
}

/// Settings → Developer: changes the fields sent (`null` puts one back to the tuning's value) and keeps the rest.
fn set_developer(a: &Agent, body: &Option<Value>) -> Response {
    let Some(Value::Object(changes)) = body else { return Response::error(400, "invalid") };
    let mut st = a.state.lock().unwrap();
    let mut merged = serde_json::to_value(&st.developer).unwrap_or_else(|_| json!({}));
    for (k, v) in changes {
        merged[k] = v.clone();
    }
    let Ok(next) = serde_json::from_value::<Developer>(merged) else { return Response::error(400, "invalid") };
    let next = next.validated();
    if next != st.developer {
        log::line(format!("developer {}", serde_json::to_string(&next).unwrap_or_default()));
        st.developer = next;
        a.save_state(&st);
    }
    Response::ok(json!(st.developer))
}

/// Checks the server answers `/v1/info` and remembers it for the sign-in that follows.
fn choose_server(a: &Agent, body: &Option<Value>) -> Response {
    let (mode, url) = match str_field(body, "mode") {
        Some("managed") => (ServerMode::Managed, MANAGED_URL.to_string()),
        Some("selfHosted") => match str_field(body, "url").and_then(normalize_server_url) {
            Some(u) => (ServerMode::SelfHosted, u),
            None => return Response::error(400, "bad_url"),
        },
        _ => return Response::error(400, "invalid"),
    };
    let api = Api { base: &url, token: None, transport: &a.http };
    match api.info() {
        Ok(info) => {
            let server = ServerConfig { mode, base_url: url };
            *a.sign_in.lock().unwrap() =
                SignIn { server: Some(server.clone()), auth: Some(info.auth.clone()), ..Default::default() };
            Response::ok(json!({ "server": server, "auth": info.auth }))
        }
        Err(e) => api_error(e),
    }
}

/// Managed sign-in: PKCE here; Kotlin opens the returned WorkOS URL in a Custom Tab, and the server's redirect to
/// `sunshine://auth?code=…` comes back through `auth_callback`.
fn sign_in_browser(a: &Agent) -> Response {
    let mut s = a.sign_in.lock().unwrap();
    let Some(server) = s.server.clone() else { return Response::error(400, "no_server") };
    let verifier = pkce_verifier();
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    let url = api.workos_start_url(&pkce_challenge(&verifier), &a.device_info());
    s.verifier = Some(verifier);
    s.error = None;
    drop(s);
    log::line("auth-browser-url");
    Response::ok(json!({ "url": url }))
}

fn auth_callback(a: &Agent, url: &str) -> Response {
    let (server, verifier) = {
        let mut s = a.sign_in.lock().unwrap();
        (s.server.clone(), s.verifier.take())
    };
    let fail = |code: &str| {
        a.sign_in.lock().unwrap().error = Some(code.to_string());
        log::line(format!("auth-callback-failed {code}"));
        Response::error(400, code)
    };
    let (Some(server), Some(verifier)) = (server, verifier) else { return fail("no_sign_in") };
    if query_param(url, "error").is_some() {
        return fail("cancelled");
    }
    let Some(code) = query_param(url, "code") else { return fail("failed") };
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    match api.workos_token(&code, &verifier) {
        Ok(token) if a.finish_sign_in(server, token.clone()) => Response::ok(json!({})),
        Ok(_) => fail("failed"),
        Err(ApiError::Http { code: Some(c), .. }) => fail(&c),
        Err(_) => fail("failed"),
    }
}

/// Self-hosted: username and password, to sign in or create an account.
fn sign_in_password(a: &Agent, body: &Option<Value>, register: bool) -> Response {
    let Some(server) = a.sign_in.lock().unwrap().server.clone() else { return Response::error(400, "no_server") };
    let (Some(user), Some(pass)) = (str_field(body, "username"), str_field(body, "password")) else {
        return Response::error(400, "invalid");
    };
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    let device = a.device_info();
    let result = if register {
        let name = str_field(body, "name").unwrap_or(user);
        let email = str_field(body, "email").filter(|e| !e.trim().is_empty());
        api.register(user, pass, name, email, &device)
    } else {
        api.login(user, pass, &device)
    };
    match result {
        Ok(token) if a.finish_sign_in(server, token.clone()) => Response::ok(json!({})),
        Ok(_) => Response::error(500, "token_store_failed"),
        Err(e) => api_error(e),
    }
}

fn delete_account(a: &Agent) -> Response {
    let Some((base, token)) = a.creds() else { return Response::error(401, "unauthorized") };
    let api = Api { base: &base, token: Some(&token), transport: &a.http };
    match api.delete_account() {
        Ok(()) => {
            a.sign_out_local("account-deleted");
            Response::ok(json!({}))
        }
        Err(e) => api_error(e),
    }
}

fn proxy(a: &Agent, method: &str, path: &str, body: Option<Value>) -> Response {
    if !proxy_allowed(method, path) {
        return Response::error(403, "not_allowed");
    }
    if path == AGE_RULES {
        // Before the sign-in, so from the server it will go to. One from before the question takes everyone.
        let server = a.sign_in.lock().unwrap().server.as_ref().map_or(MANAGED_URL.to_string(), |s| s.base_url.clone());
        let api = Api { base: &server, token: None, transport: &a.http };
        return match api.raw_status(method, path, None) {
            Ok((200, data)) => Response::ok(serde_json::from_slice(&data).unwrap_or(Value::Null)),
            Ok((401 | 404, _)) => Response::ok(json!({ "teens": true })),
            Ok((status, _)) => Response::error(status, "http"),
            Err(e) => api_error(e),
        };
    }
    let Some((base, token)) = a.creds() else { return Response::error(401, "unauthorized") };
    let api = Api { base: &base, token: Some(&token), transport: &a.http };
    let bytes = body.map(|b| serde_json::to_vec(&b).unwrap_or_default());
    match api.raw_status(method, path, bytes.as_deref()) {
        Ok((401, _)) => {
            a.sign_in_lost();
            Response::error(401, "unauthorized")
        }
        Ok((status, data)) => {
            let body: Value = serde_json::from_slice(&data).unwrap_or(Value::Null);
            if (200..300).contains(&status) {
                if let Ok(s) = serde_json::from_value::<ServerSettings>(body.clone()) {
                    a.cache_settings(&s);
                } else if path == "/v1/test-mode" {
                    let mut st = a.state.lock().unwrap();
                    st.test_until = body.get("test_until").and_then(Value::as_str).map(String::from);
                    a.save_state(&st);
                }
            }
            if !(200..300).contains(&status) {
                log::line(format!("proxy {method} {path} status={status}"));
            }
            Response { status, body }
        }
        Err(e) => {
            log::line(format!("proxy {method} {path} failed {e:?}"));
            api_error(e)
        }
    }
}
