//! The two image models, run by ONNX Runtime 1.31 (`onnxruntime.dll`, shipped next to the exe and loaded on first
//! use). The same runtime and files are used by `scripts/export-models.py` to verify them and by
//! `scripts/eval-models.py` to calibrate, so scores match across all three.
//!
//! The files come from the server when it has them (`core::modelsync`, slots `win-marqo` and `win-freepik`), else
//! from the installer's `models\` folder.
//!
//! Power and memory: one intra-op thread, no spinning, no memory-pattern pre-allocation, no CPU arena (activations
//! are freed after each run instead of kept at their peak). Marqo (22 MB) stays loaded
//! while new regions keep appearing and is released after 3 idle minutes; Freepik (102 MB) is loaded for stage-2
//! checks and released 60 s after the last one.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use ort::environment::Environment;
use ort::ep::CPU;
use ort::session::Session;
use ort::session::builder::GraphOptimizationLevel;
use ort::value::Tensor;

use crate::core::tuning::Stage2Model;
use crate::core::vision::{Rect, model_input};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    /// Marqo/nsfw-image-detection-384 → [P(nsfw), P(sfw)].
    Marqo,
    /// Freepik/nsfw_image_detector → [P(neutral), P(low), P(medium), P(high)].
    Freepik,
    /// GantMan/nsfw_model MobileNetV2 1.4 → [drawings, hentai, neutral, porn, sexy] (`scripts/export-mobilenet-onnx.py`).
    /// The closer look's alternative to Freepik; downloaded from the server only when chosen.
    Mobilenet,
}

impl Kind {
    pub const ALL: [Kind; 3] = [Kind::Marqo, Kind::Freepik, Kind::Mobilenet];

    /// The closer-look model for a pipeline setting.
    pub fn stage2(model: Stage2Model) -> Kind {
        match model {
            Stage2Model::Freepik => Kind::Freepik,
            Stage2Model::Mobilenet => Kind::Mobilenet,
        }
    }

    /// A closer-look model's output on Freepik's scale, [neutral, low, medium, high], which `core::score` reads.
    /// MobileNet's classes map as on iOS (`Stage2Model.mobilenet`): neutral and drawings are neutral, sexy is low
    /// (suggestive), porn and hentai are high.
    pub fn quad(self, p: &[f32]) -> Option<[f32; 4]> {
        match self {
            Kind::Freepik => p.get(..4).and_then(|s| <[f32; 4]>::try_from(s).ok()),
            Kind::Mobilenet => match p {
                [drawings, hentai, neutral, porn, sexy, ..] => Some([neutral + drawings, *sexy, 0.0, porn + hentai]),
                _ => None,
            },
            Kind::Marqo => None,
        }
    }

    /// Short name for the log (`freepik=n/l/m/h`).
    pub fn key(self) -> &'static str {
        match self {
            Kind::Marqo => "marqo",
            Kind::Freepik => "freepik",
            Kind::Mobilenet => "mobilenet",
        }
    }

    /// The server's manifest slot for this model (`GET /v1/model?slot=`).
    pub fn slot(self) -> &'static str {
        match self {
            Kind::Marqo => "win-marqo",
            Kind::Freepik => "win-freepik",
            Kind::Mobilenet => "win-mobilenet",
        }
    }

    /// For Settings → Developer.
    pub fn title(self) -> &'static str {
        match self {
            Kind::Marqo => "Photos (Marqo)",
            Kind::Freepik => "Closer look (Freepik)",
            Kind::Mobilenet => "Closer look (MobileNet)",
        }
    }

    /// The installer's copy, next to the exe.
    pub fn bundled(self) -> PathBuf {
        exe_dir().join("models").join(self.file())
    }

    /// The model's file name, as the installer ships it.
    pub fn file(self) -> &'static str {
        match self {
            Kind::Marqo => "marqo-nsfw-384.onnx",
            Kind::Freepik => "freepik-nsfw-448-int8.onnx",
            Kind::Mobilenet => "mobilenet-224.onnx",
        }
    }

    pub fn size(self) -> u32 {
        match self {
            Kind::Marqo => 384,
            Kind::Freepik => 448,
            Kind::Mobilenet => 224,
        }
    }

    fn norm(self) -> ([f32; 3], [f32; 3]) {
        match self {
            Kind::Marqo => ([0.5; 3], [0.5; 3]),
            // OpenAI CLIP statistics, from the model's own config.
            Kind::Freepik => ([0.481_454_66, 0.457_827_5, 0.408_210_73], [0.268_629_54, 0.261_302_6, 0.275_777_1]),
            // Trained on pixels / 255, nothing else (as the iOS export's scale=1/255).
            Kind::Mobilenet => ([0.0; 3], [1.0; 3]),
        }
    }
}

fn exe_dir() -> PathBuf {
    std::env::current_exe().ok().and_then(|p| p.parent().map(PathBuf::from)).unwrap_or_default()
}

/// One runtime per process (ONNX Runtime allows only one environment).
fn environment() -> Result<&'static Environment, String> {
    static ENV: OnceLock<Result<Environment, String>> = OnceLock::new();
    ENV.get_or_init(|| {
        ort::init_from(exe_dir().join("onnxruntime.dll"))
            .map_err(|e| format!("onnxruntime.dll: {e}"))?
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
    /// `path` is the server's download when there is one, else the installer's copy (`Kind::bundled`).
    pub fn load(kind: Kind, path: &Path) -> Result<Model, String> {
        Model::load_with_threads(kind, path, 1)
    }

    /// As `load`, on `threads` intra-op threads: the app uses one; offline tools (`examples/blind_eval.rs`) more.
    pub fn load_with_threads(kind: Kind, path: &Path, threads: usize) -> Result<Model, String> {
        Model::load_on(kind, path, threads, false)
    }

    /// As `load_with_threads`, on the GPU through DirectML when `gpu` is set: offline tools only, with ONNX Runtime's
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
            let builder = if gpu {
                builder.with_execution_providers([
                    ort::ep::DirectML::default()
                        .with_performance_preference(ort::ep::directml::PerformancePreference::HighPerformance)
                        .build()
                        .error_on_failure(),
                    CPU::default().build(),
                ])?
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
