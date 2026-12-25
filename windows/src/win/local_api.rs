//! What the settings window and the sign-in hand-off can ask the agent: `/local/*` commands, plus an allowlisted proxy
//! to the server (`/v1/*`) that adds the token, so the token never reaches the page.

use serde_json::{Value, json};

use crate::core::api::{AGE_RULES, Api, ApiError, proxy_allowed, query_param};
use crate::core::crypto::{pkce_challenge, pkce_verifier};
use crate::core::head;
use crate::core::model::ServerSettings;
use crate::core::state::{Developer, MANAGED_URL, ServerConfig, ServerMode, State, normalize_server_url};
use crate::core::time::iso;
use crate::core::tuning::Effective;

use super::agent::{REPORTS_ASKS, agent, open_settings};
use super::ipc::{Request, Response};
use super::models::Kind;
use super::{log, system};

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

pub fn handle(req: Request) -> Response {
    let (path, query) = req.path.split_once('?').unwrap_or((req.path.as_str(), ""));
    match (req.method.as_str(), path) {
        ("GET", "/local/status") => status(query.contains("log=1"), query.contains("dev=1")),
        ("POST", "/local/server") => choose_server(&req.body),
        ("POST", "/local/signin/browser") => sign_in_browser(),
        ("POST", "/local/signin/password") => sign_in_password(&req.body, false),
        ("POST", "/local/register") => sign_in_password(&req.body, true),
        ("POST", "/local/auth-callback") => auth_callback(str_field(&req.body, "url").unwrap_or_default()),
        ("POST", "/local/onboarding-complete") => {
            let a = agent();
            let mut st = a.state.lock().unwrap();
            st.onboarding_complete = true;
            a.save_state(&st);
            Response::ok(json!({}))
        }
        ("POST", "/local/signout") => {
            agent().sign_out_reported();
            Response::ok(json!({}))
        }
        ("POST", "/local/delete-account") => delete_account(),
        // From the uninstaller (`Sunshine.exe --uninstall`): uninstalling is a deliberate "off", reported like Quit.
        ("POST", "/local/uninstall") => {
            let a = agent();
            a.report_off("uninstall");
            a.request_exit();
            Response::ok(json!({}))
        }
        // From the installer before it replaces files (`--stop-for-update`); it starts the new agent straight after.
        // ponytail: as silent as ending the process in Task Manager; the server-side "hasn't reported" issue
        // (roadmap) is what catches a stop that never comes back.
        ("POST", "/local/stop-for-update") => {
            let a = agent();
            a.flush_now(true, "update");
            log::line("agent-stop-for-update");
            a.request_exit();
            Response::ok(json!({}))
        }
        ("PUT", "/local/auto-update") => set_auto_update(&req.body),
        ("PUT", "/local/shield") => set_shield(&req.body),
        ("PUT", "/local/developer") if dev_build() => set_developer(&req.body),
        ("POST", "/local/developer/reset-tuning") if dev_build() => {
            let a = agent();
            let mut st = a.state.lock().unwrap();
            // Tuning only; the metered-downloads switch isn't detection tuning (as iOS keeps its cellular one).
            st.developer = Developer {
                metered_downloads: st.developer.metered_downloads,
                upload_flagged: st.developer.upload_flagged,
                ..Default::default()
            };
            a.save_state(&st);
            log::line("developer-reset-tuning");
            Response::ok(json!({}))
        }
        // Network work runs off the pipe thread: the settings window waits on each request, so it returns at once and
        // the page follows the result through the status poll (`tuning.note`, `models[].note`).
        ("POST", "/local/tuning/sync") if dev_build() => {
            std::thread::spawn(|| {
                agent().sync_now();
            });
            Response::ok(json!({}))
        }
        ("POST", "/local/models/check") if dev_build() => {
            std::thread::spawn(|| agent().check_models());
            Response::ok(json!({}))
        }
        ("POST", "/local/models/delete") if dev_build() => match str_field(&req.body, "slot") {
            Some(slot) if slot == head::SLOT || Kind::ALL.iter().any(|k| k.slot() == slot) => {
                Response::ok(json!({ "deleted": agent().delete_model(slot) }))
            }
            _ => Response::error(400, "invalid"),
        },
        // Developer → Raise Sunshine Shield now: a test cover, which marks nothing and sends nothing.
        ("POST", "/local/shield/test") if dev_build() => {
            agent().raise_shield_test();
            log::line("developer-shield-test");
            Response::ok(json!({}))
        }
        ("POST", "/local/episodes/reset") if dev_build() => {
            agent().reset_episodes.store(true, std::sync::atomic::Ordering::Relaxed);
            log::line("developer-reset-episodes");
            Response::ok(json!({}))
        }
        ("POST", "/local/reset") if dev_build() => {
            let a = agent();
            a.sign_out_reported();
            *a.sign_in.lock().unwrap() = Default::default();
            // Never hold `state` while taking `sign_in`: `status` takes them the other way round.
            let fresh = State::default();
            a.save_state(&fresh);
            *a.state.lock().unwrap() = fresh;
            log::line("developer-reset");
            Response::ok(json!({}))
        }
        (m, p) if p.starts_with("/v1/") => proxy(m, p, req.body),
        _ => Response::error(404, "not_found"),
    }
}

