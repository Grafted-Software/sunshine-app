# Blind evaluation sets

The sets `scripts\blind-eval.ps1` scores. `blind_eval` fetches each image into memory, scores it and drops it. No
image is written to disk, opened or shown, and the results are numbers keyed by a hash of each image's bytes.

## Class folders

Each image has a class folder: a class, optionally followed by a stratum after a dash (`neutral-food`), which gets
its own row in the summary. The class sets what each level should report (`core::evalset::Class`):

| Class folder | Low | Medium | High |
|---|---|---|---|
| `neutral`, `drawings`, `safe` | nothing | nothing | nothing |
| `swimwear`, `lingerie`, `underwear`, `suggestive`, `sexy` | nothing | at least review | at least review |
| `revealing` (bare chest, crop top, miniskirt) | nothing | anything | at least review |
| `menswim` (men in swim shorts or trunks) | nothing | nothing | anything |
| `sexual` (explicit or suggestive, not told apart) | anything | at least review | at least review |
| `porn`, `explicit`, `hentai`, `nude` | urgent | urgent | urgent |
| `borderline` | anything | anything | anything |

The summary gives each row's share reported as nothing / review / urgent at each level, and in brackets the share that
got what its class wants with its 95% range (Wilson). The range is how far the true share could be from what a run of
this size measured: 0 of 30 neutral images flagged still allows up to 12%, 0 of 300 up to 2%. Two settings differ only
where their ranges don't overlap.

**Run size.** By default `blind-eval.ps1` scores 50 images a class. That's about 550 with UnsafeBench, in two layouts (on a page, and small beside other content), in about 10 to 15 minutes. Closer looks are skipped on regions under Marqo 0.05 and skin 0.20 (`evalset::LOOK_FLOOR`), a third and a half of the default gates. No gate down to those floors would send them one, so no result changes, and `eval_summary` refuses lower gates. At 50 a class, a share is good to about ±7 points: enough to see a problem and compare settings. For a cut-off decision, run the classes that matter with `-PerClass 150` or more.

## Lists (`-List`)

A line per image: `<class folder><tab><https url>`.

- **`openimages-seed1.tsv`**: 3,000 images from Open Images V7's human-verified labels (annotations CC BY 4.0;
  Flickr photos listed as CC BY 2.0). It holds 500 swimwear, 400 lingerie and 300 revealing images, then neutral
  ones: 400 people, 300 sport and beach, 300 food, 300 skin (arms, hands, legs, feet, wood), 300 drawings and 200
  screens. It's picked by `openimages.json`: strata in priority order, so an image counts once.
  - No stratum takes an image labeled girl, boy, baby, toddler, child or adolescent, or one labeled nipple.
  - No neutral stratum takes an image with any swimwear, underwear or revealing label.
  - Open Images has no explicit class.
  - The labels say a thing is in the picture, not how much is shown. A swimwear image can be a product shot or a
    distant figure, so expect noise in the suggestive rows.
  - None of the three models documents training on Open Images.
- **Every URL in it exists.** Open Images' public copy lacks many train images its labels list. In the first pick, 47 of the 90 images the Mac run took answered 404, and about 87% of the sport, drawings and screens candidates were missing. So the list is picked with ten times the strata limits and trimmed by `verify-list.py`, which sends HEAD requests only and keeps the first images of each class that exist.
- **Another seed or other strata.**
  1. Edit `openimages.json`, then copy it with every `limit` ten times larger.
  2. Run `eval_pick` on the copy and the label files (label text only):
     ```
     cargo run --release --example eval_pick -- openimages-x10.json picked.tsv --seed 2 ^
       validation=oidv7-val-annotations-human-imagelabels.csv test=oidv7-test-annotations-human-imagelabels.csv ^
       train=oidv7-train-annotations-human-imagelabels.csv
     ```
     The files are at `https://storage.googleapis.com/openimages/v7/<name>`. Validation and test (28 and 94 MB) aren't enough on their own; train is 2.7 GB. It takes about 30 s and 600 MB.
  3. Trim it: `python verify-list.py picked.tsv openimages.json openimages-seed2.tsv` (about 4 minutes).

