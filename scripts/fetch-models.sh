#!/usr/bin/env bash
# Downloads and verifies the MobileCLIP-S2 image + text encoders (Core ML) and the
# CLIP BPE vocab into Models/. Each item is a no-op if already installed and verified.
set -euo pipefail

REV="3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947"
HF="https://huggingface.co/apple/coreml-mobileclip/resolve/$REV"
VOCAB_URL="https://raw.githubusercontent.com/openai/CLIP/a1d071733d7111c9c014f024669f959182114e33/clip/bpe_simple_vocab_16e6.txt.gz"
VOCAB_SHA="924691ac288e54409236115652ad4aa250f48203de50a9e4722a6ecd48d6804a"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$ROOT/Models"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# verify_pkg <dir> <entries...>  (entry = relative path|sha256)
verify_pkg() {
  local dir="$1" entry path sum; shift
  for entry in "$@"; do
    path="${entry%%|*}"; sum="${entry##*|}"
    [ -f "$dir/$path" ] || return 1
    [ "$(sha "$dir/$path")" = "$sum" ] || return 1
  done
}

# install_pkg <name> <remote-package-name> <dest-name> <entries...>
install_pkg() {
  local name="$1" remote="$2" dest="$ROOT/Models/$3" entry path; shift 3
  if [ -d "$dest" ] && verify_pkg "$dest" "$@"; then
    echo "verified: $name ($dest)"; return 0
  fi
  local pkg="$TMP/$remote"
  for entry in "$@"; do
    path="${entry%%|*}"
    mkdir -p "$pkg/$(dirname "$path")"
    echo "Downloading $name: $path"
    curl --fail --location --silent --show-error -o "$pkg/$path" "$HF/$remote/$path"
  done
  if ! verify_pkg "$pkg" "$@"; then
    echo "error: SHA-256 mismatch for $name; nothing installed" >&2; exit 1
  fi
  rm -rf "$dest"; mv "$pkg" "$dest"
  echo "verified: $name ($dest)"
}

install_pkg "image model" mobileclip_s2_image.mlpackage MobileCLIP-S2-Image.mlpackage \
  "Data/com.apple.CoreML/weights/weight.bin|6cbc7fb06b6072c1cae9c4496d67e0e6217adbf726dfeb82e44d4efe87c34c00" \
  "Data/com.apple.CoreML/model.mlmodel|2aeb3359f6cde65e9f9248ec2a742e9939bd4bbf48c2f55fcd255b4504d96a1b" \
  "Manifest.json|6a1a3f93b8dca6c237dbb5dc7b19bb3c987042d14860288304986c099d8796b6"

install_pkg "text model" mobileclip_s2_text.mlpackage MobileCLIP-S2-Text.mlpackage \
  "Data/com.apple.CoreML/weights/weight.bin|8e8d5454f104b6cbb58d98bf11e038ff1f1943599efea111260a832f094cd0ce" \
  "Data/com.apple.CoreML/model.mlmodel|b8651b6d030bae419a9548b41c8fae11f96b59cfa21b6e532a4c4434522b4b80" \
  "Manifest.json|ea6a189d82fee2ee36eadb99022cda66a7f6b50a4bf9cc1d9541c7ea3b4242a0"

VOCAB="$ROOT/Models/bpe_simple_vocab_16e6.txt.gz"
if [ -f "$VOCAB" ] && [ "$(sha "$VOCAB")" = "$VOCAB_SHA" ]; then
  echo "verified: vocab ($VOCAB)"
else
  echo "Downloading vocab"
  curl --fail --location --silent --show-error -o "$TMP/vocab.gz" "$VOCAB_URL"
  [ "$(sha "$TMP/vocab.gz")" = "$VOCAB_SHA" ] || { echo "error: SHA-256 mismatch for vocab; nothing installed" >&2; exit 1; }
  mv "$TMP/vocab.gz" "$VOCAB"
  echo "verified: vocab ($VOCAB)"
fi
