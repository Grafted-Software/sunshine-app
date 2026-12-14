//! Sunshine for Windows. `core` is platform-independent and tested on any host; `win` is the Windows client.
//! The library exists so the exe and the dev examples share code; nothing outside this crate uses it, so the
//! public-API conventions below don't apply.
#![allow(clippy::new_without_default, clippy::len_without_is_empty, clippy::result_unit_err)]

pub mod core;
pub mod update;
#[cfg(windows)]
pub mod win;