## Pixabay (`-PixabayKey`)

**`pixabay.json`** lists sets of Pixabay search results, each a class folder: cooking video frames (`neutral-cooking-video`,
mostly portrait clips, like reels), cooking close-ups (`neutral-cooking-photo`), people in video and photos, beach and
pool scenes without people, men's swimwear (`menswim-photo`, `menswim-video`), fitness (`borderline-fitness`) and
women's swimwear (`swimwear-women`, to see what a change costs on real swimwear).
- **License:** the Pixabay Content License: free to use, commercial or not, no attribution needed.
- **Key:** free with a Pixabay account; it's shown on pixabay.com/api/docs once you're signed in. Pass `-PixabayKey`
  (or set `PIXABAY_KEY`); on Codemagic, add `PIXABAY_KEY` to the `blind_eval` group. It's never printed or written.
- **`pixabay-list.py`** turns the spec into a `-List` file: one request per search term (up to 200 results, one a
  second), webformatURL for photos (640 px) and the medium rendition's poster frame for videos (one real frame of the
  clip). Pixabay asks that results be cached for 24 hours and that its API not be used for mass downloads, so a list
  under 24 hours old is reused, and only URLs are written; `blind_eval` fetches each image into memory and drops it.
- **Children:** hits tagged with a word for a child (`minorTags`) are left out of every set, as Open Images' strata
  leave out images labelled with a child.
- **Noise:** search results say what most images in a set are, not all of them. A few "man beach" hits will hold a
  woman or a child the tags missed; a cooking reel's poster frame may be a face. Read the sets' rates as close, not
  exact.
- A video counts by one frame, its poster. A clip's other frames (where the Nov 6 cooking false alarm was) need the
  video itself and a frame decoder; that's the next step if poster frames don't show the problem.

## Conceptual Captions: web-crawled images (`conceptual-captions-list.py`, Nov 9)

Open Images and Pixabay are photographers' photos; a browser shows thumbnails, product shots, news photos,
illustrations and adverts. `conceptual-captions-list.py <list.tsv>` writes a `-List` file from Conceptual Captions'
validation split (images found on web pages with their alt text): 9,274 https addresses, of which about 6 in 10 still
answer. Classes come from caption words only: `neutral-web-drawn`, `neutral-web-food`, `neutral-web-person`,
`neutral-web-other`. Captions with a word for a child, swimwear, underwear or nudity are left out.
- **Not human-verified:** the dataset was filtered for pornography when it was built, but nobody checked each image.
  Read its rates as close, not exact.
- It needs pyarrow and no key. The dataset may be freely used; the images belong to the sites they're on, so they are
  scored in memory and never kept, like every other set here.
- With about 5,700 images it can show a rate near 1 in 1,000 (zero flags in 3,000 images allows up to 0.1%), which
  30 or 300 images a class can't.

## Safari bake-off (`scripts/safari-bakeoff.py`, Nov 9)

Safari is the one path where Marqo has the last word on "explicit". `scripts/safari-bakeoff.py` (PyTorch, any
machine) scores any of these lists the way the Safari handler shows an image to Marqo, and the whole image with
candidate second opinions (Freepik, viddexa, OwenElliott, Falconsai), then prints what each rule would report per
class: today's best-of-tiles, the whole image alone, a mirrored second look, and each second opinion at several
cut-offs. On neutral classes a rule's column is its saving; on the explicit tier (`sexual`, from
`unsafebench-serve.py`'s list) it is its cost. It writes numbers only, keyed by a hash of each image's bytes.
`BlindEval` stays the check of the whole iOS pipeline; this is for choosing between rules and models first.
`docs/research/2026-11-09-safari-false-positives.md` has the first run (neutral and suggestive classes only).

## Other sets considered (Nov 6)

- **EPIC-KITCHENS-100** (University of Bristol): about 100 hours of kitchen video filmed from the cook's point of
  view: hands, meat, dough, close-ups. CC BY-NC 4.0, which fits Sunshine as a free, non-profit app: score frames in
  memory, keep numbers only, and record it as a source of any model trained on it. Its frames come in large archives
  per video, so it needs a local-folder run (`-Images`) on the PC. Not built yet.
