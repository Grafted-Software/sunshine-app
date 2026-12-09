//! The image models the scanner runs, and what each one's outputs mean. The same files run on Windows and Android
//! (`core::onnx`), downloaded from the same server slots, so both score the same pixels the same way.

use super::tuning::Stage2Model;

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

    /// The model's file name, as the Windows installer ships it.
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

    /// Mean and standard deviation per channel for the model's input.
    pub fn norm(self) -> ([f32; 3], [f32; 3]) {
        match self {
            Kind::Marqo => ([0.5; 3], [0.5; 3]),
            // OpenAI CLIP statistics, from the model's own config.
            Kind::Freepik => ([0.481_454_66, 0.457_827_5, 0.408_210_73], [0.268_629_54, 0.261_302_6, 0.275_777_1]),
            // Trained on pixels / 255, nothing else (as the iOS export's scale=1/255).
            Kind::Mobilenet => ([0.0; 3], [1.0; 3]),
        }
    }
}
