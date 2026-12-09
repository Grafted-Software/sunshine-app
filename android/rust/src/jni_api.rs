//! The JNI surface, `com.graftedsoftware.sunshine.Native`. Strings in, a JSON string out; only a screenshot's pixels
//! cross otherwise.

use std::sync::atomic::Ordering;

use jni::JNIEnv;
use jni::objects::{JByteBuffer, JClass, JString};
use jni::sys::{jint, jstring};
use serde_json::{Value, json};

use crate::agent::{self, Device};
use crate::{local_api, monitor};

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

/// `Native.monitor(event, arg)`, from the accessibility service and the app: `on` and `off` (the service connected or
/// was turned off; these block for the network), `screen-off` (stop looking until it's back), `metered` (`1` or `0`),
/// and `plan` (`arg` is `1` with Battery Saver on). Returns when to take the next screenshot:
/// `{"scan": bool, "delayMs": n}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_graftedsoftware_sunshine_Native_monitor(
    mut env: JNIEnv,
    _: JClass,
    event: JString,
    arg: JString,
) -> jstring {
    let (event, arg) = (string(&mut env, &event), string(&mut env, &arg));
    let a = agent::agent();
    match event.as_str() {
        "on" => a.service_on(),
        "off" => {
            monitor::release("service off");
            a.service_off();
        }
        "screen-off" => monitor::release("screen off"),
        "metered" => {
            let metered = arg == "1";
            if a.metered.swap(metered, Ordering::Relaxed) && !metered {
                // Back on Wi-Fi: a model download that waited goes now.
                a.request_flush("unmetered");
            }
        }
        _ => {}
    }
    let out = monitor::plan(arg == "1" && event == "plan").to_string();
    env.new_string(out).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}

/// `Native.scan(pixels, width, height, rowStride, info)`: one tick on a screenshot. `pixels` is a direct buffer of
/// RGBA_8888 rows (`Bitmap.copyPixelsToBuffer`), or `null` when the screen couldn't be seen (a secure window). `info`
/// is `monitor::Info` as JSON. Runs the models, so Kotlin calls it off the main thread. Returns
/// `{"warn": null|false|true, "review": bool, "scan": bool, "delayMs": n}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_graftedsoftware_sunshine_Native_scan(
    mut env: JNIEnv,
    _: JClass,
    pixels: JByteBuffer,
    width: jint,
    height: jint,
    row_stride: jint,
    info: JString,
) -> jstring {
    let info: monitor::Info = serde_json::from_str(&string(&mut env, &info)).unwrap_or_default();
    let pixels = if pixels.is_null() { None } else { bgra(&env, &pixels, width, height, row_stride) };
    let out = monitor::scan(monitor::Shot { pixels, info }).to_string();
    env.new_string(out).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}

/// RGBA rows with a stride to tightly packed BGRA, as Windows' readback is.
fn bgra(env: &JNIEnv, buffer: &JByteBuffer, width: jint, height: jint, stride: jint) -> Option<(Vec<u8>, u32, u32)> {
    let (w, h, stride) = (usize::try_from(width).ok()?, usize::try_from(height).ok()?, usize::try_from(stride).ok()?);
    if w == 0 || h == 0 || stride < w * 4 {
        return None;
    }
    let ptr = env.get_direct_buffer_address(buffer).ok()?;
    let len = env.get_direct_buffer_capacity(buffer).ok()?;
    if len < stride * (h - 1) + w * 4 {
        return None;
    }
    // SAFETY: a direct buffer of `len` bytes that Kotlin keeps alive and leaves alone for this call.
    let src = unsafe { std::slice::from_raw_parts(ptr, len) };
    let mut out = Vec::with_capacity(w * h * 4);
    for row in src.chunks(stride).take(h) {
        for px in row[..w * 4].as_chunks::<4>().0 {
            out.extend_from_slice(&[px[2], px[1], px[0], px[3]]);
        }
    }
    Some((out, w as u32, h as u32))
}
