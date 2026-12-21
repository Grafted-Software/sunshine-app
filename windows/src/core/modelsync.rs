//! The image models from the server, as iOS gets its stage 2 model: `GET /v1/model?slot=` describes a slot's current
//! model (`{name, version, url, sha256, bytes}`), and `GET /v1/model/<key>` streams it. Windows' slots hold plain ONNX
//! files (`win-marqo`, `win-freepik`), so a model update needs an upload, not an installer. The installer's copies are
//! the fallback until a download has been checked, and a model is only trusted once its size and SHA-256 match what
//! the server said.

use std::io::Write;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use super::api::{Api, ApiError};
use super::head;
use super::kind::Kind;

/// Larger than any model the client runs (Freepik int8 is ~102 MB); a manifest naming more is refused.
pub const MAX_MODEL_BYTES: u64 = 400 * 1024 * 1024;

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct ModelInfo {
    pub name: String,
    pub version: String,
    pub url: String,
    pub sha256: String,
    pub bytes: u64,
}

/// A model on disk this client has checked: a download in the models folder, or the installer's copy (`file` empty).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Installed {
    pub version: String,
    pub sha256: String,
    /// File name in the downloads folder; empty for the installer's copy.
    pub file: String,
}

#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// The server has no model in this slot (404): keep what's installed.
    NoModel,
    /// What's installed is the server's model.
    Current,
    /// Not downloaded now (a metered connection); asked again next time.
    Deferred,
    Installed(Installed),
}

fn plain(s: &str, max: usize, extra: &[char]) -> bool {
    !s.is_empty() && s.len() <= max && s.chars().all(|c| c.is_ascii_alphanumeric() || extra.contains(&c))
}

impl ModelInfo {
    /// Only names that make a safe file name, a real SHA-256 and a sane size.
    fn valid(&self) -> bool {
        plain(&self.name, 60, &['-', '_'])
            && plain(&self.version, 40, &['-', '_', '.'])
            && self.sha256.len() == 64
            && self.sha256.bytes().all(|b| b.is_ascii_hexdigit())
            && self.bytes > 0
            && self.bytes <= MAX_MODEL_BYTES
            && self.key().is_some()
    }

    /// The bundle's key: the last segment of `url`. It's fetched from the signed-in server's own `v1/model/<key>`
    /// rather than `url`, whose host is the server's public URL and may not be the one this PC reaches it by.
    fn key(&self) -> Option<&str> {
        let key = self.url.rsplit_once("/v1/model/")?.1;
        plain(key, 120, &['-', '_', '.']).then_some(key)
    }

    pub fn file_name(&self, slot: &str) -> String {
        let extension = if slot == head::SLOT { "head" } else { "onnx" };
        format!("{}-{}.{extension}", self.name, self.version)
    }
}

impl Api<'_> {
    /// `GET /v1/model?slot=`; `Ok(None)` when the server has none (404). For Freepik, `features=1` says this client can
    /// run the version that also outputs its features (`core::head`); a server without one answers as before.
    pub fn model_info(&self, slot: &str) -> Result<Option<ModelInfo>, ApiError> {
        let features = if slot == Kind::Freepik.slot() { "&features=1" } else { "" };
        match self.raw("GET", &format!("v1/model?slot={slot}{features}"), None) {
            Ok(data) => serde_json::from_slice(&data).map(Some).map_err(|_| ApiError::Transport),
            Err(ApiError::Http { status: 404, .. }) => Ok(None),
            Err(e) => Err(e),
        }
    }
}