/// Pre-release builds (a version with a `-` suffix, or any 0.x beta from 0.3.1) show the Developer card, like
/// TestFlight builds on iOS.
pub fn dev_build() -> bool {
    let v = env!("CARGO_PKG_VERSION");
    v.contains('-') || v.starts_with("0.")
}

/// `dev`: the Developer page's extras (tuning JSON, models, a metered-connection query), only while it's open.
fn status(with_log: bool, dev: bool) -> Response {
    let a = agent();
    let st = a.state.lock().unwrap().clone();
    let sign_in = a.sign_in.lock().unwrap();
    let (ws, private) = system::memory_mb();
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
        "paused": a.pause_reason(),
        "capturing": a.capturing(),
        "stats": *a.stats.lock().unwrap(),
        "testMode": a.test_mode(),
        "testUntil": st.test_until,
        "thresholds": st.thresholds,
        "queue": a.queue.lock().unwrap().len(),
        "sync": *a.sync_info.lock().unwrap(),
        "memory": { "workingSetMb": (ws * 10.0).round() / 10.0, "privateMb": (private * 10.0).round() / 10.0 },
        "os": a.os,
        "device": system::device_name(),
        // Clicks on the review notification so far: an open window goes to Reports when this goes up.
        // Settings → Automatic updates (Windows only: the Android shell leaves it out, so the card hides).
        "autoUpdate": !st.updates_off,
        // Settings → Sunshine Shield (Windows only for now: the Android shell leaves it out, so the card hides).
        "shield": st.shield,
        "reportsAsk": REPORTS_ASKS.load(std::sync::atomic::Ordering::Relaxed),
    });
    if dev_build() {
        // Small, and the Sensitivity card shows an override.
        body["developer"] = json!(st.developer);
    }
    if dev_build() && dev {
        let effective = Effective::new(st.tuning.as_ref(), st.thresholds, &st.developer);
        let notes = a.model_notes.lock().unwrap().clone();
        let p = effective.pipeline;
        body["effective"] = json!({
            "thresholds": effective.cuts.thresholds,
            "suggestive": effective.cuts.suggestive,
            "soulairVision": effective.cuts.vision,
            "windowSeconds": effective.window_ms / 1000,
            "intervalSeconds": effective.interval_ms / 1000,
            // The Developer page reads each setting under its override's name.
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
            // Freepik's neutral rule (beta.11) under its overrides' names; with MobileNet it's off whatever is set.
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
                        "source": match installed {
                            Some(i) if !i.file.is_empty() => "server",
                            Some(_) => "installer",
                            None => "not checked",
                        },
                        "note": notes.get(slot),
                    })
                })
                .collect::<Vec<_>>()
        );
        body["metered"] = json!(system::metered());
    }
    if with_log {
        body["log"] = json!(log::tail(60));
    }
    Response::ok(body)
}

/// Settings → Developer: changes the fields sent (`null` puts one back to the tuning's value) and keeps the rest.
/// Settings → Automatic updates: `{ "on": bool }`.
fn set_auto_update(body: &Option<Value>) -> Response {
    let Some(on) = body.as_ref().and_then(|b| b.get("on")).and_then(Value::as_bool) else {
        return Response::error(400, "invalid");
    };
    let a = agent();
    let mut st = a.state.lock().unwrap();
    if st.updates_off == on {
        st.updates_off = !on;
        a.save_state(&st);
        log::line(format!("auto-update {}", if on { "on" } else { "off" }));
    }
    Response::ok(json!({ "autoUpdate": on }))
}

