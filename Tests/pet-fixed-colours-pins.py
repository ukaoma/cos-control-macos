#!/usr/bin/env python3
"""0.5.403 (Miles 2026-11-18 09:14, the ring round the session pet's ledger): the pet keeps 0.5.401's colours in every look.

0.5.402 made COSPalette's line, card, raised, accent and gold follow the look (Amber by default) and fixed only the pet's gold,
so under Amber the ledger capsule's 1 pt stroke (COSPalette.line) became an opaque cream ring. The pet now reads only fixed
tokens. This pin fails when:
  1. SessionPet.swift reads any COSPalette token that is not on the fixed list, or reads COSInk, TodayInk or COSLook directly;
  2. it draws a COSSpinner without its own ink and track, or uses COSProgressStyle as a style (both default to look tokens);
  3. a fixed token's definition reads a look (COSInk, COSLook, lookNSColor), or the restored tokens drift from 0.5.401's values.
Usage: pet-fixed-colours-pins.py <checkout root>
"""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
pet = (root / "Sources/SessionPet.swift").read_text()
views = (root / "Sources/Views.swift").read_text()
motion = (root / "Sources/COSMotion.swift").read_text()
code = "\n".join(line for line in pet.splitlines() if not line.lstrip().startswith("//"))
# 0.5.403: the pet's figure (SessionPetSprite in COSMotion.swift, its built-in pixel figure drawn when no art is loaded) is
# the pet too; PetLookPixels found its gold following the look. Its body is held to the same fixed list.
_start = motion.index("struct SessionPetSprite: View {")
_end = motion.index("\n}\n", _start)
code += "\n" + "\n".join(line for line in motion[_start:_end].splitlines() if not line.lstrip().startswith("//"))
bad = []

FIXED = {"espressoGold", "espressoLine", "espressoCard", "espressoRaised", "espressoAccent",
         "amber", "green", "cream", "ink", "live", "plateInk"}
used = set(re.findall(r"\bCOSPalette\.([A-Za-z]+)\b", code))
for token in sorted(used - FIXED):
    bad.append(f"the pet (SessionPet.swift or SessionPetSprite) reads COSPalette.{token}, which is not a fixed pet token (a look token would recolour the pet)")
for name in ("COSInk.", "TodayInk.", "COSLook"):
    if name in code:
        bad.append(f"SessionPet.swift reads {name.rstrip('.')} directly; the pet uses fixed COSPalette tokens only")
if "progressViewStyle(COSProgressStyle())" in code:
    bad.append("SessionPet.swift styles a ProgressView with COSProgressStyle, whose spinner draws in look tokens")
for call in re.findall(r"COSSpinner\([^\n]*", code):  # the whole call line (its size argument has parentheses of its own)
    if "ink: COSPalette.espresso" not in call or "track: COSPalette.espresso" not in call:
        bad.append(f"the pet's spinner must pass its own fixed ink and track: {call}")


def definition(src, token):
    m = re.search(r"^\s*static let %s\b[^\n]*(?:\n(?!\s*(?:static|///|//|\}))[^\n]*)*" % re.escape(token), src, re.M)
    return m.group(0) if m else ""


EXPECTED = {
    "espressoLine": ("NSColor(red: 0.45, green: 0.34, blue: 0.16, alpha: 0.20)", "NSColor(red: 0.79, green: 0.66, blue: 0.43, alpha: 0.16)"),
    "espressoCard": ("NSColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1)", "NSColor(red: 0.15, green: 0.115, blue: 0.085, alpha: 1)"),
    "espressoRaised": ("NSColor(red: 0.933, green: 0.910, blue: 0.867, alpha: 1)", "NSColor(red: 0.188, green: 0.153, blue: 0.122, alpha: 1)"),
    "espressoAccent": ("NSColor(red: 0.537, green: 0.400, blue: 0.176, alpha: 1)", "NSColor(red: 0.788, green: 0.659, blue: 0.431, alpha: 1)"),
}
for token in sorted(FIXED):
    body = definition(views, token) or definition(motion, token)
    if not body:
        bad.append(f"COSPalette.{token} has no definition in Views.swift or COSMotion.swift")
        continue
    for look in ("COSInk", "COSLook", "lookNSColor"):
        if look in body:
            bad.append(f"COSPalette.{token} reads {look}, so it follows the look: {' '.join(body.split())[:160]}")
    if token in EXPECTED:
        light, dark = EXPECTED[token]
        flat = " ".join(body.split())
        if f"light: {light}" not in flat or f"dark: {dark}" not in flat:
            bad.append(f"COSPalette.{token} is not 0.5.401's value (light {light}, dark {dark}): {flat[:200]}")
if "static let espressoGold = Color(red: 0.79, green: 0.66, blue: 0.43)" not in views:
    bad.append("COSPalette.espressoGold is not 0.5.401's fixed gold (0.79, 0.66, 0.43)")

if bad:
    for line in bad:
        print("FAIL: pet fixed colours: " + line, file=sys.stderr)
    sys.exit(1)
print(f"PASS: pet fixed colours: SessionPet.swift reads only fixed tokens ({', '.join(sorted(used))}); "
      "the restored line, card, raised and accent are 0.5.401's values; no look token, no default spinner")
