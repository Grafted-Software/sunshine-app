"""GantMan/nsfw_model MobileNetV2 1.4 224 (MIT) -> Core ML, for Sunshine iOS stage 2.

The small alternative to Freepik: five classes (drawings, hentai, neutral,
porn, sexy), about 12 MB in fp16. Uses the release's SavedModel (its .h5
needs tensorflow_hub's KerasLayer). The model was trained on pixels / 255,
so the image input scales 0-255 RGB (what Vision hands a VNCoreMLRequest)
by 1/255. Needs Python 3.11, tensorflow-cpu 2.15 and coremltools 9 (newer
TensorFlow isn't supported by the converter); Linux is fine.

Usage: export-mobilenet-coreml.py [out.mlpackage]
Then: pack-model.py <out.mlpackage> MobileNetNSFW <VERSION> <bundle>
"""
import hashlib, io, os, sys, tempfile, urllib.request, zipfile
import numpy as np
import tensorflow as tf
import coremltools as ct

URL = "https://github.com/GantMan/nsfw_model/releases/download/1.1.0/nsfw_mobilenet_v2_140_224.zip"
ZIP_SHA256 = "57278dd5a158b7ad8cb4f8d32f26c5f836d0d038044a2119f76fecff7aa241e9"
VERSION = ZIP_SHA256[:10]
SIZE = 224
LABELS = ["drawings", "hentai", "neutral", "porn", "sexy"]
OUT = sys.argv[1] if len(sys.argv) > 1 else "MobileNetNSFW.mlpackage"

data = urllib.request.urlopen(URL).read()
digest = hashlib.sha256(data).hexdigest()
assert digest == ZIP_SHA256, f"release zip changed: {digest}"
work = tempfile.mkdtemp()
with zipfile.ZipFile(io.BytesIO(data)) as z:
    labels = z.read("mobilenet_v2_140_224/class_labels.txt").decode().split()
    assert labels == LABELS, labels
    for name in z.namelist():
        if name.startswith(("mobilenet_v2_140_224/saved_model.pb", "mobilenet_v2_140_224/variables/")):
            z.extract(name, work)
saved = os.path.join(work, "mobilenet_v2_140_224")

model = tf.saved_model.load(saved)
serve = model.signatures["serving_default"]
rng = np.random.default_rng(0)
for label, pixels in [("grey", np.full((1, SIZE, SIZE, 3), 128.0)), ("noise", rng.uniform(0, 255, (1, SIZE, SIZE, 3)))]:
    probs = serve(input=tf.constant(pixels / 255, tf.float32))["prediction"].numpy()[0]
    print(f"tf probs on {label}", dict(zip(LABELS, [round(float(p), 4) for p in probs])), flush=True)
    assert abs(float(probs.sum()) - 1) < 1e-3, "output isn't a softmax"

mlmodel = ct.convert(
    saved,
    source="tensorflow",
    inputs=[ct.ImageType(name="input", shape=(1, SIZE, SIZE, 3), color_layout=ct.colorlayout.RGB, scale=1 / 255)],
    classifier_config=ct.ClassifierConfig(LABELS),
    convert_to="mlprogram",
    minimum_deployment_target=ct.target.iOS17,
    compute_precision=ct.precision.FLOAT16,
    compute_units=ct.ComputeUnit.ALL,
)
mlmodel.author = "GantMan/nsfw_model (MIT); converted for Sunshine"
mlmodel.license = "MIT"
mlmodel.short_description = f"GantMan nsfw_model MobileNetV2 1.4 224 @ {VERSION}: drawings / hentai / neutral / porn / sexy"
mlmodel.version = VERSION
mlmodel.save(OUT)

total = sum(os.path.getsize(os.path.join(r, f)) for r, _, fs in os.walk(OUT) for f in fs)
print(f"saved {OUT} ({total / 1e6:.1f} MB), version {VERSION}", flush=True)
