"""Writes App Store Connect's API key (APP_STORE_CONNECT_PRIVATE_KEY) as a PEM file for notarytool.

Codemagic's variable may be a reference in its CLI's syntax (`@env:NAME` or `@file:PATH`, which is how the App Store
Connect integration fills it), or hold the .p8 as-is, with literal \\n, base64 of the whole file, or only the base64
body on one line. Prints which shape it found, never the key. Usage: python3 asc-key-pem.py <out path>
"""
import base64
import os
import sys

raw = os.environ["APP_STORE_CONNECT_PRIVATE_KEY"].strip()
via = "value"
for _ in range(3):
    if raw.startswith("@env:"):
        raw, via = os.environ.get(raw[5:], "").strip(), "@env reference"
    elif raw.startswith("@file:"):
        with open(os.path.expanduser(raw[6:])) as f:
            raw, via = f.read().strip(), "@file reference"
raw = raw.replace("\\n", "\n")
shape = "pem"
if "BEGIN" not in raw:
    body = "".join(raw.split())
    try:
        decoded = base64.b64decode(body + "=" * (-len(body) % 4)).decode("utf-8")
    except Exception:
        decoded = ""
    if "BEGIN" in decoded:
        raw, shape = decoded.strip(), "base64 of the file"
    else:
        lines = [body[i:i + 64] for i in range(0, len(body), 64)]
        raw, shape = "\n".join(["-----BEGIN PRIVATE KEY-----", *lines, "-----END PRIVATE KEY-----"]), "body only"
with open(sys.argv[1], "w") as f:
    f.write(raw + "\n")
print(f"API key from {via}, shape: {shape}, {raw.count(chr(10)) + 1} lines")
