#!/usr/bin/env python3
"""Inputs for the Mac blind evaluation (BlindEval/, Codemagic workflow `ios-blind-eval`). Stdlib only.

  blind-eval-ios.py fetch <dir> [--slots stage2,mobilenet]
      `--slots` picks the manifest slots (the Safari-only run takes `soulair-vision`, the add-on's built model).
      Fetches the server's iOS tuning and both stage 2 models from the R2 bucket `soulair-models`, as the app gets
      them from GET /v1/config?client=ios and GET /v1/model: config/tuning-ios.json (else config/tuning.json) to
      <dir>/tuning-ios.json, and the `stage2` and `mobilenet` slots of models/manifest.json, checked for size and
      SHA-256 and unpacked to <dir>/<name>.mlpackage (the "soulairmodel" format, scripts/pack-model.py). Needs
      R2_ACCOUNT_ID, R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY (an R2 API token with Object Read on the bucket).

  blind-eval-ios.py fetch-object <key> <out file> <sha256>
      One object from the same bucket, checked for SHA-256: the soulair-vision add-on's weights for
      scripts/export-soulair-vision-coreml.py (plan Task 8).

  blind-eval-ios.py list <out.tsv> [--tsv <list.tsv> --per-class N]... [--spec <hf spec.json> --limit N]... [--seed 1]
      Writes a "<class folder><tab><https url>" list (windows/scripts/eval-sets/README.md): the first N of each class
      from a list (lists are in a seeded random order), and up to N rows a class from a Hugging Face spec, listed
      through the dataset viewer API with HF_TOKEN. Only URLs are written; no image is downloaded here, and nothing
      but counts is printed.
"""
import datetime
import hashlib
import hmac
import json
import os
import random
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BUCKET = "soulair-models"
SLOTS = ["stage2", "mobilenet"]
MAGIC = b"SLRMDL01"