/// SHA-256 of a file, hex; `None` when it can't be read.
pub fn file_sha256(path: &Path) -> Option<String> {
    use std::io::Read;
    let mut f = std::fs::File::open(path).ok()?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        match f.read(&mut buf).ok()? {
            0 => return Some(hex(&h.finalize())),
            n => h.update(&buf[..n]),
        }
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Brings one slot up to date in `dir`. `current` is what's installed (a download, or the installer's copy with its
/// hash); `may_download` says whether this connection may fetch `bytes` (false on a metered one). The download goes
/// to a `.part` file, is checked for size and SHA-256 as it streams, and is renamed into place only when both match.
pub fn update(
    api: &Api,
    slot: &str,
    current: Option<&Installed>,
    dir: &Path,
    may_download: impl Fn(u64) -> bool,
) -> Result<Outcome, String> {
    let info = match api.model_info(slot) {
        Ok(Some(info)) => info,
        Ok(None) => return Ok(Outcome::NoModel),
        Err(e) => return Err(format!("{e:?}")),
    };
    if !info.valid() {
        return Err("invalid manifest entry".into());
    }
    if current.is_some_and(|c| c.sha256.eq_ignore_ascii_case(&info.sha256)) {
        return Ok(Outcome::Current);
    }
    if !may_download(info.bytes) {
        return Ok(Outcome::Deferred);
    }
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let name = info.file_name(slot);
    let part = dir.join(format!("{name}.part"));
    let mut out = std::fs::File::create(&part).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut got = 0u64;
    let mut write_failed = false;
    let key = info.key().expect("valid");
    let result = api.transport.download(&api.url(&format!("v1/model/{key}")), api.token, &mut |chunk| {
        got += chunk.len() as u64;
        if got > info.bytes || out.write_all(chunk).is_err() {
            write_failed = true;
            return false;
        }
        hasher.update(chunk);
        true
    });
    drop(out);
    let fail = |why: String| {
        let _ = std::fs::remove_file(&part);
        Err(why)
    };
    match result {
        Ok(200) => {}
        Ok(status) => return fail(format!("http {status}")),
        Err(()) if write_failed => return fail("too large or disk write failed".into()),
        Err(()) => return fail("download failed".into()),
    }
    let sha = hex(&hasher.finalize());
    if got != info.bytes || !sha.eq_ignore_ascii_case(&info.sha256) {
        return fail(format!("checksum mismatch ({got} of {} bytes)", info.bytes));
    }
    let path = dir.join(&name);
    std::fs::rename(&part, &path).map_err(|e| e.to_string())?;
    Ok(Outcome::Installed(Installed { version: info.version, sha256: sha, file: name }))
}

/// Deletes downloaded models in `dir` that nothing uses any more (`keep` are the file names in use). A file still
/// open (a loaded model) fails to delete and goes next time.
pub fn prune(dir: &Path, keep: &[&str]) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().to_string();
        if [".onnx", ".head", ".part"].iter().any(|e| name.ends_with(e)) && !keep.contains(&name.as_str()) {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// Where a slot's model is: its download when there is one on disk, else the installer's copy.
pub fn resolve(installed: Option<&Installed>, dir: &Path, bundled: PathBuf) -> PathBuf {
    match installed {
        Some(i) if !i.file.is_empty() && dir.join(&i.file).is_file() => dir.join(&i.file),
        _ => bundled,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::api::Transport;
    use std::sync::Mutex;

    struct Fake {
        info: Option<String>,
        body: Vec<u8>,
        asked: Mutex<Vec<String>>,
    }

    impl Transport for Fake {
        fn send(&self, _: &str, url: &str, _: Option<&str>, _: Option<&[u8]>) -> Result<(u16, Vec<u8>), ()> {
            self.asked.lock().unwrap().push(url.to_string());
            if url.contains("/v1/model?slot=") {
                return Ok(match &self.info {
                    Some(j) => (200, j.clone().into_bytes()),
                    None => (404, br#"{"error":"no_model"}"#.to_vec()),
                });
            }
            Ok((200, self.body.clone()))
        }
    }

    fn info(body: &[u8], bytes: usize) -> String {
        let sha = hex(&Sha256::digest(body));
        format!(
            r#"{{"name":"marqo-nsfw-384","version":"{}","url":"https://public.example/v1/model/marqo-nsfw-384-{}.onnx","sha256":"{sha}","bytes":{bytes}}}"#,
            &sha[..10],
            &sha[..10]
        )
    }

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("soulair-modelsync-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        d
    }

    #[test]
    fn downloads_checks_and_installs() {
        let body = b"onnx bytes".to_vec();
        let fake = Fake { info: Some(info(&body, body.len())), body: body.clone(), asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        let d = dir("ok");
        let Outcome::Installed(i) = update(&api, "win-marqo", None, &d, |_| true).unwrap() else { panic!() };
        assert_eq!(std::fs::read(d.join(&i.file)).unwrap(), body);
        assert!(!d.join(format!("{}.part", i.file)).exists());
        // Fetched from the signed-in server, not the public URL.
        assert!(
            fake.asked.lock().unwrap().iter().any(|u| u.starts_with("https://pc.example/v1/model/marqo-nsfw-384-"))
        );
        // Installed now: nothing to do.
        assert_eq!(update(&api, "win-marqo", Some(&i), &d, |_| true).unwrap(), Outcome::Current);
        assert_eq!(resolve(Some(&i), &d, PathBuf::from("bundled")), d.join(&i.file));
        prune(&d, &[]);
        assert_eq!(resolve(Some(&i), &d, PathBuf::from("bundled")), PathBuf::from("bundled"));
    }

    #[test]
    fn asks_for_freepik_with_features_and_keeps_the_head_apart() {
        let body = b"head bytes".to_vec();
        let fake = Fake { info: Some(info(&body, body.len())), body, asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        let d = dir("head");
        let Outcome::Installed(i) = update(&api, head::SLOT, None, &d, |_| true).unwrap() else { panic!() };
        assert!(i.file.ends_with(".head"));
        prune(&d, &[&i.file]);
        assert!(d.join(&i.file).is_file());
        prune(&d, &[]);
        assert!(!d.join(&i.file).exists());
        update(&api, "win-freepik", Some(&i), &d, |_| true).unwrap();
        let asked = fake.asked.lock().unwrap();
        assert!(asked[0].ends_with("/v1/model?slot=freepik-head"));
        assert!(asked.last().unwrap().ends_with("/v1/model?slot=win-freepik&features=1"));
    }

    #[test]
    fn refuses_a_bad_download() {
        let fake = Fake { info: Some(info(b"expected", 8)), body: b"tampered".to_vec(), asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        let d = dir("bad");
        assert!(update(&api, "win-marqo", None, &d, |_| true).unwrap_err().contains("checksum"));
        assert_eq!(std::fs::read_dir(&d).unwrap().count(), 0);
        // Longer than the manifest says: stopped.
        let fake = Fake { info: Some(info(b"abc", 3)), body: b"abcdef".to_vec(), asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        assert!(update(&api, "win-marqo", None, &d, |_| true).is_err());
    }

    #[test]
    fn no_model_metered_and_bad_entries() {
        let fake = Fake { info: None, body: vec![], asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        assert_eq!(update(&api, "win-marqo", None, &dir("none"), |_| true).unwrap(), Outcome::NoModel);

        let fake = Fake { info: Some(info(b"x", 1)), body: b"x".to_vec(), asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        assert_eq!(update(&api, "win-marqo", None, &dir("metered"), |_| false).unwrap(), Outcome::Deferred);

        let bad = r#"{"name":"../x","version":"1","url":"https://s/v1/model/k","sha256":"00","bytes":1}"#;
        let fake = Fake { info: Some(bad.into()), body: vec![], asked: Mutex::default() };
        let api = Api { base: "https://pc.example", token: Some("t"), transport: &fake };
        assert!(update(&api, "win-marqo", None, &dir("invalid"), |_| true).is_err());
    }
}
