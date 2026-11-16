#!/bin/zsh
# 0.5.401 typing lag, measurement B: keystroke to painted frame in the COS chat, and the message box's behaviour checks
# (Tests/DropItTypingPaint.swift), on 0.5.400 as installed (9b6e2b8), "0.5.401 small" (1309082, on Open result) and this tree, at N=240
# (his chat when it opens) and N=400, with the box split alone (82a30b5) beside them. Then the chat's renders (Tests/run-drop-it.sh render) on 0.5.400 and on this tree,
# compared file by file: the box split must not change a pixel.
#
# Whole-app compiles, one at a time through the compile guard: one per version for the timing, one per side for the renders
# (seven by default: six plus D4's title mutant). Run only in a Swift slot the lead cleared. Fixture data only; nothing is read from the Mac.
#   COS_TYPING_VERSIONS="before:9b6e2b8 after:WORKTREE"   which versions to time (label:ref, WORKTREE is this tree)
#   COS_TYPING_SIZES="240"                                which chat sizes
#   COS_TYPING_RENDERS=0                                  skip the render comparison
set -euo pipefail
ROOT="${0:A:h:h}"
VERSIONS=(${=${COS_TYPING_VERSIONS:-before:9b6e2b8 small:1309082 box:82a30b5 after:WORKTREE}})
SIZES=(${=${COS_TYPING_SIZES:-240 400}})
DIR="$(mktemp -d /tmp/cos-typing-paint.XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
SWIFTC=(swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -parse-as-library)
status=0

for pair in "${VERSIONS[@]}"; do
  label="${pair%%:*}"; ref="${pair#*:}"
  dest="$DIR/$label"; mkdir -p "$dest/bin/Fonts" "$dest/home"
  if [[ "$ref" == WORKTREE ]]; then
    cp -R "$ROOT/Sources" "$ROOT/Resources" "$dest/"
    print "== $label: this tree ($(git -C "$ROOT" rev-parse --short HEAD), $(git -C "$ROOT" status --porcelain -- Sources | wc -l | tr -d ' ') changed Sources files)"
  else
    git -C "$ROOT" archive "$ref" Sources Resources | tar -x -C "$dest"
    print "== $label: $ref"
  fi
  # The harness's counter, one line in this copy's thread getter. The app carries no counter.
  /usr/bin/python3 - "$dest/Sources/DropItViews.swift" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text()
anchor = "    private var thread: some View {\n"
if s.count(anchor) != 1: sys.exit(f"thread getter anchor found {s.count(anchor)} times in {p}")
p.write_text(s.replace(anchor, anchor + "        typingThreadPasses += 1\n"))
PY
  cp "$dest/Resources/Fonts/"*.ttf "$dest/bin/Fonts/"
  cp "$dest/Resources/"*.svg "$dest/bin/" 2>/dev/null || true
  SOURCES=("$dest"/Sources/*.swift)
  SOURCES=("${(@)SOURCES:#*/COSControlApp.swift}")
  # The card-title check needs the hook (0.5.401 Open result); older versions build without it.
  FLAGS=(); grep -q 'var cardTitle: (DropIt.Item) -> String?' "$dest/Sources/DropItViews.swift" && FLAGS=(-D T1_CARD_TITLES)
  /usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" "${FLAGS[@]}" "${SOURCES[@]}" "$ROOT/Tests/DropItTypingPaint.swift" \
    -framework SwiftUI -framework AppKit -framework ServiceManagement -framework Vision -o "$dest/bin/typing-paint"
  for n in "${SIZES[@]}"; do
    if ! env CFFIXED_USER_HOME="$dest/home" HOME="$dest/home" COS_CONTROL_TEST_HOME="$dest/home" "$dest/bin/typing-paint" "$n" "$label" 2>"$dest/stderr-$n.log"; then
      status=1; print -u2 "typing paint $label N=$n failed (stderr: $(wc -l < "$dest/stderr-$n.log" | tr -d ' ') lines)"
    fi
  done
