#!/usr/bin/env python3
"""Keeps the images of an eval_pick list that exist: the first <limit> of each class (the spec's strata limits) whose
URL answers a HEAD request with 200. Open Images' public copy lacks many train images that the labels list (Oct 25:
about half of a pick 404'd), so pick with spare candidates (several times the strata limits) and trim with this. Sends
HEAD requests only: no image is downloaded. Stdlib only.

Usage: verify-list.py <picked.tsv> <spec.json> <out.tsv>
"""
import collections
import concurrent.futures
import http.client
import json
import sys
import urllib.error
import urllib.request

picked, spec_path, out = sys.argv[1:4]
limits = {s["label"]: s["limit"] for s in json.load(open(spec_path, encoding="utf-8"))["strata"]}
rows = [line.rstrip("\n").split("\t", 1) for line in open(picked, encoding="utf-8") if "\t" in line]


def exists(url):
    for _ in range(3):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method="HEAD"), timeout=30) as r:
                return r.status == 200
        except urllib.error.HTTPError as e:
            return False if e.code in (403, 404) else None
        except (OSError, http.client.HTTPException):
            # Dropped connections and timeouts: try again.
            continue
    return None


by_class = collections.defaultdict(list)
for cls, url in rows:
    by_class[cls].append(url)
kept, missing, unknown = collections.Counter(), collections.Counter(), 0
lines = []
with concurrent.futures.ThreadPoolExecutor(8) as pool:
    # Class by class in the list's (seeded) order, a batch at a time, until the class is full.
    for cls, urls in by_class.items():
        limit = limits.get(cls, 0)
        for start in range(0, len(urls), 32):
            if kept[cls] >= limit:
                break
            batch = urls[start:start + 32]
            for url, ok in zip(batch, pool.map(exists, batch)):
                if ok is None:
                    unknown += 1
                elif not ok:
                    missing[cls] += 1
                elif kept[cls] < limit:
                    kept[cls] += 1
                    lines.append(f"{cls}\t{url}")
with open(out, "w", encoding="utf-8") as f:
    f.write("".join(line + "\n" for line in lines))
for cls, limit in limits.items():
    print(f"{cls}: {kept[cls]} of {limit} ({missing[cls]} missing)")
if unknown:
    print(f"{unknown} couldn't be checked")
