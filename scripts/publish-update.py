#!/usr/bin/env python3
"""Signs a Mac or Windows build for automatic updates (docs/UPDATES.md).

    publish-update.py windows SunshineSetup-0.3.1.exe --version 0.3.1 --key update-key.txt --out out/
    publish-update.py mac Sunshine.dmg --version 0.3.1 --build 123 --key update-key.txt --out out/

Writes the versioned file and its signed feed into --out (Windows: SunshineSetup-<version>.exe + windows.json; Mac:
Sunshine-<version>.dmg + appcast.xml), checks the signature against the public key the apps carry, and prints the
wrangler commands that upload them to R2 `soulair-models/downloads/updates/`, served at
https://freesunshine.app/updates/. Upload the versioned file first and the feed last, so no app sees a feed whose
file isn't there yet.

The key is the update key's private half: base64 of the 32-byte Ed25519 seed. Never commit it.
Needs Python's `cryptography` package.
"""

import argparse
import base64
import email.utils
import hashlib
import json
import shutil
import sys
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

# The public half, as in mac/project.yml (SUPublicEDKey) and windows/src/update.rs (PUBLIC_KEY).
PUBLIC_KEY = "O0mSG0UbU8xfAzgrLH1yutCuH9SS2PlrRnzln4pOGUI="
BASE = "https://freesunshine.app/updates/"
MAC_MINIMUM_SYSTEM = "15.0"


def load_key(path: Path) -> Ed25519PrivateKey:
    key = Ed25519PrivateKey.from_private_bytes(base64.b64decode(path.read_text().strip()))
    public = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    if base64.b64encode(public).decode() != PUBLIC_KEY:
        sys.exit("This key isn't the update key the apps carry.")
    return key


def check(signature: bytes, message: bytes) -> None:
    Ed25519PublicKey.from_public_bytes(base64.b64decode(PUBLIC_KEY)).verify(signature, message)


def windows(args, key: Ed25519PrivateKey, out: Path) -> list[tuple[str, str]]:
    name = f"SunshineSetup-{args.version}.exe"
    data = args.file.read_bytes()
    if data[:2] != b"MZ":
        sys.exit(f"{args.file} isn't a Windows program.")
    sha256 = hashlib.sha256(data).hexdigest()
    text = f"sunshine-update windows {args.version} {name} {sha256} {len(data)}".encode()
    signature = key.sign(text)
    check(signature, text)
    shutil.copyfile(args.file, out / name)
    feed = {"version": args.version, "file": name, "sha256": sha256, "bytes": len(data), "signature": signature.hex()}
    (out / "windows.json").write_text(json.dumps(feed, indent=2) + "\n")
    return [(name, "application/vnd.microsoft.portable-executable"), ("windows.json", "application/json")]


def mac(args, key: Ed25519PrivateKey, out: Path) -> list[tuple[str, str]]:
    if not args.build:
        sys.exit("--build (the build's CFBundleVersion, Codemagic's build number) is required for the Mac.")
    name = f"Sunshine-{args.version}.dmg"
    data = args.file.read_bytes()
    signature = key.sign(data)
    check(signature, data)
    shutil.copyfile(args.file, out / name)
    url = BASE + name
    appcast = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Sunshine</title>
    <item>
      <title>{escape("Sunshine " + args.version)}</title>
      <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{escape(args.build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(args.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{MAC_MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>
      <enclosure url={quoteattr(url)} length="{len(data)}" type="application/x-apple-diskimage" sparkle:edSignature={quoteattr(base64.b64encode(signature).decode())}/>
    </item>
  </channel>
</rss>
"""
    (out / "appcast.xml").write_text(appcast)
    return [(name, "application/x-apple-diskimage"), ("appcast.xml", "application/xml")]


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("platform", choices=["windows", "mac"])
    p.add_argument("file", type=Path)
    p.add_argument("--version", required=True)
    p.add_argument("--build", help="Mac only: CFBundleVersion of the build")
    p.add_argument("--key", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    if not all(c.isalnum() or c in ".-" for c in args.version):
        sys.exit("A version is digits, letters, dots and dashes.")
    args.out.mkdir(parents=True, exist_ok=True)
    key = load_key(args.key)
    files = (windows if args.platform == "windows" else mac)(args, key, args.out)
    print("Upload, versioned file first, from the sunshine-server repo:")
    for name, kind in files:
        print(
            f"  bunx wrangler r2 object put soulair-models/downloads/updates/{name} "
            f"--file {args.out / name} --content-type {kind} --remote"
        )


if __name__ == "__main__":
    main()
