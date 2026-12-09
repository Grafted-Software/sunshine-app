#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() {
    soulair::win::main();
}

#[cfg(not(windows))]
fn main() {
    eprintln!("Sunshine for Windows only runs on Windows. Run `cargo test` here for the shared logic.");
}
