//! The image models, run by ONNX Runtime 1.31: on Windows `onnxruntime.dll`, shipped next to the exe; on Android
//! `libonnxruntime.so` from the onnxruntime-android package in the APK. Both load it on first use. The same runtime and
//! files are used by `scripts/export-models.py` to verify them and by `scripts/eval-models.py` to calibrate, so scores
//! match across the clients and the tools.
//!
//! Power and memory: one intra-op thread, no spinning, no memory-pattern pre-allocation, no CPU arena (activations
//! are freed after each run instead of kept at their peak). Marqo (22 MB) stays loaded while new regions keep
//! appearing and is released after 3 idle minutes; Freepik (102 MB) is loaded for stage-2 checks and released 60 s
//! after the last one.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use ort::environment::Environment;
use ort::ep::CPU;
use ort::session::Session;
use ort::session::builder::GraphOptimizationLevel;
use ort::value::Tensor;

use crate::core::kind::Kind;
use crate::core::screen::Classifier;
use crate::core::vision::{Rect, model_input};

/// The runtime library: next to the exe on Windows; by name on Android, where the app has already loaded it.
fn runtime_path() -> PathBuf {
    #[cfg(windows)]
    {
        std::env::current_exe()
            .ok()
            .and_then(|p| p.parent().map(PathBuf::from))
            .unwrap_or_default()
            .join("onnxruntime.dll")
    }
    #[cfg(not(windows))]
    {
        PathBuf::from("libonnxruntime.so")
    }
}

/// One runtime per process (ONNX Runtime allows only one environment).
fn environment() -> Result<&'static Environment, String> {
    static ENV: OnceLock<Result<Environment, String>> = OnceLock::new();
    ENV.get_or_init(|| {
        let lib = runtime_path();
        ort::init_from(&lib)
            .map_err(|e| format!("{}: {e}", lib.file_name().unwrap_or_default().to_string_lossy()))?
            .with_name("soulair")
            .with_telemetry(false)
            .build()
            .map_err(|e| e.to_string())
    })
    .as_ref()
    .map_err(Clone::clone)
}

pub struct Model {
    kind: Kind,
    session: Session,
}

impl Model {
    /// `path` is the server's download when there is one, else the installer's copy (Windows).
    pub fn load(kind: Kind, path: &Path) -> Result<Model, String> {
        Model::load_with_threads(kind, path, 1)
    }

    /// As `load`, on `threads` intra-op threads: the app uses one; offline tools (`examples/blind_eval.rs`) more.
    pub fn load_with_threads(kind: Kind, path: &Path, threads: usize) -> Result<Model, String> {
        Model::load_on(kind, path, threads, false)
    }

    /// As `load_with_threads`, on the GPU through DirectML when `gpu` is set (Windows only): offline tools only, with ONNX Runtime's
    /// DirectML build next to the exe (`scripts/fetch-runtime-dml.ps1`). It fails rather than quietly running on the
    /// CPU. Nodes DirectML can't run still go to the CPU.
    pub fn load_on(kind: Kind, path: &Path, threads: usize, gpu: bool) -> Result<Model, String> {
        let env = environment()?;
        let builder = || -> ort::Result<_> {
            let builder = Session::builder(env)?
                .with_intra_threads(threads)?
                .with_inter_threads(1)?
                .with_intra_op_spinning(false)?
                // Off for the CPU's memory (below), and DirectML needs it off.
                .with_memory_pattern(false)?;
            #[cfg(windows)]
            let gpu_providers = || {
                [
                    ort::ep::DirectML::default()
                        .with_performance_preference(ort::ep::directml::PerformancePreference::HighPerformance)
                        .build()
                        .error_on_failure(),
                    CPU::default().build(),
                ]
            };
            #[cfg(not(windows))]
            let gpu_providers = || [CPU::default().build()];
            let builder = if gpu {
                builder.with_execution_providers(gpu_providers())?
            } else {
                // The arena keeps every activation buffer at its peak: Freepik's attention took the process from
                // 152 to 431 MB private, at the same speed (1.9 s a run either way, measured on an i7-13620H).
                builder.with_execution_providers([CPU::default().with_arena_allocator(false).build()])?
            };
            Ok(builder.with_optimization_level(GraphOptimizationLevel::All)?)
        };
        let session = builder()
            .map_err(|e| e.to_string())?
            .commit_from_file(path)
            .map_err(|e| format!("{}: {e}", path.file_name().map_or(kind.file().into(), |f| f.to_string_lossy())))?;
        Ok(Model { kind, session })
    }

    pub fn kind(&self) -> Kind {
        self.kind
    }

    /// Class probabilities for `crop` of a BGRA image (the model ends in a softmax), then any further outputs in
    /// order: Marqo with the soulair-vision add-on gives [P(nsfw), P(sfw), swimwear, underwear, revealing]
    /// (`scripts/train-suggestive/export.py`). Agents before the add-on read the first two only.
    pub fn probs(&mut self, bgra: &[u8], stride: usize, crop: Rect) -> Result<Vec<f32>, String> {
        let n = self.kind.size() as usize;
        let (mean, std) = self.kind.norm();
        let input = model_input(bgra, stride, crop, n, mean, std);
        let tensor = Tensor::from_array(([1usize, 3, n, n], input)).map_err(|e| e.to_string())?;
        let outputs = self.session.run(ort::inputs![tensor]).map_err(|e| e.to_string())?;
        let mut all = Vec::new();
        for i in 0..outputs.len() {
            let (_, data) = outputs[i].try_extract_tensor::<f32>().map_err(|e| e.to_string())?;
            all.extend_from_slice(data);
        }
        Ok(all)
    }
}

impl Classifier for Model {
    fn probs(&mut self, bgra: &[u8], stride: usize, crop: Rect) -> Result<Vec<f32>, String> {
        Model::probs(self, bgra, stride, crop)
    }
}