/// Settings → Sunshine Shield: `{ "on": bool }`.
fn set_shield(body: &Option<Value>) -> Response {
    let Some(on) = body.as_ref().and_then(|b| b.get("on")).and_then(Value::as_bool) else {
        return Response::error(400, "invalid");
    };
    let a = agent();
    let mut st = a.state.lock().unwrap();
    if st.shield != on {
        st.shield = on;
        a.save_state(&st);
        log::line(format!("shield {}", if on { "on" } else { "off" }));
    }
    Response::ok(json!({ "shield": on }))
}

fn set_developer(body: &Option<Value>) -> Response {
    let Some(Value::Object(changes)) = body else { return Response::error(400, "invalid") };
    let a = agent();
    let mut st = a.state.lock().unwrap();
    let mut merged = serde_json::to_value(&st.developer).unwrap_or_else(|_| json!({}));
    for (k, v) in changes {
        merged[k] = v.clone();
    }
    let Ok(next) = serde_json::from_value::<Developer>(merged) else { return Response::error(400, "invalid") };
    let next = next.validated();
    if next != st.developer {
        log::line(format!("developer {}", serde_json::to_string(&next).unwrap_or_default()));
        // A newly chosen closer-look model may not be on this PC yet (MobileNet isn't in the installer).
        let model_changed = next.stage2_model != st.developer.stage2_model;
        st.developer = next;
        a.save_state(&st);
        if model_changed {
            std::thread::spawn(|| agent().check_models());
        }
    }
    Response::ok(json!(st.developer))
}

/// Checks the server answers `/v1/info` and remembers it for the sign-in that follows.
fn choose_server(body: &Option<Value>) -> Response {
    let a = agent();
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
            *a.sign_in.lock().unwrap() = super::agent::SignIn {
                server: Some(server.clone()),
                auth: Some(info.auth.clone()),
                ..Default::default()
            };
            Response::ok(json!({ "server": server, "auth": info.auth }))
        }
        Err(e) => api_error(e),
    }
}

/// Managed sign-in: PKCE here; the settings process opens the returned WorkOS URL in the default browser (it has the
/// foreground right the background agent lacks), and the server's redirect to `sunshine://auth?code=…` comes back
/// through `auth_callback`.
fn sign_in_browser() -> Response {
    let a = agent();
    let mut s = a.sign_in.lock().unwrap();
    let Some(server) = s.server.clone() else { return Response::error(400, "no_server") };
    let verifier = pkce_verifier();
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    let url = api.workos_start_url(&pkce_challenge(&verifier), &a.device());
    s.verifier = Some(verifier);
    s.error = None;
    drop(s);
    log::line("auth-browser-url");
    Response::ok(json!({ "url": url }))
}

fn auth_callback(url: &str) -> Response {
    let a = agent();
    let (server, verifier) = {
        let mut s = a.sign_in.lock().unwrap();
        (s.server.clone(), s.verifier.take())
    };
    let fail = |code: &str| {
        a.sign_in.lock().unwrap().error = Some(code.to_string());
        log::line(format!("auth-callback-failed {code}"));
        open_settings();
        Response::error(400, code)
    };
    let (Some(server), Some(verifier)) = (server, verifier) else { return fail("no_sign_in") };
    if query_param(url, "error").is_some() {
        return fail("cancelled");
    }
    let Some(code) = query_param(url, "code") else { return fail("failed") };
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    match api.workos_token(&code, &verifier) {
        Ok(token) => {
            if !a.finish_sign_in(server, token) {
                return fail("failed");
            }
            open_settings();
            Response::ok(json!({}))
        }
        Err(ApiError::Http { code: Some(c), .. }) => fail(&c),
        Err(_) => fail("failed"),
    }
}

/// Self-hosted: username and password, to sign in or create an account.
fn sign_in_password(body: &Option<Value>, register: bool) -> Response {
    let a = agent();
    let Some(server) = a.sign_in.lock().unwrap().server.clone() else { return Response::error(400, "no_server") };
    let (Some(user), Some(pass)) = (str_field(body, "username"), str_field(body, "password")) else {
        return Response::error(400, "invalid");
    };
    let api = Api { base: &server.base_url, token: None, transport: &a.http };
    let device = a.device();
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

fn delete_account() -> Response {
    let a = agent();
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

fn proxy(method: &str, path: &str, body: Option<Value>) -> Response {
    if !proxy_allowed(method, path) {
        return Response::error(403, "not_allowed");
    }
    let a = agent();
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
            // The token was revoked (e.g. this device removed from another one).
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
                a.wake_scanner();
            }
            Response { status, body }
        }
        Err(e) => api_error(e),
    }
}
