//! The image models (`core::kind`, run by `core::onnx`), and where the Windows installer puts them.
//!
//! The files come from the server when it has them (`core::modelsync`, slots `win-marqo` and `win-freepik`), else
//! from the installer's `models\` folder.

use std::path::PathBuf;

pub use crate::core::kind::Kind;
pub use crate::core::onnx::Model;

impl Kind {
    /// The installer's copy, next to the exe.
    pub fn bundled(self) -> PathBuf {
        exe_dir().join("models").join(self.file())
    }
}

fn exe_dir() -> PathBuf {
    std::env::current_exe().ok().and_then(|p| p.parent().map(PathBuf::from)).unwrap_or_default()
}
