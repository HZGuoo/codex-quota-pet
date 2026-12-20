#!/bin/zsh
set -euo pipefail
root=${0:A:h:h}/.build
mkdir -p "$root"
cd "$root"
archive=Sparkle-2.11.0.tar.xz
if [[ ! -f "$archive" ]]; then
  tmp=$(mktemp "$root/sparkle.XXXXXXXX")
  trap 'rm -f "$tmp"' EXIT
  curl -fL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/$archive" -o "$tmp"
  mv "$tmp" "$archive"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
mkdir -p Sparkle-2.11.0
tar xf "$archive" -C Sparkle-2.11.0
