"""Scores eval lists with a sentence-transformers embedder (backbones.py, e.g. embeddinggemma2) outside the app's
stack, so a model that can't run there yet can be compared with it on the same images (Dec 19).

Each picture is fetched into memory (following redirects), hashed as blind_eval does (the first 8 bytes of the
SHA-256 of its bytes: the `id` the stack's results use), shown to the embedder whole, as Marqo's 384 input
(backbones.Backbone, as features.py feeds it), and dropped. Nothing but numbers is written.

  python score-lists.py --list a.tsv --list b.tsv [--want tiers.jsonl.gz ...] [--limit-per-class N]
                        [--zeroshot embeddinggemma2,siglip2-b16 --prompts prompts.json]
                        [--head head.pt --backbone embeddinggemma2] [--variants bf16,w8,w4,t140]
                        [--embeddings emb.npz] --out scores.jsonl

  --list   "<class><tab><url or path>" lines (blind_eval's lists; UnsafeBench's served list works too)
  --want   the stack's tiers or results (jsonl, gzipped or not): only pictures whose id and class are there are
           kept, and a class stops once all of its ids are found, so both sides score the same pictures
  --limit-per-class  at most N pictures a class (a smoke test)
  --head   an add-on head trained on --backbone's features (train.py): its outputs are recorded as `head`; the
           picture goes through Marqo's 384 input, as in training
  --zeroshot  models with a text side (backbones.ZEROSHOT), each shown the picture whole in its own preprocessing;
           several in one pass fetch each picture once
  --prompts  {"prompts": {"<name>": ["text", ...]}, "tau"?: t}: each picture's cosine with every text, the best per
           name (or with "tau" a soft maximum, t * log sum exp(cos / t), recorded as zs_tau), per model, as `zs`
           (EmbeddingGemma 2's texts get its retrieval-query prompt)

  --variants  smaller versions of EmbeddingGemma 2 (quant.py: w8, w6, w4, w4g32, w4c, v4c+l6, t140, t70, joined with +), each
           scoring every picture with the head and zero-shot; the first must be bf16. Only with EmbeddingGemma 2 as
           the head's backbone and/or the only zero-shot model
  --embeddings  also save each picture's whole-picture embedding (bf16 variant) as float16, keyed by id and class,
           so prompt changes can be replayed without the pictures

Writes one line per picture: {"id", "label", "head": [...], "zs": {"<model>": {"<name>": cosine}}}, plus with
--variants "v": {"<variant>": {"head", "zs", "cos"}} where cos is the variant's whole-picture embedding against
bf16's (the top-level head and zs are bf16's). Prints counts only.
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

from backbones import Backbone, zeroshot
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
    p.add_argument("--zeroshot", default="")
    p.add_argument("--backbone", default="embeddinggemma2")
    p.add_argument("--fetchers", type=int, default=16)
    p.add_argument("--batch", type=int, default=32)
    p.add_argument("--variants", default="")
    p.add_argument("--embeddings")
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

    bb = head = None
    if a.head:
        from rescore import load_head

        bb = Backbone(a.backbone).eval()
        head = load_head(a.head)
    models = [m.strip() for m in a.zeroshot.split(",") if m.strip()]
    if models and not a.prompts:
        raise SystemExit("--zeroshot needs --prompts")
    zs = {}
    for m in models:
        # The head's own embedder, when it is one of them, isn't loaded twice.
        zs[m] = bb.model if bb is not None and m == a.backbone and hasattr(bb.model, "texts") else zeroshot(m)
    names, text_emb, tau = [], {}, None
    if models:
        with open(a.prompts, encoding="utf-8") as f:
            spec = json.load(f)
        prompts = spec["prompts"]
        tau = spec.get("tau")
        names = list(prompts)
        flat = [(n, t) for n in names for t in prompts[n]]
        owner = [names.index(n) for n, _ in flat]
        for m in models:
            text_emb[m] = torch.nn.functional.normalize(zs[m].texts([t for _, t in flat]), dim=1)
    if bb is None and not models:
        raise SystemExit("nothing to score: pass --head or --zeroshot")
    variants = [v.strip() for v in a.variants.split(",") if v.strip()] or ["bf16"]
    gemma = bb.model if bb is not None else (zs.get("embeddinggemma2") if models else None)
    switch = None
    if a.variants:
        from quant import Variants

        if (bb is not None and a.backbone != "embeddinggemma2") or any(m != "embeddinggemma2" for m in models):
            raise SystemExit("--variants works with EmbeddingGemma 2 only")
        switch = Variants(gemma.st, variants)
        print(f"{len(variants)} variants; {switch.parameters_rounded() / 1e6:.0f}M parameters rounded", flush=True)
        for v in variants:
            print(f"  {v}: rounded layers {switch.megabytes(v):.0f} MB", flush=True)
    whole = "embeddinggemma2" if "embeddinggemma2" in models else (models[0] if models else None)
    if a.embeddings and whole is None:
        raise SystemExit("--embeddings needs a zero-shot model")
    saved_ids, saved_emb = [], []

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
                x = None
                if bb is not None:
                    x = app_input(torch.from_numpy(np.asarray(img, dtype=np.float32)).permute(2, 0, 1))
                pics.append((pid, label, x, img))
                if a.want:
                    found[label].add(pid)
                kept[label] = kept.get(label, 0) + 1
            if not pics:
                continue
            per = {}
            for v in variants:
                if switch is not None:
                    switch.apply(v)
                h, best, emb = None, {}, None
                with torch.no_grad():
                    if head is not None:
                        e = bb(torch.stack([p_[2] for p_ in pics])).float().cpu()
                        h = torch.sigmoid(head(e)).tolist()
                    for m in models:
                        e = torch.nn.functional.normalize(zs[m].pictures([p_[3] for p_ in pics]), dim=1)
                        if m == whole:
                            emb = e
                        sims = e @ text_emb[m].T
                        b = torch.full((len(pics), len(names)), -1.0)
                        for n in range(len(names)):
                            cols = [j for j, o in enumerate(owner) if o == n]
                            x = sims[:, cols].double()
                            # A soft maximum when the prompts file sets "tau" (Dec 19: steadier than the single best).
                            b[:, n] = (tau * torch.logsumexp(x / tau, 1) if tau else x.max(1).values).float()
                        best[m] = b
                per[v] = (h, best, emb)
            ref_emb = per[variants[0]][2]
            if a.embeddings and ref_emb is not None:
                saved_ids += [f"{pid}\t{label}" for pid, label, _, _ in pics]
                saved_emb.append(ref_emb.half().numpy())

            def fields(v, i):
                h, best, emb = per[v]
                f = {}
                if h is not None:
                    f["head"] = [round(x, 6) for x in h[i]]
                if models:
                    f["zs"] = {m: {n: round(float(best[m][i, k]), 6) for k, n in enumerate(names)} for m in models}
                    if tau:
                        f["zs_tau"] = tau
                if emb is not None and ref_emb is not None:
                    f["cos"] = round(float(emb[i] @ ref_emb[i]), 6)
                return f

            for i, (pid, label, _, _) in enumerate(pics):
                rec = {"id": pid, "label": label}
                top = fields(variants[0], i)
                top.pop("cos", None)
                rec.update(top)
                if switch is not None:
                    rec["v"] = {v: fields(v, i) for v in variants}
                out.write(json.dumps(rec) + "\n")
            done += len(pics)
            out.flush()
            if done % 500 < len(pics):
                print(f"  {done} pictures scored ({(time.time() - started) / 60:.0f} min)", flush=True)
    out.close()
    if a.embeddings:
        np.savez_compressed(a.embeddings, ids=np.array(saved_ids),
                            emb=np.concatenate(saved_emb) if saved_emb else np.zeros((0, 768), np.float16))
    lost = sum(len(want[k]) - len(found[k]) for k in want) if a.want else 0
    print(f"done: {done} pictures in {(time.time() - started) / 60:.0f} min; {missing} couldn't be fetched, "
          f"{undecodable} couldn't be decoded" + (f"; {lost} wanted pictures not found" if a.want else ""), flush=True)


if __name__ == "__main__":
    main()
