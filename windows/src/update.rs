//! Automatic updates (Dec 14, 0.3.1). The agent reads `windows.json` from the website a few times a day, checks its
//! Ed25519 signature against the update key built in here, downloads the newer installer it names, checks its size
//! and SHA-256, and runs it silently (`win::agent::update_loop`). The installer stops this agent with
//! `--stop-for-update` (not reported as off) and starts the new one.
//!
//! The request is a plain GET with no token, device or install id. A feed that's missing, unsigned or older does
//! nothing, so blocking it leaves this version running and monitoring. The Mac app's Sparkle feed is signed with
//! the same key (`docs/UPDATES.md`; `scripts/publish-update.py` signs both).
//!
//! Not in `core`: Android compiles `core` and is updated by its store, so it doesn't need the signature code.

use std::io::Write;
use std::path::{Path, PathBuf};

use ed25519_dalek::{Signature, VerifyingKey};
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::core::api::Transport;

pub const FEED: &str = "https://freesunshine.app/updates/windows.json";
const FILES: &str = "https://freesunshine.app/updates/";

/// The update key's public half (`update-key.pub`, base64 `O0mSG0UbU8xfAzgrLH1yutCuH9SS2PlrRnzln4pOGUI=`), the same
/// key as the Mac app's `SUPublicEDKey`.
pub const PUBLIC_KEY: [u8; 32] = [
    0x3b, 0x49, 0x92, 0x1b, 0x45, 0x1b, 0x53, 0xcc, 0x5f, 0x03, 0x38, 0x2b, 0x2c, 0x7d, 0x72, 0xba, 0xd0, 0xae, 0x1f,
    0xd4, 0x92, 0xd8, 0xf9, 0x6b, 0x46, 0x7c, 0xe5, 0x9f, 0x8a, 0x4e, 0x19, 0x42,
];

/// Larger than any installer (about 100 MB with the models); a manifest naming more is refused.
pub const MAX_INSTALLER_BYTES: u64 = 500 * 1024 * 1024;

/// `windows.json`. `signature` is hex Ed25519 over `signed_text()`, which binds the version to the file's bytes.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct Manifest {
    pub version: String,
    pub file: String,
    pub sha256: String,
    pub bytes: u64,
    pub signature: String,
}

impl Manifest {
    pub fn signed_text(&self) -> String {
        format!("sunshine-update windows {} {} {} {}", self.version, self.file, self.sha256, self.bytes)
    }

    /// A version made of digits, dots, letters and `-`; the file named after it; a real SHA-256 and a sane size.
    fn valid(&self) -> bool {
        !self.version.is_empty()
            && self.version.len() <= 40
            && self.version.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
            && self.file == format!("SunshineSetup-{}.exe", self.version)
            && self.sha256.len() == 64
            && self.sha256.bytes().all(|b| b.is_ascii_hexdigit())
            && self.bytes > 0
            && self.bytes <= MAX_INSTALLER_BYTES
    }

    pub fn verify(&self, key: &[u8; 32]) -> bool {
        if !self.valid() {
            return false;
        }
        let (Some(sig), Ok(key)) = (unhex::<64>(&self.signature), VerifyingKey::from_bytes(key)) else {
            return false;
        };
        key.verify_strict(self.signed_text().as_bytes(), &Signature::from_bytes(&sig)).is_ok()
    }

    pub fn url(&self) -> String {
        format!("{FILES}{}", self.file)
    }
}

