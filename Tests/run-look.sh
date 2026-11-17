#!/bin/zsh
# 0.5.402 the look (COSLook, Sources/Views.swift): Amber by default, Espresso the 0.5.401 palette, kept on this Mac only.
# Compiles the whole app with Tests/LookChecks.swift through Tests/compile-guard.sh (one compile), then runs it with a scratch
# home: the stored choice, colour resolution for both looks in light and dark, and the repaint of a drawn view after the
# Settings row's set and refresh. Never puts a window on screen.
set -euo pipefail
ROOT="${0:A:h:h}"
DIR="$(mktemp -d /tmp/cos-look.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
mkdir -p "$DIR/home" "$DIR/Fonts"
RUN_ENV=(CFFIXED_USER_HOME="$DIR/home" HOME="$DIR/home" COS_CONTROL_TEST_HOME="$DIR/home")
SWIFTC=(swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete)
cp "$ROOT/Resources/Fonts/"*.ttf "$DIR/Fonts/"
cp "$ROOT/Resources/"*.svg "$DIR/" 2>/dev/null || true
SOURCES=("$ROOT"/Sources/*.swift)
SOURCES=("${(@)SOURCES:#*/COSControlApp.swift}")
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" -parse-as-library "${SOURCES[@]}" "$ROOT/Tests/LookChecks.swift" \
  -framework SwiftUI -framework AppKit -framework ServiceManagement -framework Vision -o "$DIR/look-checks"
# First the real Settings pages (the typed task folder, the Look row's height at two widths, hub and classic), so a kill there
# names those checks.
HUB="$(env "${RUN_ENV[@]}" "$DIR/look-checks" --hub)" || { print -r -- "$HUB"; exit 1; }
print -r -- "$HUB"
[[ "$HUB" == *"PASS: look hub checks complete" ]] || { print -u2 "the look hub checks did not finish"; exit 1; }
HUBCOUNT="${${HUB##*look hub checks: }%% passed*}"
(( HUBCOUNT >= 16 )) || { print -u2 "look hub checks ran only $HUBCOUNT (expected at least 16)"; exit 1; }
# The last line must be the binary's own: an early exit 0 must never pass for a pass.
OUT="$(env "${RUN_ENV[@]}" "$DIR/look-checks")" || { print -r -- "$OUT"; exit 1; }
print -r -- "$OUT"
[[ "$OUT" == *"PASS: look checks complete" ]] || { print -u2 "the look checks did not finish"; exit 1; }
COUNT="${${OUT##*look checks: }%% passed*}"
(( COUNT >= 75 )) || { print -u2 "look checks ran only $COUNT (expected at least 75)"; exit 1; }
# A second launch of the same binary: a look chosen before quit is drawn at the next launch.
OUT2="$(env "${RUN_ENV[@]}" "$DIR/look-checks" --launch)" || { print -r -- "$OUT2"; exit 1; }
print -r -- "$OUT2"
[[ "$OUT2" == *"PASS: look launch checks complete" ]] || { print -u2 "the look launch check did not finish"; exit 1; }
