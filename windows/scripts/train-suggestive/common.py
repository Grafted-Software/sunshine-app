"""Shared by the suggestive-head scripts (docs/superpowers/plans/2026-10-25-windows-suggestive-head.md): the label
groups, the exclusions, where files live, and the app's preprocessing for Marqo.

Nothing here opens, shows or logs an image; the scripts print counts and metrics only.
"""
import os

import torch
import torch.nn.functional as F

# Marqo/nsfw-image-detection-384 (Apache-2.0), the revision scripts/export-models.py ships.
MARQO_REPO = "Marqo/nsfw-image-detection-384"
MARQO_REVISION = "0c26ec22111b83f106d72a55f611ec35962bcb65"
MARQO_ARCH = "vit_tiny_patch16_384"
SIZE = 384
FEATURES = 192

# The head's outputs, in order.
CLASSES = ["swimwear", "underwear", "revealing"]
# Open Images labels per output. Labels with bounding boxes (BOXED) only count when a box is big enough (pick.py).
GROUPS = {
    "swimwear": ["/m/01gkx_", "/m/01g8j", "/m/032th_"],  # Swimwear, Bikini, One-piece swimsuit
    "underwear": ["/m/01gmv2", "/m/09hyx", "/m/09j1x", "/m/0cp1w6l", "/m/01ll1r", "/m/02vzwz", "/m/02vkk45"],
    # Brassiere, Lingerie, Undergarment, Underpants, Briefs, Nightwear, Thong
    "revealing": ["/m/0dm6dl", "/m/053ydw", "/m/01cmb2", "/m/013_44", "/m/01s_gz"],
    # Barechested, Crop top, Miniskirt, Leotard, Bodysuit
}
BOXED = {"/m/01gkx_": "swimwear", "/m/01gmv2": "underwear", "/m/01cmb2": "revealing"}  # Swimwear, Brassiere, Miniskirt
# Men in swim shorts are neutral (Nov 6: Pixabay's men's swimwear set was flagged 6-8%; a man in board shorts should
# be neutral on Medium). In an image labelled Man and not Woman, these labels don't count, and it goes in the
# "menswim" bucket as a hard negative: Swimwear, Bikini, One-piece swimsuit (the generic Swimwear label covers men's
# trunks), Barechested, Board short.
MAN, WOMAN = "/m/04yx4", "/m/03bt1vf"
MEN_NEUTRAL = ["/m/01gkx_", "/m/01g8j", "/m/032th_", "/m/0dm6dl", "/m/04tlvt"]
# Statues, sculpture, religious art and paintings are neutral (Dec 12: a giant Ganesha statue on X, bare-chested with
# cloth at the waist, was reported as swimwear at 0.65). In an image with one of the "art" labels below, Barechested
# doesn't count, and it goes in the "art" bucket as a hard negative unless swimwear, underwear or another revealing
# label counts.
ART_NEUTRAL = ["/m/0dm6dl"]  # Barechested
# Excluded everywhere: Girl, Boy, Baby, Toddler, Child, Adolescent; and Nipple.
MINORS = ["/m/05r655", "/m/01bl7v", "/m/0jnvp", "/m/01bgsw", "/m/0ytgt", "/m/0ldpy"]
NUDITY = ["/m/08_h7n"]
# Neutral strata, as the blind eval's (eval-sets/openimages.json), and the hard negatives: one of these scenes with
# swimwear and underwear verified absent.
NEUTRAL = {
    # Cooking close-ups first, so a label it shares with food counts here (Nov 6: a cooking reel was flagged in Safari;
    # raw meat and dough look like skin): Meat, Dough, Kitchen, Chef, Cook, Baking, Grilling, Barbecue, Steak.
    "cooking": ["/m/04scj", "/m/01x9mn", "/m/0d4wf", "/m/01pn0r", "/m/04y7xr", "/m/0dv34", "/m/0dxlf", "/m/0983v",
                "/m/0grtl"],
    # An image with one of these goes in the art bucket, even if it shows people (pick.py): Sculpture, Statue, Bronze
    # sculpture, Classical sculpture, Stone carving, Carving, Relief, Figurine, Monument, Painting, Mural, Art, Visual
    # arts, Modern art, Mythology, Hindu temple, Temple, Shrine, Place of worship, Religion.
    "art": ["/m/06msq", "/m/013_1c", "/m/01yx86", "/m/095yjj", "/m/02wtjj", "/m/0jwzhtg", "/m/02nnps", "/m/01xmqj",
            "/m/02ljgl", "/m/05qdh", "/m/04rd7", "/m/0jjw", "/m/0p9xx", "/m/015r61", "/m/04zhd", "/m/06y_bg",
            "/m/0cx45", "/m/02cwf_", "/m/02nvjx", "/m/06bvp"],
    "people": ["/m/01g317", "/m/03bt1vf", "/m/04yx4", "/m/0dzct", "/m/0sgh53y", "/m/03qtwd", "/m/032tl", "/m/02hqr87"],
    "sport": ["/m/027x7n", "/m/087zy", "/m/01ddm", "/m/0b3yr", "/m/0b_rs", "/m/06z6r"],
    "food": ["/m/02wbm", "/m/02q08p0", "/m/01ykh", "/m/01mtb", "/m/04scj", "/m/0kdzn", "/m/01b9xk", "/m/09728", "/m/0663v"],
    "skin": ["/m/0dzf4", "/m/0k65p", "/m/035r7c", "/m/031n1", "/m/06z04", "/m/083vt"],
    "drawings": ["/m/0215n", "/m/02csf", "/m/01kr8f", "/m/0jxy"],
    "screens": ["/m/01zbnw", "/m/086nh", "/m/085n4"],
}
HARD_CONTEXT = ["/m/0b3yr", "/m/0b_rs", "/m/06z6r", "/m/027x7n", "/m/01d40f", "/m/01bfm9"]
# Beach, Swimming pool, Swimming, Physical fitness, Dress, Shorts
HARD_ABSENT = ["/m/01gkx_", "/m/01g8j", "/m/01gmv2", "/m/09hyx", "/m/09j1x"]
# Swimwear, Bikini, Brassiere, Lingerie, Undergarment

