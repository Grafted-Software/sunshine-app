//! The Windows side of the scanner (`core::scan`): DXGI capture of every monitor, Windows OCR for the text on
//! screen, the foreground window, and the models next to the exe.

use std::path::{Path, PathBuf};

use crate::core::kind::Kind;
use crate::core::screen::{Bounds, Foreground, Frame, Grab, Line, Platform, Reader, Screen};
use crate::core::vision::Rect;

use super::capture::Capture;
use super::log;
use super::models::Model;
use super::ocr::Ocr;
use super::system;

pub use crate::core::scan::{Stats, Tick};

pub type Scanner = crate::core::scan::Scanner<Win>;

pub struct Win;

impl Platform for Win {
    type Screen = Capture;
    type Reader = Ocr;
    type Model = Model;
    const NO_READER: &'static str = "unavailable (no OCR language installed)";

    fn screen() -> Result<Capture, String> {
        Capture::new().map_err(|e| e.to_string())
    }

    fn reader() -> Option<Ocr> {
        Ocr::new()
    }

    fn foreground() -> Option<Foreground> {
        system::foreground()
    }

    fn load(kind: Kind, path: &Path) -> Result<Model, String> {
        Model::load(kind, path)
    }

    fn bundled(kind: Kind) -> PathBuf {
        kind.bundled()
    }

    fn log(line: impl AsRef<str>) {
        log::line(line.as_ref());
    }
}

impl Screen for Capture {
    fn len(&self) -> usize {
        Capture::len(self)
    }

    fn healthy(&self) -> usize {
        Capture::healthy(self)
    }

    fn grab(&mut self, i: usize) -> Grab {
        Capture::grab(self, i)
    }

    fn size(&self, i: usize) -> Option<(u32, u32)> {
        Capture::size(self, i)
    }

    fn levels(&self, i: usize) -> Option<u32> {
        Capture::levels(self, i)
    }

    fn read(&mut self, i: usize, level: u32, keep: bool) -> Result<Frame, String> {
        Capture::read(self, i, level, keep).map_err(|e| e.to_string())
    }

    fn read_region(&mut self, i: usize, level: u32, rect: Rect) -> Result<Frame, String> {
        Capture::read_region(self, i, level, rect).map_err(|e| e.to_string())
    }

    fn release_buffers(&mut self) {
        Capture::release_buffers(self)
    }
}

impl Reader for Ocr {
    fn max_dimension(&self) -> u32 {
        self.max_dimension
    }

    fn language(&self) -> String {
        Ocr::language(self)
    }

    fn lines(&self, frame: &Frame) -> Result<Vec<Line>, String> {
        Ocr::lines(self, frame).map_err(|e| e.to_string())
    }
}

/// A Win32 rectangle as the scanner's.
pub fn bounds(r: windows::Win32::Foundation::RECT) -> Bounds {
    Bounds { left: r.left, top: r.top, right: r.right, bottom: r.bottom }
}
