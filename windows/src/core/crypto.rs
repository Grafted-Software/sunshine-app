//! PKCE for the WorkOS sign-in, and the stable install ID.

use sha2::{Digest, Sha256};

pub fn b64url(bytes: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..=c.len() {
            out.push(A[(n >> (18 - 6 * i) & 63) as usize] as char);
        }
    }
    out
}

/// 32 random bytes from the OS CSPRNG, base64url: 43 characters, as the server expects.
pub fn pkce_verifier() -> String {
    let mut b = [0u8; 32];
    getrandom::fill(&mut b).expect("OS random source");
    b64url(&b)
}

pub fn pkce_challenge(verifier: &str) -> String {
    b64url(&Sha256::digest(verifier.as_bytes()))
}

/// Stable per machine and Windows user, so a reinstall reuses the server's device row (like the iOS keychain ID) but
/// two Windows users on one PC never share one. 32 hex characters, which fits the server's `[A-Za-z0-9-]{8,64}`.
pub fn install_id(machine_guid: &str, user_sid: &str) -> String {
    let h = Sha256::digest(format!("soulair:{machine_guid}:{user_sid}").as_bytes());
    h[..16].iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rfc7636_example() {
        // RFC 7636 appendix B.
        assert_eq!(
            pkce_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
        assert_eq!(pkce_verifier().len(), 43);
        assert_eq!(b64url(b"f"), "Zg");
        assert_eq!(b64url(b"fo"), "Zm8");
        assert_eq!(b64url(b"foo"), "Zm9v");
    }

    #[test]
    fn install_id_is_stable() {
        assert_eq!(install_id("m", "u"), install_id("m", "u"));
        assert_ne!(install_id("m", "u"), install_id("m", "v"));
        assert_eq!(install_id("m", "u").len(), 32);
    }
}
