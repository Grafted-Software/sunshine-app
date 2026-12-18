// Puts the app icon (assets/app-icon.ico, made from assets/app-icon.png) into Sunshine.exe, so Explorer, the taskbar
// and Task Manager show it. Only on a Windows host: `rc.exe` comes from the Windows SDK, and the Linux
// `cargo check --target x86_64-pc-windows-msvc` has no resource compiler.
fn main() {
    println!("cargo:rerun-if-changed=assets/app-icon.ico");
    if cfg!(windows) && std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        let mut res = winresource::WindowsResource::new();
        res.set_icon("assets/app-icon.ico");
        if let Err(e) = res.compile() {
            panic!("couldn't embed the app icon: {e}");
        }
    }
}
