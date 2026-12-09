//! Platform-independent logic, unit-tested on any host with `cargo test`.

// Off Windows only the tests use some of this.
#![cfg_attr(not(windows), allow(dead_code))]

pub mod api;
pub mod confirm;
pub mod crypto;
pub mod dhash;
pub mod episodes;
pub mod evalset;
pub mod image;
pub mod model;
pub mod modelsync;
pub mod queue;
pub mod score;
pub mod seen;
pub mod slots;
pub mod state;
pub mod text;
pub mod time;
pub mod tuning;
pub mod vision;