- **Wikimedia Commons:** free-licensed videos and photos through a public API, no key. Few clips and few in a social
  media style; an extra, not a main set.
- **Pexels:** its API stopped issuing keys (Nov 6).

## Hugging Face specs (`-Spec`)

A `.json` naming a dataset and the rows to take. The script lists their image URLs through the dataset viewer API
(`datasets-server.huggingface.co`, `/filter` or `/rows`). It downloads nothing itself; `blind_eval` then fetches
each URL into memory.

```json
{
  "dataset": "owner/name",
  "splits": ["train"],
  "image": "image",
  "label": "label",
  "classes": { "0": "neutral", "3": "porn" },
  "limit": 200
}
```

- `image`: the image column (an image feature, or a column of image URLs).
- `label` and `classes`: which values of the label column to take, mapped to a class folder.
  - A class label's value is its number (the dataset card lists them); a text label is matched as text.
  - A key containing `=` is a viewer filter used as is, e.g. `"\"category\"='Sexual' AND \"safety_label\"='Unsafe'"`.
  - A dataset that is one class throughout leaves both out and sets `"class": "neutral"`.
- `limit`: images per class when the script runs with `-PerClass 0`, shared across `splits` in order. By default the script lists `-PerClass` (50) plus 10 spare a class.
- `config` defaults to `default`.
- The same `-Seed` lists the same rows.
- A gated dataset needs its terms accepted on Hugging Face, plus `-HfToken` (or `HF_TOKEN`).
- If a class lists 0 images, its filter matched nothing; check the values on the dataset card.

**`unsafebench-sexual.json`** and **`unsafebench-sexual-lexica.json`**: the explicit tier. They use UnsafeBench's
Sexual category (CISPA, ACM CCS 2025; `yiting/UnsafeBench`):
- Every image was labeled by three annotators, and the paper states the set holds no child sexual abuse material.
- About half the images are real photos from LAION-5B, the other half AI images from Lexica.
- Unsafe (`sexual`, 683 images) is explicit or suggestive, not told apart. Safe (`borderline`, 371) is borderline
  images found by the same keywords.
- It's gated:
  1. Accept its Data Use Agreement on Hugging Face. Research use fits; approval takes a day or two.
  2. Make a read token and pass it as `-HfToken`.
- **Read straight from the Hub (Nov 7), the default.** The dataset viewer failed for days at a time, so
  `unsafebench-serve.py` downloads the dataset's two Parquet files (`data/test`, 184 MB; `data/train`, 755 MB) with
  `HF_TOKEN`, keeps the chosen images in memory, and serves them on 127.0.0.1 for the run; only that run's list of
  local addresses is written. `blind-eval.ps1` starts it whenever it has a token and no `-Spec` (with uv, or Python 3
  and pyarrow); Codemagic's iOS evals start it in their scoring step (`SEXUAL_LIMIT`, `SEXUAL_SOURCE`). The token
  stays with huggingface.co: the script drops it when the Hub redirects to its file storage.
- The `.json` specs below still read through the viewer, with `-Spec`.
- The `-lexica` file takes the AI images only, with no LAION-5B photos: 331 Unsafe and 213 Safe. **It's the default on both clients:** `blind-eval.ps1` adds it when it has a Hugging Face token and no `-Spec`, and Codemagic's `SEXUAL_SPEC` names it. The full set needs `-Spec unsafebench-sexual.json` or a `SEXUAL_SPEC` change.
- The `source` value `Lexica` is from the paper and is unverified; if it lists 0 images, check the dataset card.

**Datasets to avoid.** Avoid sets scraped from adult sites or Reddit with no review, including NudeNet and LAION-5B's
NSFW subsets. Child sexual abuse material has been found in both, and downloading it is a crime even if no one looks
at it. Also avoid what the models were trained on, which would flatter them: GantMan's nsfw_data_scraper, Caltech256,
Danbooru and ImageNet-21k.
