#!/bin/zsh
# 0.5.401 typing lag: the COS chat's per-keystroke work on a 300-card fixture chat, before (0.5.400's DropIt.swift as installed, at
# 9b6e2b8) and after (this tree), from the same harness (Tests/DropItTypingTiming.swift). Two small compiles of DropIt.swift
# and Models.swift through the shared compile guard. Fixture data only; nothing is read from the Mac.
set -euo pipefail
ROOT="${0:A:h:h}"
BASE="${COS_TYPING_BASE:-9b6e2b8}"
DIR="$(mktemp -d /tmp/cos-typing-timing.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
SWIFTC=(swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -O -parse-as-library)
git -C "$ROOT" show "$BASE:Sources/DropIt.swift" > "$DIR/DropIt-before.swift"
git -C "$ROOT" show "$BASE:Sources/Models.swift" > "$DIR/Models-before.swift"
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" \
  "$DIR/DropIt-before.swift" "$DIR/Models-before.swift" "$ROOT/Tests/DropItTypingTiming.swift" -framework AppKit -o "$DIR/before"
/usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" -D T1_AFTER \
  "$ROOT/Sources/DropIt.swift" "$ROOT/Sources/Models.swift" "$ROOT/Tests/DropItTypingTiming.swift" -framework AppKit -o "$DIR/after"
HOME="$DIR" "$DIR/before" "${1:-300}"
HOME="$DIR" "$DIR/after" "${1:-300}"
