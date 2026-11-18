#!/usr/bin/env python3
"""0.5.403 (Miles 2026-11-18 09:14, the ring round the session pet's ledger): the pet keeps 0.5.401's colours in every look.

0.5.402 made COSPalette's line, card, raised, accent and gold follow the look (Amber by default) and fixed only the pet's gold,
so under Amber the ledger capsule's 1 pt stroke (COSPalette.line) became an opaque cream ring. The pet now reads only fixed
tokens. This pin fails when:
  1. SessionPet.swift reads any COSPalette token that is not on the fixed list, or reads COSInk, TodayInk or COSLook directly;
  2. it draws a COSSpinner without its own ink and track, or uses COSProgressStyle as a style (both default to look tokens);
  3. a fixed token's definition reads a look (COSInk, COSLook, lookNSColor), or the restored tokens drift from 0.5.401's values;
  4. a view the pet mounts, or a type or View modifier that view uses (two levels, by name), reads a look token other than as
     a stored-property default overridden with a fixed value at every construction (0.5.403: SessionPetSprite's gold, the
     three dictation views, COSSpinner, the dictation surface and button style).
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
bad = []

FIXED = {"espressoGold", "espressoLine", "espressoCard", "espressoRaised", "espressoAccent",
         "amber", "green", "cream", "ink", "live", "plateInk"}
used = set(re.findall(r"\bCOSPalette\.([A-Za-z]+)\b", code))
for token in sorted(used - FIXED):
    bad.append(f"SessionPet.swift reads COSPalette.{token}, which is not a fixed pet token (a look token would recolour the pet)")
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


# ---- 0.5.403 (lead 2026-11-18 09:4x): nothing the pet MOUNTS may resolve a look token -------------------------------
# Every type SessionPet.swift constructs that is defined in another Sources file is read one level deep (its own struct
# body). Its body must not read a look-following COSPalette token, COSInk, TodayInk or COSLook, except as the default of a
# stored property (`var ink: Color = COSPalette.accent`, `var tint: DictationTint = .look`); every pet construction of that
# type must then pass that property a fixed value (`ink: COSPalette.espressoAccent`, `tint: .pet`). Which tokens follow the
# look is derived from the palette's own definitions (COSLook, lookNSColor, or a COSInk value built with them), so a token
# that starts following the look later is caught without editing this list.
SOURCES = {p.name: p.read_text() for p in sorted((root / "Sources").glob("*.swift"))}


def strip_comments(text):
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("//"))


def blocks(src, header_re):
    for m in re.finditer(header_re, src, re.M):
        end = src.find("\n}\n", m.start())
        yield src[m.start(): end if end >= 0 else len(src)]


def static_defs(block):
    out = {}
    for m in re.finditer(r"^\s*static (?:let|var|func) ([A-Za-z0-9_]+)\b[^\n]*(?:\n(?!\s*(?:static |///|//|\}|@))[^\n]*)*", block, re.M):
        out.setdefault(m.group(1), m.group(0))
    return out


ink_defs, palette_defs = {}, {}
for src in SOURCES.values():
    for b in blocks(src, r"^(?:(?:private|fileprivate|public|internal) )?(?:enum|extension) COSInk\b"):
        ink_defs.update(static_defs(b))
    for b in blocks(src, r"^(?:(?:private|fileprivate|public|internal) )?(?:enum|extension) COSPalette\b"):
        palette_defs.update(static_defs(b))
LOOK_WORDS = ("COSLook", "lookNSColor")
look_ink = {n for n, d in ink_defs.items() if any(w in d for w in LOOK_WORDS)}


def follows_look(token, seen=()):
    d = palette_defs.get(token)
    if d is None:
        return True  # unknown: fail closed
    if any(w in d for w in LOOK_WORDS) or any(n in look_ink for n in re.findall(r"COSInk\.([A-Za-z0-9_]+)", d)):
        return True
    return any(follows_look(t, seen + (token,)) for t in re.findall(r"COSPalette\.([A-Za-z0-9_]+)", d)
               if t != token and t not in seen)


LOOK_TOKENS = {t for t in palette_defs if follows_look(t)}
if not {"line", "card", "accent", "gold"} <= LOOK_TOKENS:
    bad.append(f"the look-token derivation is broken: line, card, accent and gold must follow the look, got {sorted(LOOK_TOKENS)[:12]}")


def type_body(name):
    for fname, src in SOURCES.items():
        if fname == "SessionPet.swift":
            continue
        m = re.search(r"^(?:(?:private|fileprivate|public|internal|final) )*(?:struct|class) %s\b[^\n]*\{" % re.escape(name), src, re.M)
        if m:
            end = src.find("\n}\n", m.start())
            return fname, strip_comments(src[m.start(): end if end >= 0 else len(src)])
    return None, None


def calls(src, name):
    for m in re.finditer(r"\b%s\(" % re.escape(name), src):
        k = m.end() - 1; depth = 0
        for e in range(k, len(src)):
            if src[e] == "(":
                depth += 1
            elif src[e] == ")":
                depth -= 1
                if depth == 0:
                    yield src[k + 1:e]
                    break


def look_reads(text):
    hits = [f"COSPalette.{t}" for t in re.findall(r"\bCOSPalette\.([A-Za-z0-9_]+)\b", text) if t in LOOK_TOKENS]
    hits += [w for w in ("COSInk.", "TodayInk.", "COSLook") if w in text]
    return hits


pet_code = strip_comments(pet)


def view_extension_funcs():
    """Every `func name(` declared inside an `extension View` block in Sources, with its body (to the next declaration)."""
    out = {}
    for fname, src in SOURCES.items():
        for b in blocks(src, r"^extension View\b"):
            for m in re.finditer(r"^    (?:@[A-Za-z]+ )*(?:(?:private|fileprivate|public|internal) )?func ([A-Za-z0-9_]+)\(", b, re.M):
                nxt = re.search(r"^    (?:@[A-Za-z]+ )*(?:(?:private|fileprivate|public|internal) )?(?:func|var|static) ", b[m.end():], re.M)
                out.setdefault(m.group(1), (fname, strip_comments(b[m.start(): m.end() + (nxt.start() if nxt else len(b))])))
    return out


VIEW_FUNCS = view_extension_funcs()


def check(name, body, fname, caller, caller_name, path):
    """One type's (or one View modifier's) body: no direct look token; a look-following stored-property default must be
    overridden with a fixed value at every construction in `caller`."""
    required = {}
    for line in body.splitlines():
        m = re.match(r"\s*(?:(?:private|fileprivate|public|internal|@[A-Za-z]+) )*var ([A-Za-z0-9_]+): ([A-Za-z0-9_.]+) = (.+)$", line)
        if m and (look_reads(m.group(3)) or re.search(r"(^|\W)\.look\b", m.group(3))):
            required[m.group(1)] = m.group(2)
            continue
        for hit in look_reads(line):
            bad.append(f"{path} ({fname}) draws on the pet and reads {hit} directly: {line.strip()[:120]}")
    for param, ptype in required.items():
        for args in calls(caller, name):
            m = re.search(r"(?:^|[,(\s])%s:\s*([^,\n]+)" % re.escape(param), args)
            if not m:
                bad.append(f"{caller_name} constructs {name} without `{param}:`, so it draws its look-following default")
                continue
            value = m.group(1).strip().rstrip(")")
            if look_reads(value) or re.search(r"(^|\W)\.look\b", value):
                bad.append(f"{caller_name} passes {name} `{param}: {value}`, which follows the look")
            elif value.startswith("."):  # a static value of the parameter's type, e.g. DictationTint.pet
                _, tbody = type_body(ptype)
                d = static_defs(tbody or "").get(value[1:], "")
                if not d:
                    bad.append(f"{ptype}{value} (passed by {caller_name} to {name}) has no definition")
                elif look_reads(d):
                    bad.append(f"{ptype}{value} (passed by {caller_name} to {name}) reads {look_reads(d)}")


# Lead 2026-11-18 12:4x, ruling (b) for 0.5.403: these four are SHARED with views that follow the look (the whole app, the
# Meetings pane, the Dictation and Dictionary panes), so on the pet they still follow the look, as the 0.5.403 CHANGELOG
# says. They are named here so nothing NEW can leak silently; a pet-mode colour for them is on the 0.5.404 list. Each must
# still be reached by the walk (a rename cannot drop it from view) and must still read a look token (when 0.5.404 fixes
# one, this list shrinks with it).
KNOWN_SHARED = {"COSTextButtonStyle", "MacRecordingNoticeCard", "DictationSuggestionRow", "DictionaryLearnedRow"}
known_seen = {}
# Two levels (0.5.403, lead 12:2x run): the views SessionPet.swift constructs, then the types and View modifiers THEY use
# (the dictation card's outline came from `.dictationSurface(size)` and its buttons from DictationButtonStyle).
mounted = sorted(set(re.findall(r"\b([A-Z][A-Za-z0-9]+)\(", pet_code)))
walked, walked2 = [], set()
for name in mounted:
    fname, body = type_body(name)
    if body is None:
        continue
    walked.append(name)
    check(name, body, fname, pet_code, "the pet", name)
    for sub in sorted(set(re.findall(r"\b([A-Z][A-Za-z0-9]+)\(", body)) - {name}):
        sfname, sbody = type_body(sub)
        if sbody is None:
            continue
        walked2.add(sub)
        if sub in KNOWN_SHARED:
            known_seen.setdefault(sub, set()).add(name)
            continue
        check(sub, sbody, sfname, body, name, f"{sub} (used by {name})")
    for fn in sorted(set(re.findall(r"\.([a-z][A-Za-z0-9]+)\(", body)) & set(VIEW_FUNCS)):
        ffname, fbody = VIEW_FUNCS[fn]
        walked2.add("." + fn)
        check(fn, fbody, ffname, body, name, f".{fn} (used by {name})")
if not {"SessionPetSprite", "DictationListeningPill", "DictationCardView", "DictationFixEditor", "COSSpinner"} <= set(walked):
    bad.append(f"the mounted-view walk missed a known pet mount; walked {walked}")
for known in sorted(KNOWN_SHARED):
    if known not in known_seen:
        bad.append(f"{known} is listed as a known shared look-following component but no pet-mounted view uses it any more; drop it from KNOWN_SHARED")
    else:
        _, kbody = type_body(known)
        if not look_reads(kbody or ""):
            bad.append(f"{known} no longer reads a look token; drop it from KNOWN_SHARED and let the walk hold it")
if not {"DictationButtonStyle", ".dictationSurface"} <= walked2:
    bad.append(f"the second-level walk missed the dictation surface or button style; walked {sorted(walked2)}")

if bad:
    for line in bad:
        print("FAIL: pet fixed colours: " + line, file=sys.stderr)
    sys.exit(1)
_known_text = ", ".join(k + " (in " + "/".join(sorted(v)) + ")" for k, v in sorted(known_seen.items()))
print(f"PASS: pet fixed colours: SessionPet.swift reads only fixed tokens ({', '.join(sorted(used))}); "
      "the restored line, card, raised and accent are 0.5.401's values; no look token, no default spinner; "
      f"{len(walked)} mounted views walked ({', '.join(walked)}) and {len(walked2)} types and modifiers they use; none resolves a look token on the pet except the known shared "
      + _known_text)
