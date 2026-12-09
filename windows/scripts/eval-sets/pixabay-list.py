"""Writes a blind-eval list (-List) from Pixabay search results: a "<class folder><tab><https url>" line per image.

    python pixabay-list.py pixabay.json pixabay.tsv [--key KEY] [--seed 1]

The key comes from --key or PIXABAY_KEY and is never printed or written. Pixabay asks that results be cached for 24
hours and that the API not be used for mass downloads, so:
  - a list younger than 24 hours is reused as is (--fresh lists again);
  - each search term is one request of up to 200 results, at most one request a second;
  - only URLs are written. blind_eval fetches each image into memory, scores it and drops it.
Photos use webformatURL (640 px, valid for 24 hours). A video counts by its poster frame: the thumbnail of its medium
rendition, one real frame of the clip. "vertical": true keeps portrait clips first, then fills with the rest.
Hits tagged with a minorTags or excludeTags word are left out. Standard library only.
"""

import argparse
import json
import os
import random
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://pixabay.com/api/"
DAY = 24 * 3600


def search(key, kind, query, s):
    params = {"key": key, "q": query[:100], "per_page": 200, "safesearch": "true" if s.get("safesearch", True) else "false"}
    if kind == "photo":
        params["image_type"] = "photo"
        if s.get("orientation"):
            params["orientation"] = s["orientation"]
    url = (API + "videos/" if kind == "video" else API) + "?" + urllib.parse.urlencode(params)
    for attempt in range(1, 6):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "soulair-blind-eval"}), timeout=60) as r:
                return json.loads(r.read()).get("hits", [])
        except urllib.error.HTTPError as e:
            # The URL holds the key, so only the status is shown.
            if e.code == 429 and attempt < 5:
                time.sleep(30)
                continue
            sys.exit(f"Pixabay search failed (http {e.code}){': check the key' if e.code in (400, 401, 403) else ''}")
        except (urllib.error.URLError, TimeoutError):
            if attempt == 5:
                sys.exit("Pixabay didn't answer")
            time.sleep(5)
    return []


def tags(hit):
    return {t.strip().lower() for t in hit.get("tags", "").split(",")}


def blocked(hit, words):
    # A tag matches a word on its own or as one of its words ("little girl" has "girl").
    return any(t in words or set(t.split()) & words for t in tags(hit))


def image_url(kind, hit):
    if kind == "photo":
        return hit.get("webformatURL")
    rendition = (hit.get("videos") or {}).get("medium") or {}
    return rendition.get("thumbnail")


def is_vertical(hit):
    rendition = (hit.get("videos") or {}).get("medium") or {}
    return rendition.get("height", 0) > rendition.get("width", 0)


def main():
    a = argparse.ArgumentParser()
    a.add_argument("spec")
    a.add_argument("out")
    a.add_argument("--key", default=os.environ.get("PIXABAY_KEY"))
    a.add_argument("--seed", type=int, default=1)
    a.add_argument("--fresh", action="store_true")
    a = a.parse_args()
    if not a.fresh and os.path.exists(a.out) and time.time() - os.path.getmtime(a.out) < DAY:
        print(f"{a.out} is under 24 hours old: reused (--fresh lists again)")
        return
    if not a.key:
        sys.exit("pass --key or set PIXABAY_KEY (free at pixabay.com/api/docs)")
    spec = json.load(open(a.spec, encoding="utf-8"))
    minors = {w.lower() for w in spec.get("minorTags", [])}
    rng = random.Random(a.seed)
    seen, lines = set(), []
    for s in spec["sets"]:
        kind, cls = s["kind"], s["class"]
        words = minors | {w.lower() for w in s.get("excludeTags", [])}
        pool, dropped = [], 0
        for q in s["queries"]:
            for hit in search(a.key, kind, q, s):
                url = image_url(kind, hit)
                if not url or hit.get("id") in seen:
                    continue
                if blocked(hit, words):
                    dropped += 1
                    continue
                seen.add(hit.get("id"))
                pool.append((hit, url))
            time.sleep(1)
        rng.shuffle(pool)
        if kind == "video" and s.get("vertical"):
            pool.sort(key=lambda p: not is_vertical(p[0]))  # stable: portrait clips first, each group still shuffled
        kept = pool[: s.get("limit", 200)]
        lines += [f"{cls}\t{url}" for _, url in kept]
        vertical = f", {sum(is_vertical(h) for h, _ in kept)} portrait" if kind == "video" else ""
        print(f"{cls}: {len(kept)} kept of {len(pool)} found{vertical}; {dropped} left out by tag")
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(f"{len(lines)} lines: {a.out}")


if __name__ == "__main__":
    main()
