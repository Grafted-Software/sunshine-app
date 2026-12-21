//! Platform-independent logic, unit-tested on any host with `cargo test`.

// Off Windows only the tests use some of this.
#![cfg_attr(not(windows), allow(dead_code))]

pub mod api;
pub mod confirm;
pub mod crypto;
pub mod dhash;
pub mod episodes;
pub mod evalset;
pub mod flagged;
pub mod head;
pub mod image;
pub mod kind;
pub mod model;
pub mod modelsync;
// The model runner needs ONNX Runtime, which only the clients link: Windows here, Android from its own crate root.
#[cfg(windows)]
pub mod onnx;
pub mod queue;
pub mod scan;
pub mod score;
pub mod screen;
pub mod seen;
pub mod shield;
pub mod slots;
pub mod state;
pub mod text;
pub mod time;
pub mod tuning;
pub mod vision;