fn unhex<const N: usize>(s: &str) -> Option<[u8; N]> {
    if s.len() != N * 2 || !s.is_ascii() {
        return None;
    }
    let mut out = [0u8; N];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

/// Semantic-version order: `0.3.1` > `0.3.1-beta.2` > `0.3.1-beta.1` > `0.3.0`, and `0.3.10` > `0.3.9`.
pub fn newer(candidate: &str, current: &str) -> bool {
    compare(candidate, current) == std::cmp::Ordering::Greater
}

fn compare(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering::*;
    let split = |v: &str| -> (Vec<u64>, Option<String>) {
        let (core, pre) = match v.split_once('-') {
            Some((c, p)) => (c, Some(p.to_string())),
            None => (v, None),
        };
        (core.split('.').map(|n| n.parse().unwrap_or(0)).collect(), pre)
    };
    let ((mut ac, ap), (mut bc, bp)) = (split(a), split(b));
    let len = ac.len().max(bc.len());
    ac.resize(len, 0);
    bc.resize(len, 0);
    match ac.cmp(&bc) {
        Equal => {}
        other => return other,
    }
    match (ap, bp) {
        (None, None) => Equal,
        (None, Some(_)) => Greater,
        (Some(_), None) => Less,
        (Some(x), Some(y)) => {
            let (xs, ys): (Vec<&str>, Vec<&str>) = (x.split('.').collect(), y.split('.').collect());
            for (p, q) in xs.iter().zip(ys.iter()) {
                let o = match (p.parse::<u64>(), q.parse::<u64>()) {
                    (Ok(m), Ok(n)) => m.cmp(&n),
                    (Ok(_), Err(_)) => Less,
                    (Err(_), Ok(_)) => Greater,
                    _ => p.cmp(q),
                };
                if o != Equal {
                    return o;
                }
            }
            xs.len().cmp(&ys.len())
        }
    }
}

#[derive(Debug, PartialEq)]
pub enum Check {
    /// This version is the newest (or the feed has none).
    Current,
    /// A signed, newer installer.
    Newer(Manifest),
}

/// Reads the feed. A missing feed is `Current`; a feed that doesn't parse or isn't signed by the update key is an
/// error, so it shows in the log.
pub fn check(http: &dyn Transport, current: &str, key: &[u8; 32]) -> Result<Check, String> {
    let (status, body) = http.send("GET", FEED, None, None).map_err(|_| "no-response".to_string())?;
    if status == 404 {
        return Ok(Check::Current);
    }
    if !(200..300).contains(&status) {
        return Err(format!("status={status}"));
    }
    let m: Manifest = serde_json::from_slice(&body).map_err(|_| "bad-feed".to_string())?;
    if !m.verify(key) {
        return Err("bad-signature".into());
    }
    Ok(if newer(&m.version, current) { Check::Newer(m) } else { Check::Current })
}

/// Downloads the installer into `dir` (a `.part` file renamed once its size and SHA-256 match). One already there
/// and complete is reused.
pub fn download(http: &dyn Transport, m: &Manifest, dir: &Path) -> Result<PathBuf, String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("mkdir {e}"))?;
    let path = dir.join(&m.file);
    if file_matches(&path, m) {
        return Ok(path);
    }
    let part = dir.join(format!("{}.part", m.file));
    let mut out = std::fs::File::create(&part).map_err(|e| format!("create {e}"))?;
    let mut hash = Sha256::new();
    let mut size = 0u64;
    let mut failed = false;
    let status = http.download(&m.url(), None, &mut |chunk| {
        size += chunk.len() as u64;
        if size > m.bytes || out.write_all(chunk).is_err() {
            failed = true;
            return false;
        }
        hash.update(chunk);
        true
    });
    drop(out);
    let ok = matches!(status, Ok(s) if (200..300).contains(&s))
        && !failed
        && size == m.bytes
        && hex(&hash.finalize()) == m.sha256.to_ascii_lowercase();
    if !ok {
        let _ = std::fs::remove_file(&part);
        return Err(format!("download status={status:?} bytes={size}"));
    }
    std::fs::rename(&part, &path).map_err(|e| format!("rename {e}"))?;
    Ok(path)
}

fn file_matches(path: &Path, m: &Manifest) -> bool {
    let Ok(bytes) = std::fs::read(path) else { return false };
    bytes.len() as u64 == m.bytes && hex(&Sha256::digest(&bytes)) == m.sha256.to_ascii_lowercase()
}

