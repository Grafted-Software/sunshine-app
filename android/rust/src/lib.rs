//! Sunshine for Android: the native library Kotlin loads (`libsunshine.so`).
//!
//! `core` is the Windows client's platform-independent code, compiled from `windows/src/core` by path, so both clients
//! score, confirm, group and sync with the same code (the parity rule in `CLAUDE.md`). `agent` holds the signed-in
//! state and the sync thread, `local_api` answers the settings page (`windows/ui`, shown in a WebView), and `jni_api`
//! is the whole surface Kotlin calls.
#![allow(clippy::new_without_default, clippy::result_unit_err, clippy::len_without_is_empty)]

#[path = "../../../windows/src/core/mod.rs"]
pub mod core;
/// The model runner (`core::onnx` on Windows), with ONNX Runtime from the onnxruntime-android package.
#[path = "../../../windows/src/core/onnx.rs"]
pub mod onnx;

pub mod agent;
pub mod http;
mod jni_api;
pub mod local_api;
pub mod log;
pub mod monitor;