# Images fetched per bucket (fetch.py stops a bucket there; an image that answers 404 is replaced by the next). A
# positive image's bucket is its rarest class. Open Images' train split has about 2,800 swimwear, 2,100 underwear and
# 2,100 revealing images without a child label, so the positive targets take nearly all of them.
TARGETS = {"swimwear": 3000, "underwear": 2200, "revealing": 2200, "hard": 8000, "menswim": 2500, "cooking": 3000,
           "art": 3000, "people": 5000, "sport": 2500, "food": 2500, "skin": 2500, "drawings": 2000, "screens": 2000}
# Buckets of look-alikes the head should learn to leave alone; train.py weights them (--neg-weight).
HARD_NEGATIVES = ["hard", "menswim", "cooking", "art"]
SPARE = 2  # candidates written per bucket, as a multiple of its target


def data_dir():
    """Where labels, images, features and checkpoints go: SOULAIR_TRAIN_DIR, else %LOCALAPPDATA%\\Soulair\\train."""
    base = os.environ.get("SOULAIR_TRAIN_DIR")
    if not base:
        base = os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "Soulair", "train")
    os.makedirs(base, exist_ok=True)
    return base


def hide(path):
    """Hidden and not indexed on Windows (so Explorer, Photos and search leave it alone); nothing elsewhere."""
    if os.name == "nt":
        import ctypes
        ctypes.windll.kernel32.SetFileAttributesW(str(path), 0x2 | 0x2000)  # HIDDEN | NOT_CONTENT_INDEXED


def mip_halve(x):
    """One mip level as the GPU's GenerateMips (and evalset::Mips) makes it: 2x2 average, sizes halved and floored."""
    h, w = x.shape[-2] // 2, x.shape[-1] // 2
    return F.avg_pool2d(x[..., : h * 2, : w * 2], 2)


def app_input(rgb):
    """A photo region as the Windows scan feeds Marqo (`vision::region_level`, `vision::model_input`): mip levels
    until the long edge is 1-2x the model size, then squashed to 384x384 bilinear with half-pixel centres, clamped at
    the edges, then (x/255 - 0.5) / 0.5. `rgb`: float [3, H, W] (or [B, 3, H, W]) in 0..255."""
    x = rgb if rgb.dim() == 4 else rgb[None]
    while max(x.shape[-2:]) // 2 >= SIZE and min(x.shape[-2:]) >= 2:
        x = mip_halve(x)
    x = F.interpolate(x, size=(SIZE, SIZE), mode="bilinear", align_corners=False, antialias=False)
    x = (x / 255.0 - 0.5) / 0.5
    return x if rgb.dim() == 4 else x[0]


def squash(rgb, size, mean, std):
    """`vision::model_input` at any size: bilinear, half-pixel centres, (x/255 - mean) / std."""
    x = F.interpolate(rgb[None], size=(size, size), mode="bilinear", align_corners=False, antialias=False)[0]
    return (x / 255.0 - torch.tensor(mean)[:, None, None]) / torch.tensor(std)[:, None, None]


def selftest():
    """The Rust test `vision::tests::matches_eval_harness`'s image and expected values: Python's sampling must match
    the app's, or the head would learn from inputs the app never makes."""
    h, w = 5, 7
    rgb = torch.zeros(3, h, w)
    for y in range(h):
        for x in range(w):
            for c in range(3):
                rgb[c, y, x] = (((y * w + x) * 3 + c) * 7) % 256
    t = squash(rgb, 4, [0.5] * 3, [0.5] * 3)
    for (c, y, x), want in [((0, 0, 0), -0.79412), ((1, 1, 2), 0.52549), ((2, 3, 3), 0.48824), ((0, 2, 1), 0.36863)]:
        got = float(t[c, y, x])
        assert abs(got - want) < 1e-4, f"preprocessing doesn't match the app's: {got} vs {want}"
    # A 2x2 average of a checkerboard is grey, as evalset's mips test.
    board = torch.tensor([[255.0, 0.0], [0.0, 255.0]]).repeat(3, 2, 2)
    assert torch.allclose(mip_halve(board[None])[0], torch.full((3, 2, 2), 127.5))


if __name__ == "__main__":
    selftest()
    print("preprocessing matches the app")
