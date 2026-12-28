#!/bin/bash
# Fetches Open Image Denoise (Intel, Apache-2.0), which takes the grain out of the piano's pictures. Puts it in .build/denoiser.
set -euo pipefail
source "$(dirname "$0")/env.sh"
VERSION=2.5.1
SUM=98e0aca8e7ab69e9f4f0191582a500fd8b0d9085d68662f18ab6469e934a6efd
NAME="oidn-$VERSION.arm64.macos"
OUT="$ROOT/.build/denoiser"
[[ -f "$OUT/lib/libOpenImageDenoise.2.dylib" ]] && exit 0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ARCHIVE="${1:-$WORK/$NAME.tar.gz}"
[[ -f "$ARCHIVE" ]] || curl -fL --silent --show-error -o "$ARCHIVE" "https://github.com/RenderKit/oidn/releases/download/v$VERSION/$NAME.tar.gz"
echo "$SUM  $ARCHIVE" | shasum -a 256 -c - >/dev/null || { echo "The download does not match its checksum."; exit 1; }
tar -xzf "$ARCHIVE" -C "$WORK"
mkdir -p "$OUT/lib"
cp -P "$WORK/$NAME"/lib/*.dylib "$OUT/lib/"
cp "$WORK/$NAME"/doc/LICENSE.txt "$WORK/$NAME"/doc/third-party-programs*.txt "$OUT/"
echo "Open Image Denoise $VERSION is in $OUT"
