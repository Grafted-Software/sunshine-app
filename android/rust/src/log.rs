//! A small rotating log in the app's private files, for Diagnostics and the Console log page. As on Windows: never
//! write screen text, titles or pixels here.

use std::io::Write;
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

use crate::core::time::{iso, now_ms};

const MAX_BYTES: u64 = 256 * 1024;
static LOCK: Mutex<()> = Mutex::new(());
static DIR: OnceLock<PathBuf> = OnceLock::new();

/// Where the log goes; set once by `agent::start`.
pub fn set_dir(dir: PathBuf) {
    let _ = DIR.set(dir);
}

fn path() -> Option<PathBuf> {
    DIR.get().map(|d| d.join("sunshine.log"))
}

pub fn line(msg: impl AsRef<str>) {
    let Some(path) = path() else { return };
    let _g = LOCK.lock();
    if std::fs::metadata(&path).map(|m| m.len() > MAX_BYTES).unwrap_or(false) {
        let _ = std::fs::rename(&path, path.with_extension("log.1"));
    }
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&path) {
        let _ = writeln!(f, "{} {}", iso(now_ms()), msg.as_ref());
    }
}

/// The last `n` lines, for the Diagnostics page.
pub fn tail(n: usize) -> Vec<String> {
    let text = path().and_then(|p| std::fs::read_to_string(p).ok()).unwrap_or_default();
    let lines: Vec<&str> = text.lines().collect();
    lines[lines.len().saturating_sub(n)..].iter().map(|s| s.to_string()).collect()
}
