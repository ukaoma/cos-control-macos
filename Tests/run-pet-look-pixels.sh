#!/bin/zsh
# 0.5.403 (Miles 2026-11-18): the session pet draws 0.5.401's colours in Amber and Espresso, light and dark (PetLookPixels.swift).
# The whole app compiled with the harness through the kit and compile-guard, one compile; a scratch home, so the cos.look
# keys it writes never reach a real defaults domain. Never orders a window in, never becomes the active app.
set -euo pipefail
ROOT="${0:A:h:h}"
OUT="${1:-}"
DIR="$(mktemp -d /tmp/cos-pet-look-pixels.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
mkdir -p "$DIR/home"
[[ -n "$OUT" ]] || OUT="$DIR/png"
SOURCES=("$ROOT"/Sources/*.swift)
SOURCES=("${(@)SOURCES:#*/COSControlApp.swift}")
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -parse-as-library \
  "${SOURCES[@]}" "$ROOT/Tests/PetLookPixels.swift" \
  -framework SwiftUI -framework AppKit -framework ServiceManagement -o "$DIR/pet-look-pixels"
env CFFIXED_USER_HOME="$DIR/home" HOME="$DIR/home" COS_CONTROL_TEST_HOME="$DIR/home" "$DIR/pet-look-pixels" "$OUT"
