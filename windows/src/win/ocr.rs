//! Text on screen with the built-in `Windows.Media.Ocr` (the user's installed language packs, nothing to ship).
//! Text is matched and dropped: never stored, logged or sent.

use windows::Graphics::Imaging::{BitmapAlphaMode, BitmapPixelFormat, SoftwareBitmap};
use windows::Media::Ocr::OcrEngine;
use windows::Security::Cryptography::CryptographicBuffer;

use super::capture::Frame;

pub struct Ocr {
    engine: OcrEngine,
    pub max_dimension: u32,
}

/// One recognized line, lowercased, with the top of its first word in image pixels.
pub struct Line {
    pub text: String,
    pub x: f32,
    pub y: f32,
}

impl Ocr {
    pub fn new() -> Option<Ocr> {
        let engine = OcrEngine::TryCreateFromUserProfileLanguages().ok()?;
        let max_dimension = OcrEngine::MaxImageDimension().unwrap_or(2600);
        Some(Ocr { engine, max_dimension })
    }

    pub fn language(&self) -> String {
        self.engine.RecognizerLanguage().and_then(|l| l.LanguageTag()).map(|t| t.to_string()).unwrap_or_default()
    }

    pub fn lines(&self, frame: &Frame) -> windows::core::Result<Vec<Line>> {
        let buffer = CryptographicBuffer::CreateFromByteArray(&frame.data)?;
        // The duplicated desktop's alpha isn't meaningful (and not premultiplied): ignore it.
        let bitmap = SoftwareBitmap::CreateCopyWithAlphaFromBuffer(
            &buffer,
            BitmapPixelFormat::Bgra8,
            frame.width as i32,
            frame.height as i32,
            BitmapAlphaMode::Ignore,
        )?;
        let result = self.engine.RecognizeAsync(&bitmap)?.join()?;
        let mut out = Vec::new();
        for line in result.Lines()? {
            let text = line.Text()?.to_string_lossy().to_lowercase();
            let (x, y) =
                line.Words()?.GetAt(0).and_then(|w| w.BoundingRect()).map(|r| (r.X, r.Y)).unwrap_or((0.0, 0.0));
            out.push(Line { text, x, y });
        }
        Ok(out)
    }
}
