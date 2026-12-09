"""GantMan/nsfw_model MobileNetV2 1.4 224 (MIT) -> ONNX, the Windows client's alternative stage 2 model.

The same pinned release as iOS's `scripts/export-mobilenet-coreml.py`: five classes (drawings, hentai, neutral, porn,
sexy), about 24 MB in fp32 and ~10 ms a run on one CPU thread (Freepik int8: ~1 s). Converted with tf2onnx from the
release's SavedModel, with the input transposed to NCHW like the other two models, so `core::vision::model_input`
feeds it as is. It was trained on pixels / 255, so the app normalizes with mean 0 and std 1. Checked against
TensorFlow on fixed inputs before it's written. Needs Python 3.11, tensorflow-cpu 2.15, tf2onnx 1.16, onnx 1.16 and
onnxruntime; Linux is fine.

Usage: export-mobilenet-onnx.py [models/mobilenet-224.onnx]
Then upload it as the server's `win-mobilenet` slot (server README, "Windows models").
"""
import hashlib, io, os, sys, tempfile, urllib.request, zipfile
import numpy as np
import onnxruntime as ort
import tensorflow as tf
import tf2onnx

URL = "https://github.com/GantMan/nsfw_model/releases/download/1.1.0/nsfw_mobilenet_v2_140_224.zip"
ZIP_SHA256 = "57278dd5a158b7ad8cb4f8d32f26c5f836d0d038044a2119f76fecff7aa241e9"
SIZE = 224
LABELS = ["drawings", "hentai", "neutral", "porn", "sexy"]
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "models", "mobilenet-224.onnx")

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

# Keep the loaded model referenced: the signature's variables go with it.
model = tf.saved_model.load(os.path.join(work, "mobilenet_v2_140_224"))
serve = model.signatures["serving_default"]
spec = (tf.TensorSpec((1, SIZE, SIZE, 3), tf.float32, name="image"),)
tf2onnx.convert.from_function(
    tf.function(lambda x: serve(input=x)["prediction"]), input_signature=spec, opset=17,
    inputs_as_nchw=["image"], output_path=OUT,
)

session = ort.InferenceSession(OUT, providers=["CPUExecutionProvider"])
rng = np.random.default_rng(0)
worst = 0.0
for label, nhwc in [("grey", np.full((1, SIZE, SIZE, 3), 0.5, np.float32)), ("noise", rng.uniform(0, 1, (1, SIZE, SIZE, 3)).astype(np.float32))]:
    want = serve(input=tf.constant(nhwc))["prediction"].numpy()[0]
    got = session.run(None, {session.get_inputs()[0].name: nhwc.transpose(0, 3, 1, 2)})[0][0]
    worst = max(worst, float(np.abs(want - got).max()))
    print(f"{label}: tf {np.round(want, 4)} onnx {np.round(got, 4)}", flush=True)
assert worst < 1e-4, f"ONNX doesn't match TensorFlow ({worst})"
size = os.path.getsize(OUT)
sha = hashlib.sha256(open(OUT, "rb").read()).hexdigest()
print(f"saved {OUT} ({size / 1e6:.1f} MB), max |onnx - tf| = {worst:.2e}, sha256={sha}", flush=True)
