//! A small rotating log in the data directory, for Diagnostics. Never write titles, OCR text or pixels here.

use std::io::Write;
use std::sync::Mutex;

use crate::core::time::{iso, now_ms};

const MAX_BYTES: u64 = 256 * 1024;
static LOCK: Mutex<()> = Mutex::new(());

pub fn line(msg: impl AsRef<str>) {
    let _g = LOCK.lock();
    let path = super::system::data_dir().join("sunshine.log");
    if std::fs::metadata(&path).map(|m| m.len() > MAX_BYTES).unwrap_or(false) {
        let _ = std::fs::rename(&path, path.with_extension("log.1"));
    }
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&path) {
        let _ = writeln!(f, "{} [{}] {}", iso(now_ms()), std::process::id(), msg.as_ref());
    }
}

/// The last `n` lines, for the Diagnostics card.
pub fn tail(n: usize) -> Vec<String> {
    let text = std::fs::read_to_string(super::system::data_dir().join("sunshine.log")).unwrap_or_default();
    let lines: Vec<&str> = text.lines().collect();
    lines[lines.len().saturating_sub(n)..].iter().map(|s| s.to_string()).collect()
}
