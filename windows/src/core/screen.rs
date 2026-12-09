//! What the scanner (`core::scan`) needs from a platform: the screen's pixels, the text on it, what's in front, the
//! image models and a log. Windows reads the screen with DXGI and its text with OCR (`win::scan`); Android gets a
//! screenshot and the on-screen text from its accessibility service (`android/rust/src/monitor.rs`). Both run the same
//! scanner, so both make the same calls on the same pixels.

use std::path::{Path, PathBuf};

use super::kind::Kind;
use super::vision::Rect;

/// A rectangle in the platform's screen coordinates (Windows: desktop pixels; Android: screen pixels).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Bounds {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

/// A CPU copy of one mip level of a screen, tightly packed BGRA.
pub struct Frame {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
    /// The screen's rectangle in screen coordinates, to map windows into this image.
    pub desktop: Bounds,
}

impl Frame {
    pub fn stride(&self) -> usize {
        self.width as usize * 4
    }

    /// Image pixels per screen pixel.
    pub fn scale(&self) -> f64 {
        self.width as f64 / (self.desktop.right - self.desktop.left).max(1) as f64
    }

    /// A screen rectangle clipped to this screen and mapped to image pixels as (x, y, w, h), or `None` if it doesn't
    /// overlap enough to be worth looking at.
    pub fn map_rect(&self, r: Bounds) -> Option<(u32, u32, u32, u32)> {
        let d = self.desktop;
        let (l, t, rr, b) = (r.left.max(d.left), r.top.max(d.top), r.right.min(d.right), r.bottom.min(d.bottom));
        let s = self.scale();
        let x = ((l - d.left) as f64 * s) as u32;
        let y = ((t - d.top) as f64 * s) as u32;
        let w = (((rr - l) as f64 * s) as u32).min(self.width.saturating_sub(x));
        let h = (((b - t) as f64 * s) as u32).min(self.height.saturating_sub(y));
        (w >= 64 && h >= 64).then_some((x, y, w, h))
    }
}

pub enum Grab {
    /// Nothing new was presented (pointer moves don't count).
    Unchanged,
    /// A new frame is ready; read it with `Screen::read`.
    Changed,
    /// The screen couldn't be seen this tick (Windows: the duplication was lost; Android: a secure window, or no
    /// screenshot).
    Lost,
}

/// One line of text on screen, lowercased, with the top of its first word in image pixels.
pub struct Line {
    pub text: String,
    pub x: f32,
    pub y: f32,
}

/// What's in front: used to crop the model input, find the address bar, and label events. The title is only matched
/// against keywords and never kept.
pub struct Foreground {
    pub title: String,
    /// Windows: lowercased exe stem, e.g. "chrome". Android: the package name.
    pub app: String,
    /// Visible bounds in screen coordinates.
    pub rect: Bounds,
    /// The browser's address bar, when the platform can read it directly (Android). `None` on Windows, where it is
    /// found in the OCR text near the top of a browser window.
    pub address: Option<String>,
}

/// Every screen the platform shows, by index.
pub trait Screen {
    fn len(&self) -> usize;
    /// Screens seen this tick.
    fn healthy(&self) -> usize;
    fn grab(&mut self, i: usize) -> Grab;
    fn size(&self, i: usize) -> Option<(u32, u32)>;
    /// Mip levels available for screen `i`.
    fn levels(&self, i: usize) -> Option<u32>;
    /// The whole screen at mip `level`. `keep` hints that the same level will be read again this tick.
    fn read(&mut self, i: usize, level: u32, keep: bool) -> Result<Frame, String>;
    /// `rect` (in level-`level` pixels) at mip `level`.
    fn read_region(&mut self, i: usize, level: u32, rect: Rect) -> Result<Frame, String>;
    /// Paused: give back buffers.
    fn release_buffers(&mut self);
}

/// The text on screen.
pub trait Reader {
    /// The largest image side the reader takes (`core::image::ocr_level`).
    fn max_dimension(&self) -> u32;
    /// For Diagnostics.
    fn language(&self) -> String;
    fn lines(&self, frame: &Frame) -> Result<Vec<Line>, String>;
}

/// An image model: class probabilities for `crop` of a BGRA image, then any further outputs in order.
pub trait Classifier {
    fn probs(&mut self, bgra: &[u8], stride: usize, crop: Rect) -> Result<Vec<f32>, String>;
}

pub trait Platform {
    type Screen: Screen;
    type Reader: Reader;
    type Model: Classifier;
    fn screen() -> Result<Self::Screen, String>;
    /// `None` when the platform can't read text (Windows with no OCR language installed).
    fn reader() -> Option<Self::Reader>;
    /// What the reader is called in Diagnostics when there's none.
    const NO_READER: &'static str;
    fn foreground() -> Option<Foreground>;
    fn load(kind: Kind, path: &Path) -> Result<Self::Model, String>;
    /// Where a model is when the server hasn't sent one.
    fn bundled(kind: Kind) -> PathBuf;
    fn log(line: impl AsRef<str>);
}
