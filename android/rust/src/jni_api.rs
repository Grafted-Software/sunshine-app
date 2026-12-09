//! The JNI surface, `com.graftedsoftware.sunshine.Native`. Strings in, a JSON string out; nothing else crosses.

use jni::JNIEnv;
use jni::objects::{JClass, JString};
use jni::sys::jstring;
use serde_json::{Value, json};

use crate::agent::{self, Device};
use crate::local_api;

fn string(env: &mut JNIEnv, s: &JString) -> String {
    if s.is_null() {
        return String::new();
    }
    env.get_string(s).map(Into::into).unwrap_or_default()
}

/// `Native.start(dataDir, deviceName, os, androidId, tz)`: loads the state and starts the sync thread.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_graftedsoftware_sunshine_Native_start(
    mut env: JNIEnv,
    _: JClass,
    data_dir: JString,
    name: JString,
    os: JString,
    android_id: JString,
    tz: JString,
) {
    let device = Device {
        data_dir: string(&mut env, &data_dir).into(),
        name: string(&mut env, &name),
        os: string(&mut env, &os),
        android_id: string(&mut env, &android_id),
        tz: string(&mut env, &tz),
    };
    agent::start(device);
}

/// `Native.handle(method, path, body)`: one request from the settings page. Returns `{"status": n, "body": …}`.
/// Blocks for network calls, so Kotlin calls it off the main thread.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_graftedsoftware_sunshine_Native_handle(
    mut env: JNIEnv,
    _: JClass,
    method: JString,
    path: JString,
    body: JString,
) -> jstring {
    let method = string(&mut env, &method);
    let path = string(&mut env, &path);
    let body = string(&mut env, &body);
    let body: Option<Value> = if body.is_empty() { None } else { serde_json::from_str(&body).ok() };
    let r = local_api::handle(&method, &path, body);
    let out = json!({ "status": r.status, "body": r.body }).to_string();
    env.new_string(out).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}

/// `Native.event(name)`: something the phone noticed. `foreground` asks for a sync.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_graftedsoftware_sunshine_Native_event(mut env: JNIEnv, _: JClass, name: JString) {
    if string(&mut env, &name) == "foreground" {
        agent::agent().request_flush("foreground");
    }
}
