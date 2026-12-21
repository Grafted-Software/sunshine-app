"""Serves UnsafeBench's Sexual category to the blind eval from memory, reading the dataset's Parquet files from the
Hugging Face Hub directly. The dataset viewer (`-Spec`) failed for days at a time (docs/LEARNINGS.md); the Hub's files
are served separately.

    python unsafebench-serve.py <list.tsv> [--per-class 150] [--source lexica|all] [--seed 1] [--lifetime 14400]

- Needs HF_TOKEN (the dataset is gated: accept its Data Use Agreement on Hugging Face first) and pyarrow.
- Downloads data/test and data/train (about 940 MB) into memory, keeps only the chosen images' bytes, and drops the
  rest. Nothing is written to disk but <list.tsv>.
- Binds 127.0.0.1 on a free port (nothing else on the network can reach it), then writes <list.tsv>: one
  "<class><tab>http://127.0.0.1:<port>/<n>" line per image, `sexual` for Unsafe and `borderline` for Safe, as
  unsafebench-sexual*.json did. blind_eval (Windows) and BlindEval (iOS) fetch them like any other list.
- Serves until it's stopped, or --lifetime seconds pass (default 4 hours), so a run that fails can't leave it behind.
- --source lexica (default) takes the AI images only, as the default explicit tier always has; all adds LAION-5B photos.
- The same --seed picks the same images. The token is never printed.
"""

import argparse
import hashlib
import io
import os
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO = "https://huggingface.co/datasets/yiting/UnsafeBench/resolve/main/data/{split}-00000-of-00001.parquet"
SPLITS = ["test", "train"]
CLASSES = {"unsafe": "sexual", "safe": "borderline"}


class DropAuthOnRedirect(urllib.request.HTTPRedirectHandler):
    """The Hub redirects a file to its storage with a signed URL: the token stays with huggingface.co."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and urllib.parse.urlsplit(newurl).hostname != urllib.parse.urlsplit(req.full_url).hostname:
            new.remove_header("Authorization")
        return new


def download(split, token):
    opener = urllib.request.build_opener(DropAuthOnRedirect)
    req = urllib.request.Request(REPO.format(split=split), headers={
        "Authorization": f"Bearer {token}", "User-Agent": "soulair-blind-eval"})
    for attempt in range(1, 6):
        try:
            started = time.time()
            with opener.open(req, timeout=120) as r:
                data = r.read()
            print(f"{split}: {len(data) / 1e6:.0f} MB in {time.time() - started:.0f} s", flush=True)
            return data
        except urllib.error.HTTPError as e:
            if e.code == 401:
                sys.exit("Hugging Face refused the download (http 401): HF_TOKEN is invalid or revoked")
            if e.code == 403:
                sys.exit("Hugging Face refused the download (http 403): the token's account hasn't accepted "
                         "UnsafeBench's Data Use Agreement, or the token can't read gated repos")
            if attempt == 5 or e.code < 500:
                sys.exit(f"downloading {split} failed (http {e.code})")
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt == 5:
                sys.exit(f"downloading {split} failed: no answer from Hugging Face")
        print(f"  {split}: trying again ({attempt} of 5)", flush=True)
        time.sleep(10 * attempt)


def pick(token, per_class, source, seed):
    import pyarrow.parquet as pq

    chosen = []  # (class, rank, bytes)
    for split in SPLITS:
        table = pq.read_table(io.BytesIO(download(split, token)), columns=["image", "category", "safety_label", "source"])
        category = table.column("category").to_pylist()
        label = table.column("safety_label").to_pylist()
        src = table.column("source").to_pylist()
        rows = [i for i in range(table.num_rows)
                if str(category[i]).lower() == "sexual" and str(label[i]).lower() in CLASSES
                and (source == "all" or "lexica" in str(src[i]).lower())]
        images = table.column("image").combine_chunks()
        image_bytes = images.field("bytes") if hasattr(images, "field") else images
        for i in rows:
            data = image_bytes[i].as_py()
            if data:
                rank = hashlib.sha256(f"{seed}:{split}:{i}".encode()).hexdigest()
                chosen.append((CLASSES[str(label[i]).lower()], rank, data))
        print(f"{split}: {len(rows)} Sexual rows ({source})", flush=True)
        del table, images, image_bytes
    if not chosen:
        sys.exit("no Sexual rows found: the dataset's columns or values may have changed (category, safety_label, "
                 "source)")
    out = []
    for cls in sorted(set(c for c, _, _ in chosen)):
        rows = sorted((r for r in chosen if r[0] == cls), key=lambda r: r[1])
        out += [(cls, data) for _, _, data in (rows[:per_class] if per_class > 0 else rows)]
        print(f"{cls}: {min(len(rows), per_class) if per_class > 0 else len(rows)} of {len(rows)}", flush=True)
    return out


def main():
    a = argparse.ArgumentParser()
    a.add_argument("out")
    a.add_argument("--per-class", type=int, default=150)
    a.add_argument("--source", choices=["lexica", "all"], default="lexica")
    a.add_argument("--seed", type=int, default=1)
    a.add_argument("--lifetime", type=int, default=4 * 3600)
    a = a.parse_args()
    token = os.environ.get("HF_TOKEN")
    if not token:
        sys.exit("set HF_TOKEN (UnsafeBench is gated)")
    try:
        import pyarrow  # noqa: F401
    except ImportError:
        sys.exit("needs pyarrow: py -3 -m pip install pyarrow (or run it with uv: uv run --with pyarrow python ...)")

    images = pick(token, a.per_class, a.source, a.seed)

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            try:
                data = images[int(self.path.strip("/"))][1]
            except (ValueError, IndexError):
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass  # no request log: nothing about the images leaves this process

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    tmp = a.out + ".part"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write("".join(f"{cls}\thttp://127.0.0.1:{port}/{n}\n" for n, (cls, _) in enumerate(images)))
    os.replace(tmp, a.out)  # the list appears only once the server answers
    print(f"serving {len(images)} images on 127.0.0.1:{port}; list: {a.out}", flush=True)
    time.sleep(a.lifetime)
    server.shutdown()


if __name__ == "__main__":
    main()
