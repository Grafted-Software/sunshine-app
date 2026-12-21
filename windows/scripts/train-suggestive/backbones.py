"""Other image backbones under the add-on head, for the backbone bake-off (sunshine-eval's
experiments/2026-12-18-backbone-bakeoff.md): does a general-purpose backbone's features separate swimwear, underwear
and revealing from their look-alikes better than Marqo's?

Each backbone is wrapped to take what the scan gives Marqo today (common.app_input: 384 x 384, (x/255 - 0.5) / 0.5),
so training (features.py --backbone) and the eval's feature cache (export.py --features-only --backbone, run by
blind_eval --features-model with Marqo's input) see the same features. The wrapper undoes Marqo's normalisation,
resizes to the backbone's own size (plain bilinear, which exports at opset 17), applies the backbone's mean and std,
and returns its pooled features.

Nothing here opens, shows or logs an image.
"""
import timm
import torch
import torch.nn.functional as F

from common import MARQO_ARCH, MARQO_REPO, MARQO_REVISION, SIZE

# name: timm model, input size, and for weights not on timm's hub the repo and revision they come from. Licences are on
# each model card: Marqo Apache-2.0, SigLIP 2 Apache-2.0, DINOv2 Apache-2.0, Freepik's detector MIT, DINOv3 Meta's
# DINOv3 License (commercial use allowed; no military, weapons, nuclear or export-controlled uses; Meta may change it),
# EmbeddingGemma 2 Apache-2.0 (its card also points to Gemma's prohibited-use policy).
BACKBONES = {
    "marqo": dict(arch=MARQO_ARCH, size=SIZE, repo=MARQO_REPO, revision=MARQO_REVISION, classes=2),
    "siglip2-b16": dict(arch="vit_base_patch16_siglip_384.v2_webli", size=384),
    "dinov2-s14": dict(arch="vit_small_patch14_reg4_dinov2.lvd142m", size=224, kwargs=dict(img_size=224)),
    "dinov3-s16": dict(arch="vit_small_patch16_dinov3.lvd1689m", size=256, kwargs=dict(img_size=256)),
    "dinov3-b16": dict(arch="vit_base_patch16_dinov3.lvd1689m", size=256, kwargs=dict(img_size=256)),
    # Google's multimodal embedder (Oct 2026): its image embedding runs the Gemma 4 image encoder and then its 270M
    # language model, through sentence-transformers. Training features only (stage 1): it doesn't export to ONNX.
    "embeddinggemma2": dict(repo="google/embeddinggemma-2", size=None, exports=False),
    # Freepik's closer look (windows/scripts/export-models.py), on the 384 input enlarged to 448, not the app's own
    # 448 crop: close enough to compare features.
    "freepik": dict(arch="eva02_base_patch14_448", size=448, repo="Freepik/nsfw_image_detector",
                    revision="15b85477e4fd2000db76ae9aae0f89a72f95e2e3", classes=4,
                    mean=(0.48145466, 0.4578275, 0.40821073), std=(0.26862954, 0.26130258, 0.27577711)),
}


def names(text):
    """'a,b' -> ['a', 'b'], each checked."""
    out = [n.strip() for n in text.split(",") if n.strip()]
    unknown = [n for n in out if n not in BACKBONES]
    if unknown or not out:
        raise SystemExit(f"backbone: {', '.join(unknown) or '(none)'} isn't one of {', '.join(BACKBONES)}")
    return out


def exports(name):
    """Whether the backbone exports to ONNX for the eval's feature cache (stage 2)."""
    return BACKBONES[name].get("exports", True)


class SentenceEmbedder(torch.nn.Module):
    """A sentence-transformers image embedder behind the same interface: Marqo's input in, its embedding out. The
    image goes back to 8-bit RGB first, as the embedder's own processor expects pictures.

    Pictures go in as {"image": picture}, the model card's form (a bare picture embeds the same, checked Dec 19).
    The embeddings are of unit length, so each of the 768 numbers is tiny (about 0.04) next to the timm backbones'
    features; the add-on head's training (no standardisation, a fixed learning rate) barely moved on them in the Dec 18
    smoke test. forward() scales them by sqrt(768) to about unit size per number; cosines (zero-shot) don't change.
    gemma-check.py checks the model sees pictures, on synthetic ones, before a long run."""

    def __init__(self, repo):
        super().__init__()
        from sentence_transformers import SentenceTransformer

        device = "cuda" if torch.cuda.is_available() else "cpu"
        # bfloat16 on the GPU: in float32, 256 pictures at a time, the embedder filled the GPU and spilled into system
        # memory. Never float16 (the model card: it overflows).
        kwargs = {"model_kwargs": {"torch_dtype": torch.bfloat16}} if device == "cuda" else {}
        try:
            # Text and pictures only: the audio tower is about 300M parameters this never uses.
            self.st = SentenceTransformer(repo, device=device, config_kwargs={"audio_config": None}, **kwargs)
        except (TypeError, ValueError):
            self.st = SentenceTransformer(repo, device=device, **kwargs)
        self.pretrained_cfg = {}

    def pictures(self, pictures):
        """PIL pictures -> their embeddings (float32, on the CPU)."""
        with torch.no_grad():
            out = self.st.encode([{"image": p} for p in pictures], convert_to_tensor=True, batch_size=16,
                                 show_progress_bar=False)
        return out.float().cpu()

    def texts(self, texts, prompt_name="query"):
        """Text descriptions -> their embeddings, with the model's retrieval-query prompt by default (zero-shot)."""
        with torch.no_grad():
            out = self.st.encode(list(texts), prompt_name=prompt_name, convert_to_tensor=True, show_progress_bar=False)
        return out.float().cpu()

    def forward(self, x):
        from PIL import Image

        rgb = ((x.float() * 0.5 + 0.5).clamp(0, 1) * 255).round().byte().permute(0, 2, 3, 1).cpu().numpy()
        e = self.pictures([Image.fromarray(p) for p in rgb])
        return (e * e.shape[-1] ** 0.5).to(x.device)