/// Removes installers in `dir` other than `keep` (the one being installed, if any).
pub fn prune(dir: &Path, keep: Option<&str>) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if Some(name.as_str()) != keep && name.starts_with("SunshineSetup-") {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};
    use std::sync::Mutex;

    fn signed(key: &SigningKey, version: &str, body: &[u8]) -> Manifest {
        let mut m = Manifest {
            version: version.into(),
            file: format!("SunshineSetup-{version}.exe"),
            sha256: hex(&Sha256::digest(body)),
            bytes: body.len() as u64,
            signature: String::new(),
        };
        m.signature = hex(&key.sign(m.signed_text().as_bytes()).to_bytes());
        m
    }

    struct Fake {
        feed: Mutex<Option<(u16, Vec<u8>)>>,
        file: Vec<u8>,
        asked: Mutex<Vec<String>>,
    }

    impl Transport for Fake {
        fn send(&self, method: &str, url: &str, bearer: Option<&str>, _: Option<&[u8]>) -> Result<(u16, Vec<u8>), ()> {
            assert_eq!(method, "GET");
            assert!(bearer.is_none(), "update requests never carry a token");
            self.asked.lock().unwrap().push(url.to_string());
            if url == FEED {
                return self.feed.lock().unwrap().clone().ok_or(());
            }
            Ok((200, self.file.clone()))
        }
    }

    fn key() -> SigningKey {
        SigningKey::from_bytes(&[7u8; 32])
    }

    #[test]
    fn versions_order_like_semver() {
        assert!(newer("0.3.1", "0.1.0-beta.16"));
        assert!(newer("0.3.2", "0.3.1"));
        assert!(newer("0.3.10", "0.3.9"));
        assert!(newer("0.3.1", "0.3.1-beta.2"));
        assert!(newer("0.3.1-beta.10", "0.3.1-beta.9"));
        assert!(newer("1.0.0", "0.9.9"));
        assert!(!newer("0.3.1", "0.3.1"));
        assert!(!newer("0.3.0", "0.3.1"));
        assert!(!newer("0.1.0-beta.16", "0.3.1"));
    }

    #[test]
    fn only_the_update_key_signs() {
        let k = key();
        let pubkey = k.verifying_key().to_bytes();
        let m = signed(&k, "0.3.2", b"installer");
        assert!(m.verify(&pubkey));
        assert!(!m.verify(&PUBLIC_KEY), "a test key isn't the real key");
        for tamper in [
            Manifest { version: "0.9.9".into(), ..m.clone() },
            Manifest { sha256: "0".repeat(64), ..m.clone() },
            Manifest { bytes: 1, ..m.clone() },
            Manifest { file: "evil.exe".into(), ..m.clone() },
            Manifest { signature: "00".repeat(64), ..m.clone() },
            Manifest { signature: "zz".into(), ..m.clone() },
        ] {
            assert!(!tamper.verify(&pubkey), "{tamper:?}");
        }
    }

    /// A manifest `scripts/publish-update.py` signed with the real update key (for a 16-byte test file) verifies,
    /// so the script and the app agree on the signed text.
    #[test]
    fn the_publish_script_signs_what_the_app_checks() {
        let m = Manifest {
            version: "0.0.1-test".into(),
            file: "SunshineSetup-0.0.1-test.exe".into(),
            sha256: "8bdf5290c1a2874a18e65a255615f69bb5a88bc4a90752ccbfa0e9cc6eac9bc1".into(),
            bytes: 16,
            signature:
                "4534a19d421248c03ea947900632d84273be94f778f818255525efced835dc76292ea0d7085c2f2b5a4c2ca576963468c5\
                        42165d91fe741cb94be59fd27d1604"
                    .into(),
        };
        assert!(m.verify(&PUBLIC_KEY));
        assert!(!Manifest { bytes: 17, ..m }.verify(&PUBLIC_KEY));
    }

    #[test]
    fn check_finds_a_signed_newer_version_only() {
        let k = key();
        let pubkey = k.verifying_key().to_bytes();
        let m = signed(&k, "0.3.2", b"installer");
        let fake =
            |feed: Option<(u16, Vec<u8>)>| Fake { feed: Mutex::new(feed), file: vec![], asked: Mutex::new(vec![]) };
        let json = serde_json::to_vec(&serde_json::json!({
            "version": m.version, "file": m.file, "sha256": m.sha256, "bytes": m.bytes, "signature": m.signature
        }))
        .unwrap();
        assert_eq!(check(&fake(Some((200, json.clone()))), "0.3.1", &pubkey), Ok(Check::Newer(m.clone())));
        assert_eq!(check(&fake(Some((200, json.clone()))), "0.3.2", &pubkey), Ok(Check::Current));
        assert_eq!(check(&fake(Some((404, vec![]))), "0.3.1", &pubkey), Ok(Check::Current));
        assert_eq!(check(&fake(Some((200, json))), "0.3.1", &PUBLIC_KEY), Err("bad-signature".into()));
        assert_eq!(check(&fake(Some((200, b"<html>".to_vec()))), "0.3.1", &pubkey), Err("bad-feed".into()));
        assert_eq!(check(&fake(None), "0.3.1", &pubkey), Err("no-response".into()));
    }

    #[test]
    fn download_keeps_only_a_matching_file() {
        let k = key();
        let dir = std::env::temp_dir().join(format!("sunshine-update-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let m = signed(&k, "0.3.2", b"installer");
        let good = Fake { feed: Mutex::new(None), file: b"installer".to_vec(), asked: Mutex::new(vec![]) };
        let path = download(&good, &m, &dir).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"installer");
        assert_eq!(good.asked.lock().unwrap().as_slice(), ["https://freesunshine.app/updates/SunshineSetup-0.3.2.exe"]);
        // Already there and complete: no second download.
        assert_eq!(download(&good, &m, &dir).unwrap(), path);
        assert_eq!(good.asked.lock().unwrap().len(), 1);

        std::fs::remove_file(&path).unwrap();
        let bad = Fake { feed: Mutex::new(None), file: b"installer!".to_vec(), asked: Mutex::new(vec![]) };
        assert!(download(&bad, &m, &dir).is_err());
        let swapped = Fake { feed: Mutex::new(None), file: b"instalxer".to_vec(), asked: Mutex::new(vec![]) };
        assert!(download(&swapped, &m, &dir).is_err());
        assert!(!path.exists());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0, "no .part left behind");

        std::fs::write(dir.join("SunshineSetup-0.3.0.exe"), b"old").unwrap();
        std::fs::write(dir.join("SunshineSetup-0.3.2.exe"), b"new").unwrap();
        prune(&dir, Some("SunshineSetup-0.3.2.exe"));
        let left: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name()).collect();
        assert_eq!(left, ["SunshineSetup-0.3.2.exe"]);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