done

# D4's mutant for the card-title check: this tree with the thread handed an empty titles map, so a late name never arrives.
# The check must FAIL here, or "the thread re-ran" would pass on any redraw. One more whole-app compile.
if [[ "${COS_TYPING_TITLE_MUTANT:-1}" == 1 ]] && grep -q 'titles: cardTitles,' "$ROOT/Sources/DropItViews.swift"; then
  dest="$DIR/mutant-titles"; mkdir -p "$dest/bin/Fonts" "$dest/home"
  cp -R "$ROOT/Sources" "$ROOT/Resources" "$dest/"
  /usr/bin/python3 - "$dest/Sources/DropItViews.swift" <<'PY2'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text()
for old, new in (("titles: cardTitles,", "titles: [:],"), ("    private var thread: some View {\n", "    private var thread: some View {\n        typingThreadPasses += 1\n")):
    if s.count(old) != 1: sys.exit(f"mutant target {old!r} found {s.count(old)} times")
    s = s.replace(old, new)
p.write_text(s)
PY2
  cp "$dest/Resources/Fonts/"*.ttf "$dest/bin/Fonts/"; cp "$dest/Resources/"*.svg "$dest/bin/" 2>/dev/null || true
  SOURCES=("$dest"/Sources/*.swift); SOURCES=("${(@)SOURCES:#*/COSControlApp.swift}")
  /usr/bin/python3 "$ROOT/Tests/kit-compile.py" "$ROOT/Tests/compile-guard.sh" "${SWIFTC[@]}" -D T1_CARD_TITLES "${SOURCES[@]}" "$ROOT/Tests/DropItTypingPaint.swift" \
    -framework SwiftUI -framework AppKit -framework ServiceManagement -framework Vision -o "$dest/bin/typing-paint"
  out="$(env CFFIXED_USER_HOME="$dest/home" HOME="$dest/home" COS_CONTROL_TEST_HOME="$dest/home" "$dest/bin/typing-paint" 240 mutant-titles 2>/dev/null || true)"
  if print -r -- "$out" | grep -q 'check FAILED: \[card title\] a session name that arrives later redraws the cards'; then
    print "title mutant: KILLED (empty titles map fails the late-name check)"
  else
    status=1; print -u2 "title mutant: SURVIVED (the late-name check passed with an empty titles map)"
  fi
fi

if [[ "${COS_TYPING_RENDERS:-1}" == 1 ]]; then
  print "== renders: 0.5.400 (9b6e2b8) against this tree"
  mkdir -p "$DIR/full-before"
  git -C "$ROOT" archive 9b6e2b8 | tar -x -C "$DIR/full-before"
  zsh "$DIR/full-before/Tests/run-drop-it.sh" render "$DIR/png-before"
  zsh "$ROOT/Tests/run-drop-it.sh" render "$DIR/png-after"
  same=0; differ=()
  for f in "$DIR/png-before"/*.png; do
    name="${f:t}"
    if [[ ! -f "$DIR/png-after/$name" ]]; then differ+=("$name (missing after)")
    elif cmp -s "$f" "$DIR/png-after/$name"; then same=$((same + 1))
    else differ+=("$name"); fi
  done
  extra=$(( $(ls "$DIR/png-after"/*.png | wc -l) - $(ls "$DIR/png-before"/*.png | wc -l) ))
  print "renders: $same identical, ${#differ} different, $extra more after than before"
  if (( ${#differ} > 0 || extra != 0 || same == 0 )); then
    status=1; for d in "${differ[@]}"; do print -u2 "render differs: $d"; done
    [[ -n "${COS_TYPING_KEEP_RENDERS:-}" ]] && cp -R "$DIR/png-before" "$DIR/png-after" "$COS_TYPING_KEEP_RENDERS/"
  fi
fi
exit $status
