#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
DIR="$(mktemp -d /tmp/cos-web-key-enrollment.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -parse-as-library \
  "$ROOT/Sources/WebKeyCore.swift" "$ROOT/HelperSources/PairingCore.swift" "$ROOT/Tests/WebKeyEnrollmentRefreshChecks.swift" -o "$DIR/checks"
"$DIR/checks" "$ROOT/Tests/fixtures/web-key/golden.json"
