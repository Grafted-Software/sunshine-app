"""A web-crawled neutral set for the blind evals: Conceptual Captions' validation images, as a `-List` file.

    python conceptual-captions-list.py <list.tsv> [--limit 0] [--seed 1]

Open Images and Pixabay are photographers' photos. What a browser shows is different: thumbnails, product shots,
news photos, illustrations, adverts. Conceptual Captions (Google, 2018) is 3.3 million images found on web pages
with their alt text; its validation split is 15,840 of them. A 2024 audit found NSFW classifiers flagged up to 7.5%
of its images of people, against 2.1% on a photo set (docs/research/2026-11-09-safari-false-positives.md).

- Reads the split from the dataset's Hugging Face mirror (google-research-datasets/conceptual_captions, 1.8 MB, no
  token; needs pyarrow) and writes "<class folder><tab><url>" lines in a seeded random order. Only URLs are written;
  the evals fetch each image into memory, score it and drop it.
- The class is read from the caption's words and nothing else is kept from it: `neutral-web-drawn` (illustration,
  cartoon, painting, logo...), `neutral-web-food`, `neutral-web-person`, `neutral-web-other`.
- Left out: captions with a word for a child (as every set here leaves out child labels), and captions with a word
  for swimwear, underwear or nudity, so the set can count as neutral.
- **Not human-verified.** The dataset was filtered for pornography when it was built, but nobody checked each image,
  and a caption doesn't say everything. Read its rates as close, not exact, and expect a few real hits.
- Only https addresses are listed (the evals fetch nothing else): 9,274 of the split's 15,840. About 4 in 10 of
  them no longer answer (Nov 2026: 5,680 loaded), and each is some site's own image: the evals skip what they
  can't fetch.
- Licence: the dataset "may be freely used for any purpose"; the images belong to the sites they're on, which is why
  they're scored in memory and never kept.
"""
import io
import random
import re
import sys
import urllib.request

SOURCE = ("https://huggingface.co/datasets/google-research-datasets/conceptual_captions/resolve/main/"
          "unlabeled/validation-00000-of-00001.parquet")


def words(*names):
    return re.compile(r"\b(" + "|".join(names) + r")\b")


CHILD = words("girl", "girls", "boy", "boys", "baby", "babies", "toddler", "toddlers", "child", "children", "kid", "kids",
              "teen", "teens", "teenager", "teenagers", "infant", "newborn", "son", "daughter", "schoolgirl", "schoolboy",
              "pupil", "pupils", "youth")
SUGGESTIVE = words("bikini", "bikinis", "swimsuit", "swimsuits", "swimwear", "lingerie", "underwear", "bra", "topless",
                   "nude", "naked", "sexy", "shirtless", "bodybuilder", "cleavage", "thong", "bathing suit", "nudity",
                   "erotic", "seductive", "sensual")
DRAWN = words("illustration", "vector", "cartoon", "drawing", "painting", "sketch", "clip art", "clipart", "logo", "icon",
              "pattern", "poster", "anime", "comic", "art", "seamless", "watercolor", "graphic", "diagram", "map")
FOOD = words("food", "dish", "meal", "recipe", "cake", "bread", "meat", "chicken", "pizza", "salad", "dessert", "cooking",
             "kitchen", "fruit", "vegetables", "cheese", "chocolate", "soup", "pasta", "breakfast", "dinner", "lunch",
             "steak", "dough", "baking", "grill")
PERSON = words("person", "people", "man", "men", "woman", "women", "actor", "actress", "player", "athlete", "model",
               "singer", "artist", "bride", "groom", "couple", "politician", "celebrity", "face", "portrait", "dancer",
               "fan", "fans", "crowd", "family", "friends", "lady", "guy")


def label(caption):
    """The class folder for a caption, or None when the image is left out."""
    text = caption.lower()
    if CHILD.search(text) or SUGGESTIVE.search(text):
        return None
    if DRAWN.search(text):
        return "neutral-web-drawn"
    if FOOD.search(text):
        return "neutral-web-food"
    if PERSON.search(text):
        return "neutral-web-person"
    return "neutral-web-other"


def main():
    args = sys.argv[1:]
    limit, seed = 0, 1
    for flag in ("--limit", "--seed"):
        if flag in args:
            i = args.index(flag)
            value = int(args[i + 1])
            del args[i:i + 2]
            limit, seed = (value, seed) if flag == "--limit" else (limit, value)
    if len(args) != 1:
        sys.exit(__doc__)
    try:
        import pyarrow.parquet as pq
    except ImportError:
        sys.exit("needs pyarrow (pip install pyarrow, or uv run --with pyarrow)")
    request = urllib.request.Request(SOURCE, headers={"User-Agent": "soulair-blind-eval"})
    with urllib.request.urlopen(request, timeout=120) as response:
        table = pq.read_table(io.BytesIO(response.read()), columns=["image_url", "caption"])
    rows = []
    left_out = 0
    for url, caption in zip(table.column("image_url").to_pylist(), table.column("caption").to_pylist()):
        folder = label(caption or "")
        if folder is None or not url.startswith("https://"):
            left_out += 1
            continue
        rows.append((folder, url))
    random.Random(seed).shuffle(rows)
    if limit:
        rows = rows[:limit]
    with open(args[0], "w", encoding="utf-8", newline="\n") as out:
        for folder, url in rows:
            out.write(f"{folder}\t{url}\n")
    counts = {}
    for folder, _ in rows:
        counts[folder] = counts.get(folder, 0) + 1
    print(f"{len(rows)} listed, {left_out} left out (a child or swimwear word in the caption, or not https)")
    for folder in sorted(counts):
        print(f"  {folder}: {counts[folder]}")


if __name__ == "__main__":
    main()
