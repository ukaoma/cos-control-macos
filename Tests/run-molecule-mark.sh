#!/bin/zsh
# 0.5.402 native molecule, by hand and at D4's merge: the pure policy checks (COSMoleculeCore.swift alone), the six assets
# (Tests/molecule-resource-checks.py), then the whole app with Tests/MoleculeMarkChecks.swift and Resources/MoleculeMarks
# beside the binary: resources decoded once, the frames grouped as the strip's 10 distinct cells, the wordmark unchanged, live stepping, still when hidden or
# not the owner, a CPU reading, and review PNGs in <folder>. A scratch home; no window is ordered in, nothing is clicked.
set -euo pipefail
ROOT="${0:A:h:h}"
OUT="${1:?usage: run-molecule-mark.sh <folder for the PNGs>}"
OUT="${OUT:A}"
DIR="$(mktemp -d /tmp/cos-molecule-mark.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
SWIFTC=(swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -parse-as-library)
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" \
  "$ROOT/Sources/COSMoleculeCore.swift" "$ROOT/Tests/molecule-policy-checks.swift" -o "$DIR/molecule-policy"
"$DIR/molecule-policy"
/usr/bin/python3 "$ROOT/Tests/molecule-resource-checks.py" "$ROOT"
SOURCES=("$ROOT"/Sources/*.swift)
SOURCES=("${(@)SOURCES:#*/COSControlApp.swift}")
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" \
  "${SOURCES[@]}" "$ROOT/Tests/MoleculeMarkChecks.swift" \
  -framework SwiftUI -framework AppKit -framework ServiceManagement -framework WebKit -o "$DIR/molecule-mark"
HOME_DIR="$DIR/cos-molecule home"
mkdir -p "$DIR/Fonts" "$HOME_DIR"
cp "$ROOT/Resources/Fonts/"*.ttf "$DIR/Fonts/"
cp "$ROOT/Resources/"*.svg "$DIR/"            # the lockup and the marks, beside the binary as in the app bundle
cp -R "$ROOT/Resources/MoleculeMarks" "$DIR/"  # Bundle.main's MoleculeMarks, as Contents/Resources/MoleculeMarks in the app
CFFIXED_USER_HOME="$HOME_DIR" HOME="$HOME_DIR" COS_CONTROL_TEST_HOME="$HOME_DIR" "$DIR/molecule-mark" "$OUT" 2>"$DIR/stderr.log" || { tail -20 "$DIR/stderr.log" >&2; exit 1; }