def r2_get(key):
    """A signed GET (SigV4, region "auto") of one object; the open response."""
    account, access, secret = (os.environ[k] for k in ("R2_ACCOUNT_ID", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY"))
    host = f"{account}.r2.cloudflarestorage.com"
    path = f"/{BUCKET}/" + urllib.parse.quote(key, safe="/")
    now = datetime.datetime.now(datetime.timezone.utc)
    stamp, day = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d")
    headers = f"host:{host}\nx-amz-content-sha256:UNSIGNED-PAYLOAD\nx-amz-date:{stamp}\n"
    signed = "host;x-amz-content-sha256;x-amz-date"
    canonical = f"GET\n{path}\n\n{headers}\n{signed}\nUNSIGNED-PAYLOAD"
    scope = f"{day}/auto/s3/aws4_request"
    to_sign = f"AWS4-HMAC-SHA256\n{stamp}\n{scope}\n{hashlib.sha256(canonical.encode()).hexdigest()}"
    k = ("AWS4" + secret).encode()
    for part in (day, "auto", "s3", "aws4_request"):
        k = hmac.new(k, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(k, to_sign.encode(), hashlib.sha256).hexdigest()
    request = urllib.request.Request(f"https://{host}{path}", headers={
        "x-amz-content-sha256": "UNSIGNED-PAYLOAD",
        "x-amz-date": stamp,
        "Authorization": f"AWS4-HMAC-SHA256 Credential={access}/{scope}, SignedHeaders={signed}, Signature={signature}",
    })
    return urllib.request.urlopen(request, timeout=120)


def unpack(bundle, out_dir, name):
    """A "soulairmodel" bundle into <out_dir>/<name>.mlpackage, as Stage2ModelStore.unpack does."""
    with open(bundle, "rb") as f:
        assert f.read(len(MAGIC)) == MAGIC, "not a soulairmodel bundle"
        header = json.loads(f.read(int.from_bytes(f.read(4), "big")))
        base = f.tell()
        package = os.path.join(out_dir, f"{name}.mlpackage")
        root = os.path.realpath(package)
        for entry in header["files"]:
            target = os.path.realpath(os.path.join(package, entry["path"]))
            assert target.startswith(root + os.sep), f"bad path in bundle: {entry['path']}"
            os.makedirs(os.path.dirname(target), exist_ok=True)
            f.seek(base + entry["offset"])
            with open(target, "wb") as out:
                left = entry["size"]
                while left:
                    chunk = f.read(min(left, 1 << 20))
                    assert chunk, "bundle ends early"
                    out.write(chunk)
                    left -= len(chunk)
    return package


def fetch(out_dir, slots=SLOTS):
    os.makedirs(out_dir, exist_ok=True)
    for key in ("config/tuning-ios.json", "config/tuning.json"):
        try:
            data = r2_get(key).read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                continue
            raise
        json.loads(data)
        with open(os.path.join(out_dir, "tuning-ios.json"), "wb") as f:
            f.write(data)
        print(f"tuning: {key} ({json.loads(data).get('version', 'no version')})", flush=True)
        break
    else:
        print("tuning: none on the server; built-in defaults", flush=True)
    manifest = json.loads(r2_get("models/manifest.json").read())
    for slot in slots:
        m = manifest[slot]
        bundle = os.path.join(out_dir, m["key"].rsplit("/", 1)[-1] + ".part")
        digest, size = hashlib.sha256(), 0
        with r2_get("models/" + m["key"]) as response, open(bundle, "wb") as out:
            while chunk := response.read(1 << 20):
                digest.update(chunk)
                size += len(chunk)
                out.write(chunk)
        assert size == m["bytes"] and digest.hexdigest() == m["sha256"], f"{slot}: size or SHA-256 doesn't match"
        unpack(bundle, out_dir, m["name"])
        os.remove(bundle)
        print(f"model: {slot} {m['name']} {m['version']} ({size / 1e6:.1f} MB)", flush=True)


def fetch_object(key, out, sha256):
    data = r2_get(key).read()
    assert hashlib.sha256(data).hexdigest() == sha256, f"{key}: SHA-256 doesn't match"
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "wb") as f:
        f.write(data)
    print(f"{key}: {len(data)} bytes, SHA-256 checked", flush=True)


VIEWER = "https://datasets-server.huggingface.co"


def viewer(endpoint, query):
    headers = {"Authorization": f"Bearer {os.environ['HF_TOKEN']}"} if os.environ.get("HF_TOKEN") else {}
    url = f"{VIEWER}/{endpoint}?{urllib.parse.urlencode(query)}"
    # The viewer can fail most requests for hours on its side (docs/LEARNINGS.md), so up to 15 tries, as
    # windows/scripts/blind-eval.ps1 does.
    for attempt in range(1, 16):
        try:
            return json.loads(urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120).read())
        except urllib.error.HTTPError as e:
            if attempt == 15 or (e.code != 429 and e.code < 500):
                sys.exit(f"dataset request failed (http {e.code}); a gated dataset needs HF_TOKEN and its terms accepted")
            print(f"  dataset viewer: http {e.code}, trying again ({attempt} of 15)", flush=True)
        except (urllib.error.URLError, TimeoutError):
            # /filter can take a while the first time a dataset is filtered.
            if attempt == 15:
                raise
        time.sleep(min(20, 2 ** attempt))


def spec_lines(spec, limit, seed):
    """As scripts\\blind-eval.ps1 lists a spec: each class's filter, random chunks of 10 rows, splits in order."""
    pairs = []
    if spec.get("classes"):
        for value, cls in spec["classes"].items():
            if "=" in value:
                where = value
            elif value.lstrip("-").isdigit():
                where = f'"{spec["label"]}"={value}'
            else:
                where = f'"{spec["label"]}"=\'' + value.replace("'", "''") + "'"
            pairs.append((where, cls))
    else:
        pairs.append((None, spec["class"]))
    splits = spec.get("splits") or [spec.get("split", "train")]
    lines = []
    for where, cls in pairs:
        got = []
        for split in splits:
            if len(got) >= limit:
                break
            query = {"dataset": spec["dataset"], "config": spec.get("config", "default"), "split": split}
            endpoint = "rows"
            if where:
                endpoint, query["where"] = "filter", where
            total = viewer(endpoint, {**query, "offset": 0, "length": 1})["num_rows_total"]
            starts = list(range(0, max(1, -(-total // 10))))
            random.Random(seed).shuffle(starts)
            for start in starts:
                if len(got) >= limit:
                    break
                for row in viewer(endpoint, {**query, "offset": start * 10, "length": 10})["rows"]:
                    cell = row["row"].get(spec["image"])
                    src = cell if isinstance(cell, str) else (cell or {}).get("src")
                    if src and src.startswith("https://") and len(got) < limit:
                        got.append(f"{cls}\t{src}")
        print(f"{spec['dataset']}: {len(got)} {cls}", flush=True)
        lines += got
    return lines


def list_cmd(argv):
    out, rest = argv[0], argv[1:]
    seed = 1
    if "--seed" in rest:
        i = rest.index("--seed")
        seed = int(rest[i + 1])
        del rest[i:i + 2]
    lines = []
    while rest:
        flag, path, count_flag, count = rest[:4]
        rest = rest[4:]
        n = int(count)
        if flag == "--tsv" and count_flag == "--per-class":
            taken = {}
            for line in open(path, encoding="utf-8"):
                cls, _, url = line.rstrip("\n").partition("\t")
                local = url.startswith("http://127.0.0.1:")  # unsafebench-serve.py
                if (url.startswith("https://") or local) and taken.get(cls, 0) < n:
                    taken[cls] = taken.get(cls, 0) + 1
                    lines.append(f"{cls}\t{url}")
            for cls, k in sorted(taken.items()):
                print(f"{os.path.basename(path)}: {k} {cls}", flush=True)
        elif flag == "--spec" and count_flag == "--limit":
            lines += spec_lines(json.load(open(path, encoding="utf-8")), n, seed)
        else:
            sys.exit(__doc__)
    with open(out, "w", encoding="utf-8") as f:
        f.write("".join(line + "\n" for line in lines))
    print(f"{len(lines)} images listed", flush=True)


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "fetch":
        if "--slots" in sys.argv:
            fetch(sys.argv[2], sys.argv[sys.argv.index("--slots") + 1].split(","))
        else:
            fetch(sys.argv[2])
    elif len(sys.argv) >= 5 and sys.argv[1] == "fetch-object":
        fetch_object(sys.argv[2], sys.argv[3], sys.argv[4])
    elif len(sys.argv) >= 3 and sys.argv[1] == "list":
        list_cmd(sys.argv[2:])
    else:
        sys.exit(__doc__)
