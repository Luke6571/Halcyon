#!/usr/bin/env bash
# Downloads and verifies the MobileCLIP-S2 image encoder (Core ML) into Models/.
set -euo pipefail

REV="3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947"
BASE="https://huggingface.co/apple/coreml-mobileclip/resolve/$REV/mobileclip_s2_image.mlpackage"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/Models/MobileCLIP-S2-Image.mlpackage"

# relative path | sha256
FILES=(
  "Data/com.apple.CoreML/weights/weight.bin|6cbc7fb06b6072c1cae9c4496d67e0e6217adbf726dfeb82e44d4efe87c34c00"
  "Data/com.apple.CoreML/model.mlmodel|2aeb3359f6cde65e9f9248ec2a742e9939bd4bbf48c2f55fcd255b4504d96a1b"
  "Manifest.json|6a1a3f93b8dca6c237dbb5dc7b19bb3c987042d14860288304986c099d8796b6"
)

verify_dir() {
  local dir="$1" entry path sum actual
  for entry in "${FILES[@]}"; do
    path="${entry%%|*}"; sum="${entry##*|}"
    [ -f "$dir/$path" ] || return 1
    actual="$(shasum -a 256 "$dir/$path" | awk '{print $1}')"
    [ "$actual" = "$sum" ] || return 1
  done
}

if [ -d "$DEST" ] && verify_dir "$DEST"; then
  echo "MobileCLIP-S2 already installed and verified: $DEST"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PKG="$TMP/mobileclip_s2_image.mlpackage"

for entry in "${FILES[@]}"; do
  path="${entry%%|*}"
  mkdir -p "$PKG/$(dirname "$path")"
  echo "Downloading $path"
  curl --fail --location --silent --show-error -o "$PKG/$path" "$BASE/$path"
done

if ! verify_dir "$PKG"; then
  echo "error: SHA-256 mismatch; nothing installed" >&2
  exit 1
fi

mkdir -p "$ROOT/Models"
rm -rf "$DEST"
mv "$PKG" "$DEST"
echo "verified: $DEST"