class SiglipZeroShot:
    """SigLIP 2 with its text side (transformers), for zero-shot scoring only (score-lists.py, Dec 19): pictures and
    descriptions into one space. The image side is the same SigLIP 2 B/16 at 384 as the "siglip2-b16" backbone (93M
    parameters); the text side (282M) would only ever run ahead of time, to turn the descriptions into numbers."""

    REPO = "google/siglip2-base-patch16-384"

    def __init__(self):
        from transformers import AutoModel, AutoProcessor

        self.device = "cuda" if torch.cuda.is_available() else "cpu"
        self.model = AutoModel.from_pretrained(self.REPO).eval().to(self.device)
        self.processor = AutoProcessor.from_pretrained(self.REPO)

    @staticmethod
    def _pooled(out):
        return out if torch.is_tensor(out) else out.pooler_output

    def pictures(self, pictures):
        with torch.no_grad():
            x = self.processor(images=list(pictures), return_tensors="pt").to(self.device)
            return self._pooled(self.model.get_image_features(**x)).float().cpu()

    def texts(self, texts, prompt_name=None):
        # SigLIP was trained on text padded to 64 tokens: anything else changes the embeddings.
        with torch.no_grad():
            x = self.processor(text=list(texts), padding="max_length", max_length=64, truncation=True,
                               return_tensors="pt").to(self.device)
            return self._pooled(self.model.get_text_features(**x)).float().cpu()


# Zero-shot models (pictures and text in one space), by backbone name.
ZEROSHOT = {"embeddinggemma2": lambda: SentenceEmbedder(BACKBONES["embeddinggemma2"]["repo"]).eval(),
            "siglip2-b16": SiglipZeroShot}


def zeroshot(name):
    """An object with pictures(PIL list) and texts(list) -> embeddings, for zero-shot scoring."""
    if name not in ZEROSHOT:
        raise SystemExit(f"zero-shot: {name} isn't one of {', '.join(ZEROSHOT)}")
    return ZEROSHOT[name]()


def create(name):
    """The model with its weights, in eval mode: timm's, or the sentence-transformers embedder."""
    spec = BACKBONES[name]
    if "arch" not in spec:
        return SentenceEmbedder(spec["repo"]).eval()
    if "repo" in spec:
        from huggingface_hub import hf_hub_download
        from safetensors.torch import load_file

        model = timm.create_model(spec["arch"], pretrained=False, num_classes=spec["classes"], **spec.get("kwargs", {}))
        state = load_file(hf_hub_download(spec["repo"], "model.safetensors", revision=spec["revision"]))
        model.load_state_dict({k: v.float() for k, v in state.items()}, strict=True)
    else:
        model = timm.create_model(spec["arch"], pretrained=True, num_classes=0, **spec.get("kwargs", {}))
    return model.eval()


class Backbone(torch.nn.Module):
    """Marqo's input in, the backbone's pooled features out. `features` is their count."""

    def __init__(self, name):
        super().__init__()
        spec = BACKBONES[name]
        self.name, self.size = name, spec["size"]
        self.model = create(name)
        cfg = self.model.pretrained_cfg or {}
        mean, std = spec.get("mean", cfg.get("mean", (0.5,) * 3)), spec.get("std", cfg.get("std", (0.5,) * 3))
        self.register_buffer("mean", torch.tensor(mean, dtype=torch.float32).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(std, dtype=torch.float32).view(1, 3, 1, 1))
        # Marqo's own input needs nothing undone: its features stay exactly what features.py has always made.
        self.same = name == "marqo"
        # The sentence-transformers embedder takes Marqo's input as it is (it undoes it itself).
        self.raw = "arch" not in spec
        with torch.no_grad():
            self.features = int(self(torch.zeros(1, 3, SIZE, SIZE)).shape[-1])

    def half(self):
        # The embedder runs in its own dtype (bfloat16); float16 would overflow its language model.
        return self if self.raw else super().half()

    def forward(self, x):
        if self.raw:
            return self.model(x)
        if not self.same:
            x = x * 0.5 + 0.5
            if self.size != SIZE:
                x = F.interpolate(x, size=(self.size, self.size), mode="bilinear", align_corners=False)
            x = (x - self.mean.to(x.dtype)) / self.std.to(x.dtype)
        return self.model.forward_head(self.model.forward_features(x), pre_logits=True)


class Concat(torch.nn.Module):
    """Several backbones' features side by side, in the order given (export.py: one cache run for all of them)."""

    def __init__(self, backbones):
        super().__init__()
        self.parts = torch.nn.ModuleList(backbones)

    def forward(self, x):
        return torch.cat([b(x) for b in self.parts], dim=-1)

    def columns(self):
        """[{name, start, end}] for each backbone's slice of the output."""
        out, start = [], 0
        for b in self.parts:
            out.append({"name": b.name, "start": start, "end": start + b.features})
            start += b.features
        return out
