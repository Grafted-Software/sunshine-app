"""Scores eval lists with a sentence-transformers embedder (backbones.py, e.g. embeddinggemma2) outside the app's
stack, so a model that can't run there yet can be compared with it on the same images (Dec 19).

Each picture is fetched into memory (following redirects), hashed as blind_eval does (the first 8 bytes of the
SHA-256 of its bytes: the `id` the stack's results use), shown to the embedder whole, as Marqo's 384 input
(backbones.Backbone, as features.py feeds it), and dropped. Nothing but numbers is written.

  python score-lists.py --list a.tsv --list b.tsv [--want tiers.jsonl.gz ...] [--limit-per-class N]
                        [--head head.pt] [--prompts prompts.json] --out scores.jsonl

  --list   "<class><tab><url or path>" lines (blind_eval's lists; UnsafeBench's served list works too)
  --want   the stack's tiers or results (jsonl, gzipped or not): only pictures whose id and class are there are
           kept, and a class stops once all of its ids are found, so both sides score the same pictures
  --limit-per-class  at most N pictures a class (a smoke test)
  --head   an add-on head trained on this backbone's features (train.py): its outputs are recorded as `head`
  --prompts  {"prompts": {"<name>": ["text", ...]}}: each picture's cosine with every text, the best per name, as
           `zs` (zero-shot); texts get the model's retrieval-query prompt

Writes one line per picture: {"id", "label", "head": [...], "zs": {"<name>": cosine}}. Prints counts only.
"""
import argparse
import concurrent.futures
import gzip
import hashlib
import io
import json
import sys
import time
import urllib.request

import numpy as np
import torch
from PIL import Image

from backbones import Backbone
from common import app_input

MAX_IMAGE = 30 * 1024 * 1024


def lines(path):
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8") as f:
        for line in f:
            if line.strip():
                yield json.loads(line)


def fetch(src):
    try:
        if not src.startswith(("https://", "http://")):
            with open(src, "rb") as f:
                return f.read()
        req = urllib.request.Request(src, headers={"User-Agent": "Mozilla/5.0 (sunshine-eval)"})
        with urllib.request.urlopen(req, timeout=30) as r:
            if r.status != 200:
                return None
            data = r.read(MAX_IMAGE + 1)
            return data if len(data) <= MAX_IMAGE else None
    except Exception:
        return None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--list", action="append", required=True)
    p.add_argument("--want", action="append", default=[])
    p.add_argument("--limit-per-class", type=int, default=0)
    p.add_argument("--head")
    p.add_argument("--prompts")
    p.add_argument("--backbone", default="embeddinggemma2")
    p.add_argument("--fetchers", type=int, default=16)
    p.add_argument("--batch", type=int, default=32)
    p.add_argument("--out", required=True)
    a = p.parse_args()

    want = {}
    for path in a.want:
        for r in lines(path):
            want.setdefault(r["label"], set()).add(r["id"])
    rows = []
    for path in a.list:
        with open(path, encoding="utf-8") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 2 and parts[1]:
                    rows.append((parts[0], parts[1]))
    if a.want:
        rows = [r for r in rows if r[0] in want]
    print(f"{len(rows)} list rows; {sum(map(len, want.values()))} wanted pictures", flush=True)

    bb = Backbone(a.backbone).eval()
    head = None
    if a.head:
        from rescore import load_head

        head = load_head(a.head)
    names, text_emb = [], None
    if a.prompts:
        with open(a.prompts, encoding="utf-8") as f:
            prompts = json.load(f)["prompts"]
        names = list(prompts)
        flat = [(n, t) for n in names for t in prompts[n]]
        text_emb = torch.nn.functional.normalize(bb.model.texts([t for _, t in flat]), dim=1)
        owner = [names.index(n) for n, _ in flat]

    found = {k: set() for k in want}
    kept = {}
    started, done, missing, undecodable = time.time(), 0, 0, 0
    out = open(a.out, "w", encoding="utf-8")

    def needed(label):
        if a.limit_per_class and kept.get(label, 0) >= a.limit_per_class:
            return False
        return not a.want or len(found[label]) < len(want[label])

    pos = 0
    with concurrent.futures.ThreadPoolExecutor(a.fetchers) as pool:
        while pos < len(rows):
            batch = []
            while pos < len(rows) and len(batch) < a.batch:
                if needed(rows[pos][0]):
                    batch.append(rows[pos])
                pos += 1
            if not batch:
                continue
            pics = []
            for (label, _), data in zip(batch, pool.map(lambda r: fetch(r[1]), batch)):
                if data is None:
                    missing += 1
                    continue
                pid = hashlib.sha256(data).digest()[:8].hex()
                if a.want and (pid not in want[label] or pid in found[label]):
                    continue
                if not needed(label):
                    continue
                try:
                    img = Image.open(io.BytesIO(data)).convert("RGB")
                except Exception:
                    undecodable += 1
                    continue
                del data
                rgb = torch.from_numpy(np.asarray(img, dtype=np.float32)).permute(2, 0, 1)
                pics.append((pid, label, app_input(rgb)))
                if a.want:
                    found[label].add(pid)
                kept[label] = kept.get(label, 0) + 1
            if not pics:
                continue
            with torch.no_grad():
                e = bb(torch.stack([x for _, _, x in pics])).float().cpu()
                h = torch.sigmoid(head(e)).tolist() if head is not None else None
                if text_emb is not None:
                    sims = torch.nn.functional.normalize(e, dim=1) @ text_emb.T
                    best = torch.full((len(pics), len(names)), -1.0)
                    for j, n in enumerate(owner):
                        best[:, n] = torch.maximum(best[:, n], sims[:, j])
            for i, (pid, label, _) in enumerate(pics):
                rec = {"id": pid, "label": label}
                if h is not None:
                    rec["head"] = [round(v, 6) for v in h[i]]
                if text_emb is not None:
                    rec["zs"] = {n: round(float(best[i, k]), 6) for k, n in enumerate(names)}
                out.write(json.dumps(rec) + "\n")
            done += len(pics)
            out.flush()
            if done % 500 < len(pics):
                print(f"  {done} pictures scored ({(time.time() - started) / 60:.0f} min)", flush=True)
    out.close()
    lost = sum(len(want[k]) - len(found[k]) for k in want) if a.want else 0
    print(f"done: {done} pictures in {(time.time() - started) / 60:.0f} min; {missing} couldn't be fetched, "
          f"{undecodable} couldn't be decoded" + (f"; {lost} wanted pictures not found" if a.want else ""), flush=True)


if __name__ == "__main__":
    main()
