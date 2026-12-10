//! The device token, encrypted with DPAPI for the current Windows user (`%LOCALAPPDATA%\Sunshine\token.bin`).

use windows::Win32::Foundation::{HLOCAL, LocalFree};
use windows::Win32::Security::Cryptography::*;

use super::system::data_dir;

const ENTROPY: &[u8] = b"soulair-device-token";

fn blob(b: &[u8]) -> CRYPT_INTEGER_BLOB {
    CRYPT_INTEGER_BLOB { cbData: b.len() as u32, pbData: b.as_ptr() as *mut u8 }
}

fn take(out: CRYPT_INTEGER_BLOB) -> Vec<u8> {
    unsafe {
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        let _ = LocalFree(Some(HLOCAL(out.pbData as *mut core::ffi::c_void)));
        v
    }
}

pub fn token() -> Option<String> {
    let sealed = std::fs::read(data_dir().join("token.bin")).ok()?;
    let mut out = CRYPT_INTEGER_BLOB::default();
    unsafe {
        CryptUnprotectData(&blob(&sealed), None, Some(&blob(ENTROPY)), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out)
            .ok()?;
    }
    String::from_utf8(take(out)).ok()
}

/// `None` deletes it (sign-out).
pub fn set_token(token: Option<&str>) -> bool {
    let path = data_dir().join("token.bin");
    let Some(token) = token else {
        return std::fs::remove_file(path).is_ok();
    };
    let mut out = CRYPT_INTEGER_BLOB::default();
    unsafe {
        if CryptProtectData(
            &blob(token.as_bytes()),
            None,
            Some(&blob(ENTROPY)),
            None,
            None,
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut out,
        )
        .is_err()
        {
            return false;
        }
    }
    let sealed = take(out);
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, sealed).and_then(|_| std::fs::rename(&tmp, &path)).is_ok()
}
