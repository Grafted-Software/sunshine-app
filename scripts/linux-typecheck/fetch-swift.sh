#!/bin/bash
# Fetches a Swift toolchain for Linux into .superpowers/sdd/swift (git-ignored), for check.sh.
# About 1.1 GB to download and 3.5 GB unpacked. Ubuntu 24.04 on x86_64 by default; for another platform or version
# pass the tarball's address from https://www.swift.org/install/linux/ as the first argument.
# Keep the default at the Swift version of the Xcode Codemagic builds with (its log starts "Using Xcode 27.0";
# Xcode 27.0 is Swift 6.4): 1.7.6's first archive failed on something only the 6.4 optimiser does (README).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
URL=${1:-https://download.swift.org/swift-6.4.0-release/ubuntu2404/swift-6.4.0-RELEASE/swift-6.4.0-RELEASE-ubuntu24.04.tar.gz}
DEST=$ROOT/.superpowers/sdd/swift
mkdir -p "$DEST"
NAME=$(basename "$URL" .tar.gz)
if [ -x "$DEST/$NAME/usr/bin/swiftc" ]; then
  echo "already there: $DEST/$NAME/usr/bin/swiftc"
  exit 0
fi
echo "fetching $URL"
curl -fSL --retry 3 -o "$DEST/swift.tar.gz" "$URL"
tar -xzf "$DEST/swift.tar.gz" -C "$DEST"
rm "$DEST/swift.tar.gz"
"$DEST/$NAME/usr/bin/swiftc" --version
