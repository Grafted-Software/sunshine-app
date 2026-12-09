#!/usr/bin/env python3
"""Packs a Core ML .mlpackage into one downloadable file for Sunshine's model download.

Format ("soulairmodel"): 8-byte magic "SLRMDL01", a big-endian uint32 header
length, a JSON header {"name", "version", "files": [{"path", "offset", "size"}]},
then the files' bytes back to back. The app (Stage2ModelStore) writes the files
back into <name>.mlpackage and compiles it. One file, one SHA-256.

Usage: pack-model.py <package.mlpackage> <name> <version> <out.soulairmodel>
Prints the sha256, size and the JSON the server's MODEL_* settings need.
"""
import hashlib, json, os, struct, sys

package, name, version, out = sys.argv[1:5]
files = []
blobs = []
offset = 0
for root, _, names in os.walk(package):
    for filename in sorted(names):
        full = os.path.join(root, filename)
        rel = os.path.relpath(full, package)
        data = open(full, "rb").read()
        files.append({"path": rel, "offset": offset, "size": len(data)})
        blobs.append(data)
        offset += len(data)
header = json.dumps({"name": name, "version": version, "files": files}).encode()
with open(out, "wb") as f:
    f.write(b"SLRMDL01")
    f.write(struct.pack(">I", len(header)))
    f.write(header)
    for blob in blobs:
        f.write(blob)
digest = hashlib.sha256(open(out, "rb").read()).hexdigest()
size = os.path.getsize(out)
print(json.dumps({"name": name, "version": version, "sha256": digest, "bytes": size, "files": [f["path"] for f in files]}, indent=2))
