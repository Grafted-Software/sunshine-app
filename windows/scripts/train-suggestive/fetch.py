"""Downloads pick.py's candidates from Open Images' public copy into the data folder's hidden images\\ folder, in
rank order, until each bucket has its target (common.TARGETS). An image that isn't there (404) is replaced by the
bucket's next candidate. Files that are already downloaded are kept, so a stopped run carries on where it left off.
Prints counts only; no image is opened.

Usage: python fetch.py [--per-bucket N] [--buckets food,screens] [--connections 16]
Writes picks.tsv (the candidates that downloaded) next to candidates.tsv.
"""
import argparse
import concurrent.futures
import os
import urllib.error
import urllib.request

from common import TARGETS, data_dir, hide

URL = "https://open-images-dataset.s3.amazonaws.com/{}/{}.jpg"


def download(image_id, split, folder):
    """True when the image is on disk afterwards, False when Open Images doesn't have it, None when it failed."""
    path = os.path.join(folder, f"{image_id}.jpg")
    if os.path.exists(path):
        return True
    for _ in range(3):
        try:
            with urllib.request.urlopen(URL.format(split, image_id), timeout=60) as r:
                data = r.read()
            with open(path + ".part", "wb") as f:
                f.write(data)
            os.replace(path + ".part", path)
            return True
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                return False
        except OSError:
            continue
    return None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--per-bucket", type=int, default=0, help="override every bucket's target (for a quick test)")
    p.add_argument("--buckets", default="", help="only these buckets, comma-separated")
    p.add_argument("--connections", type=int, default=16)
    a = p.parse_args()
    root = data_dir()
    folder = os.path.join(root, "images")
    os.makedirs(folder, exist_ok=True)
    hide(folder)
    missing_path = os.path.join(root, "missing.txt")
    missing = set(open(missing_path).read().split()) if os.path.exists(missing_path) else set()

    header, *lines = open(os.path.join(root, "candidates.tsv"), encoding="utf-8").read().splitlines()
    rows = [line.split("\t") for line in lines]
    only = {b for b in a.buckets.split(",") if b}
    by_bucket = {}
    for row in rows:
        if not only or row[4] in only:
            by_bucket.setdefault(row[4], []).append(row)

    kept = []
    with concurrent.futures.ThreadPoolExecutor(a.connections) as pool:
        for bucket, candidates in by_bucket.items():
            target = a.per_bucket or TARGETS[bucket]
            got, gone, failed = 0, 0, 0
            for start in range(0, len(candidates), a.connections * 4):
                if got >= target:
                    break
                batch = [r for r in candidates[start:start + a.connections * 4] if r[0] not in missing]
                for row, ok in zip(batch, pool.map(lambda r: download(r[0], r[6], folder), batch)):
                    if ok and got < target:
                        got += 1
                        kept.append(row)
                    elif ok is False:
                        gone += 1
                        missing.add(row[0])
                    elif ok is None:
                        failed += 1
                if start // (a.connections * 4) % 8 == 7:
                    print(f"  {bucket}: {got} of {target}", flush=True)
            print(f"{bucket:10s} {got:5d} of {target} ({gone} not in Open Images' copy, {failed} failed)", flush=True)
    with open(missing_path, "w") as f:
        f.write("\n".join(sorted(missing)))
    # Rewritten only when it changes, so a finished fetch doesn't make the features look out of date.
    picks = os.path.join(root, "picks.tsv")
    text = header + "\n" + "".join("\t".join(r) + "\n" for r in kept)
    if not os.path.exists(picks) or open(picks, encoding="utf-8").read() != text:
        with open(picks, "w", encoding="utf-8") as f:
            f.write(text)
    print(f"{len(kept)} images in {folder}")


if __name__ == "__main__":
    main()
