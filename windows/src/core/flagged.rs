//! Settings → Developer → Upload flagged captures (Dec 21, 2026; off by default), as on iOS and the Mac
//! (`Core/Sync/FlaggedUpload.swift`): a scan that reaches the review level sends the screen it scored, as a JPEG with
//! its scores, to `POST /v1/dev/captures`, so a false alarm can be looked at even when nobody saw the notification.
//! The server takes them only from a developer account (`DEVELOPER_EMAILS`) and refuses everyone else's, so for every
//! other user a screenshot still never leaves the device. At most one every `SPACING_MS`; a failure is logged and
//! dropped, never retried.

use serde_json::{Map, Value, json};

use super::screen::Frame;

pub const SPACING_MS: i64 = 10_000;
pub const QUALITY: u8 = 80;
/// The server takes a JPEG of about 1.5 MB at most.
pub const MAX_BYTES: usize = 1_500_000;

/// One upload every `SPACING_MS`.
#[derive(Default)]
pub struct Throttle {
    last: Option<i64>,
}

impl Throttle {
    /// True (and counted as sent) when the last upload is `SPACING_MS` old.
    pub fn claim(&mut self, now: i64) -> bool {
        if self.last.is_some_and(|l| now - l < SPACING_MS) {
            return false;
        }
        self.last = Some(now);
        true
    }
}

/// The frame as a JPEG, or `None` when it can't be encoded or is too big to send.
pub fn jpeg(frame: &Frame) -> Option<Vec<u8>> {
    let (w, h) = (u16::try_from(frame.width).ok()?, u16::try_from(frame.height).ok()?);
    if frame.data.len() < frame.stride() * frame.height as usize {
        return None;
    }
    let mut out = Vec::new();
    jpeg_encoder::Encoder::new(&mut out, QUALITY).encode(&frame.data, w, h, jpeg_encoder::ColorType::Bgra).ok()?;
    (out.len() <= MAX_BYTES).then_some(out)
}

/// The request body: `platform` ("windows" / "android"), `channel` ("screen"), the JPEG and `meta` (scores, cut-offs
/// and settings, as the log has them).
pub fn body(platform: &str, channel: &str, jpeg: &[u8], meta: Map<String, Value>) -> Vec<u8> {
    serde_json::to_vec(&json!({ "platform": platform, "channel": channel, "image": base64(jpeg), "meta": meta }))
        .unwrap_or_default()
}

/// Standard base64 with padding.
pub fn base64(data: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::with_capacity(data.len().div_ceil(3) * 4);
    for c in data.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        s.push(A[(n >> 18) as usize & 63] as char);
        s.push(A[(n >> 12) as usize & 63] as char);
        s.push(if c.len() > 1 { A[(n >> 6) as usize & 63] as char } else { '=' });
        s.push(if c.len() > 2 { A[n as usize & 63] as char } else { '=' });
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::screen::Bounds;

    #[test]
    fn base64_matches_the_standard() {
        assert_eq!(base64(b""), "");
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foo"), "Zm9v");
        assert_eq!(base64(b"foobar"), "Zm9vYmFy");
        assert_eq!(base64(&[0xff, 0xd8, 0xff]), "/9j/");
    }

    #[test]
    fn one_upload_every_ten_seconds() {
        let mut t = Throttle::default();
        assert!(t.claim(1_000));
        assert!(!t.claim(5_000));
        assert!(!t.claim(10_999));
        assert!(t.claim(11_000));
    }

    #[test]
    fn a_frame_becomes_a_jpeg() {
        let frame = Frame { width: 64, height: 48, data: vec![128; 64 * 48 * 4], desktop: Bounds::default() };
        let jpeg = jpeg(&frame).unwrap();
        assert_eq!(&jpeg[..3], &[0xff, 0xd8, 0xff]);
        let short = Frame { width: 64, height: 48, data: vec![0; 10], desktop: Bounds::default() };
        assert!(super::jpeg(&short).is_none());
    }

    #[test]
    fn the_body_carries_platform_channel_image_and_scores() {
        let mut meta = Map::new();
        meta.insert("raw".into(), json!(0.82));
        let v: Value = serde_json::from_slice(&body("windows", "screen", &[0xff, 0xd8, 0xff], meta)).unwrap();
        assert_eq!(v, json!({ "platform": "windows", "channel": "screen", "image": "/9j/", "meta": { "raw": 0.82 } }));
    }
}
