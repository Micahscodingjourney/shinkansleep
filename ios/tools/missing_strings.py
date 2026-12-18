#!/usr/bin/env python3
"""List user-facing Swift strings that have no Japanese in Localizable.xcstrings.

Xcode only extracts new keys into the String Catalog when it builds, and CI never writes them
back, so keys added in code go unnoticed until someone looks. This script scans the Swift
sources for string literals in localizable positions (Text, Button, Label, Toggle, Picker,
navigationTitle, accessibilityLabel, String(localized:), LocalizedStringKey/Resource, and
functions or initialisers declared with a LocalizedStringKey parameter), turns each `\\(...)`
interpolation into a wildcard and checks the catalog for a key with a Japanese translation.

    python3 ios/tools/missing_strings.py            # missing keys, grouped by file
    python3 ios/tools/missing_strings.py --json     # [{key, file, line, interpolations}]
    python3 ios/tools/missing_strings.py --check    # exit 1 when anything is missing
    python3 ios/tools/missing_strings.py --catalog  # also list catalog keys lacking "ja"

The scan is a heuristic: it misses strings passed through plain `String` variables (those are
not localized by SwiftUI anyway; wrap them in String(localized:)) and can report a literal that
is never shown. Mark a line with `// l10n:ignore` to silence it. Swift has no type info here,
so for a key with interpolations decide the specifier yourself: Int -> %lld, String -> %@,
Double -> %lf (SwiftUI's own mapping).
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "Shinkansleep" / "Resources" / "Localizable.xcstrings"
SOURCE_DIRS = ["Shinkansleep", "ShinkansleepWidgets", "ShinkansleepWatch", "ShinkansleepWatchWidgets"]

# Calls whose first string-literal argument (or a labelled one) SwiftUI localizes.
OPENERS = [
    "Text", "Button", "Label", "Toggle", "Section", "Picker", "Stepper", "TextField", "SecureField",
    "LabeledContent", "Link", "Menu", "DatePicker", "ProgressView", "DisclosureGroup", "GroupBox",
    "ContentUnavailableView", "NavigationLink", "ShareLink", "Tab",
    "navigationTitle", "accessibilityLabel", "accessibilityHint", "accessibilityValue",
    "confirmationDialog", "alert", "help", "badge",
    "LocalizedStringKey", "LocalizedStringResource",
    # App Intents and widgets.
    "IntentDescription", "Parameter", "DisplayRepresentation", "configurationDisplayName", "description",
    "widgetLabel", "result", "IntentDialog",
]
# `String(localized: "..."` and the like.
LABELLED = re.compile(r"(?:String|AttributedString|LocalizedStringResource)\(\s*localized:\s*$")
TYPED_ASSIGN = re.compile(r":\s*(?:LocalizedStringKey|LocalizedStringResource)\??\s*=\s*$")
# A literal returned from a property/func typed LocalizedStringKey is tracked by context below.
IN_CODE_JA = re.compile(r"\b(?:japanese|isJapanese|japaneseUI)\b|[\u3040-\u30ff\u4e00-\u9fff]")


# Calls that take a plain String the code later localizes (AppLanguage.localized or
# LocalizedStringKey(...)): {callee: argument labels}.
EXTRA_CALLS = {
    "StationField": {"placeholder", "accessibilityName"},
    "JourneyMilestone": {"title"},
}
# Enum properties returning English Strings that the UI looks up in the catalog:
# (file, enum, [properties]).
DYNAMIC = [
    ("Shinkansleep/Core/Models.swift", "LineCategory", ["title", "shortTitle"]),
    ("Shinkansleep/Core/Journey.swift", "JourneyPhase", ["title"]),
]


def dynamic_literals():
    """(file, line, text) for the `case …: "text"` arms of the DYNAMIC properties."""
    for rel, enum, props in DYNAMIC:
        path = ROOT / rel
        src = path.read_text(encoding="utf-8")
        em = re.search(r"enum\s+" + enum + r"\b[^{]*\{", src)
        if not em:
            continue
        for prop in props:
            pm = re.compile(r"var\s+" + prop + r"\s*:\s*String\s*\{").search(src, em.end())
            if not pm:
                continue
            depth, k = 0, pm.end() - 1
            while k < len(src):
                depth += {"{": 1, "}": -1}.get(src[k], 0)
                if depth == 0:
                    break
                k += 1
            for lm in re.finditer(r'case[^:\n]*:\s*"([^"\\]*)"', src[pm.end():k]):
                yield path, src.count("\n", 0, pm.end() + lm.start()) + 1, lm.group(1)


def swift_files():
    for d in SOURCE_DIRS:
        yield from sorted(p for p in (ROOT / d).rglob("*.swift") if not p.name.endswith("Previews.swift"))


def read_literal(src: str, i: int):
    """Parse a "..." literal starting at src[i] == '"'. Returns (end, text, interpolations)."""
    if src.startswith('"""', i):
        return None  # multi-line literals are prompts/instructions, not UI keys
    j = i + 1
    out, interps = [], []
    while j < len(src):
        c = src[j]
        if c == "\\":
            nxt = src[j + 1]
            if nxt == "(":
                depth, k = 1, j + 2
                while k < len(src) and depth:
                    if src[k] == "(":
                        depth += 1
                    elif src[k] == ")":
                        depth -= 1
                    elif src[k] == '"':
                        r = read_literal(src, k)
                        if r:
                            k = r[0] - 1
                    k += 1
                expr = src[j + 2:k - 1]
                interps.append(expr)
                out.append("\x00")
                j = k
                continue
            out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(nxt, nxt))
            j += 2
            continue
        if c == '"':
            return j + 1, "".join(out), interps
        if c == "\n":
            return None
        out.append(c)
        j += 1
    return None


def custom_openers(src: str):
    """Calls that take a LocalizedStringKey: {callee: set of argument labels ("_" = unlabelled)}."""
    found: dict[str, set[str]] = {}
    for m in re.finditer(r"func\s+(\w+)\s*(?:<[^>]*>)?\(([^)]*)\)", src):
        for param in m.group(2).split(","):
            pm = re.match(r"\s*(\w+)(?:\s+\w+)?\s*:\s*(?:LocalizedStringKey|LocalizedStringResource)\b", param)
            if pm:
                found.setdefault(m.group(1), set()).add(pm.group(1))
    for m in re.finditer(r"(?:struct|class)\s+(\w+)[^{]*\{", src):
        body = src[m.end():m.end() + 4000]
        for pm in re.finditer(r"\b(?:let|var)\s+(\w+)\s*:\s*(?:LocalizedStringKey|LocalizedStringResource)\b", body):
            found.setdefault(m.group(1), set()).add(pm.group(1))
    return found


def mask_strings(src: str) -> str:
    """The source with comments and string contents blanked, so brackets can be counted."""
    out = list(src)
    i = 0
    while i < len(src):
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = len(src) if j < 0 else j
            out[i:j] = " " * (j - i)
            i = j
        elif src.startswith("/*", i):
            j = src.find("*/", i) + 2
            out[i:j] = [c if c == "\n" else " " for c in src[i:j]]
            i = j
        elif src.startswith('"""', i):
            j = src.find('"""', i + 3) + 3
            out[i:j] = [c if c == "\n" else " " for c in src[i:j]]
            i = j
        elif src[i] == '"':
            r = read_literal(src, i)
            j = r[0] if r else i + 1
            out[i + 1:j - 1] = " " * (j - 1 - (i + 1))
            i = j
        else:
            i += 1
    return "".join(out)


def enclosing_call(masked: str, i: int):
    """(callee, label of the argument holding position i, is_first_argument) or None."""
    depth, commas, k = 0, 0, i - 1
    label = None
    # The argument label right before the literal (possibly after a ternary condition).
    seg_start = None
    while k >= 0 and i - k < 1500:
        c = masked[k]
        if c in ")]}":
            depth += 1
        elif c in "([{":
            if depth == 0:
                if c != "(":
                    return None
                seg = masked[(seg_start if seg_start is not None else k + 1):i]
                lm = re.match(r"\s*(\w+)\s*:(?!:)", seg)
                if lm and "?" not in seg[:lm.start(1)]:
                    label = lm.group(1)
                cm = re.search(r"(\w+)\s*(?:<[^<>]*>)?\s*$", masked[max(0, k - 80):k])
                callee = cm.group(1) if cm else ""
                return callee, label or "_", commas == 0
            depth -= 1
        elif c == "," and depth == 0:
            if seg_start is None:
                seg_start = k + 1
            commas += 1
        k -= 1
    return None


TYPED_BODY = re.compile(
    r"(?:var\s+\w+\s*:\s*|func\s+\w+\s*\([^)]*\)\s*->\s*)(?:LocalizedStringKey|LocalizedStringResource)\??\s*\{")


def literals(path: Path, custom: dict[str, set[str]]):
    src = path.read_text(encoding="utf-8")
    masked = mask_strings(src)
    lines = src.split("\n")
    # #Preview blocks are developer-only.
    skip_ranges = []
    for m in re.finditer(r"#Preview\b[^{]*\{", masked):
        depth, k = 0, m.end() - 1
        while k < len(masked):
            depth += {"{": 1, "}": -1}.get(masked[k], 0)
            if depth == 0:
                break
            k += 1
        skip_ranges.append((m.start(), k))
    typed_ranges = []
    for m in TYPED_BODY.finditer(masked):
        depth, k = 0, m.end() - 1
        while k < len(masked):
            if masked[k] == "{":
                depth += 1
            elif masked[k] == "}":
                depth -= 1
                if depth == 0:
                    break
            k += 1
        typed_ranges.append((m.end(), k))
    i = 0
    while i < len(src):
        if masked[i] != '"' or src.startswith('"""', i):
            i += 1
            continue
        r = read_literal(src, i)
        if not r:
            i += 1
            continue
        end, text, interps = r
        line_no = src.count("\n", 0, i) + 1
        line = lines[line_no - 1]
        before = masked[max(0, i - 120):i]
        hit = bool(LABELLED.search(before) or TYPED_ASSIGN.search(before))
        call = enclosing_call(masked, i)
        if call and not hit:
            callee, label, first = call
            if callee in OPENERS and first and label in ("_", "localized"):
                hit = True
            elif callee in OPENERS and label in ("title", "subtitle", "label", "message", "placeholder", "prompt", "dialog") \
                    and callee not in ("LocalizedStringKey",):
                hit = True
            elif callee in custom and (label in custom[callee] or (label == "_" and "_" in custom[callee])):
                hit = True
        if not hit and any(a <= i < b for a, b in typed_ranges):
            hit = call is None or call[0] in ("if", "switch")
        if "verbatim:" in masked[max(0, i - 12):i]:
            hit = False
        if "l10n:ignore" in line or any(a <= i < b for a, b in skip_ranges):
            hit = False
        # Compared values (`reason == "userDisabled" ? …`) and URLs are not text.
        if re.search(r"[=!]=\s*$", masked[max(0, i - 8):i]) or text.startswith(("http://", "https://")):
            hit = False
        # Text that picks its language in code (`japanese ? "日本語" : "English"`) is done.
        prev = lines[line_no - 2] if line_no > 1 else ""
        if hit and (IN_CODE_JA.search(line) or IN_CODE_JA.search(prev)):
            hit = False
        if hit and re.search(r"[A-Za-z]", text) and not re.fullmatch(r"[a-z0-9_.\-/]+", text):
            yield line_no, text, interps
        i = end


def key_pattern(text: str) -> re.Pattern:
    # With interpolations, SwiftUI and String(localized:) escape a literal "%" in the key as "%%".
    parts = [re.escape(p.replace("%", "%%")) for p in text.split("\x00")]
    spec = r"%(?:\d+\$)?(?:ll|l)?[@dfus]|%lld|%lf"
    return re.compile("^" + f"(?:{spec})".join(parts) + "$")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--catalog", action="store_true", help="also list catalog keys without ja")
    args = ap.parse_args()

    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
    translated = [k for k, v in catalog.items()
                  if "ja" in v.get("localizations", {}) or v.get("shouldTranslate") is False]
    # Literal keys first (fast path), then the wildcard match.
    tset = set(translated)

    files = list(swift_files())
    extra: dict[str, set[str]] = {k: set(v) for k, v in EXTRA_CALLS.items()}
    for f in files:
        for name, labels in custom_openers(f.read_text(encoding="utf-8")).items():
            extra.setdefault(name, set()).update(labels)

    missing, seen = [], set()
    for f in files:
        for line_no, text, interps in literals(f, extra):
            plain = text.replace("\x00", "%@")
            if not interps and text in tset:
                continue
            if interps:
                pat = key_pattern(text)
                if any(pat.match(k) for k in translated):
                    continue
            key = (text, str(f))
            if key in seen:
                continue
            seen.add(key)
            missing.append({"key": plain, "file": str(f.relative_to(ROOT)), "line": line_no,
                            "interpolations": interps})

    for f, line_no, text in dynamic_literals():
        if text not in tset and (text, str(f)) not in seen:
            seen.add((text, str(f)))
            missing.append({"key": text, "file": str(f.relative_to(ROOT)), "line": line_no, "interpolations": []})

    untranslated_catalog = [k for k, v in catalog.items()
                            if "ja" not in v.get("localizations", {}) and v.get("shouldTranslate") is not False]

    if args.json:
        print(json.dumps({"missing": missing, "catalogWithoutJa": untranslated_catalog if args.catalog else []},
                         ensure_ascii=False, indent=2))
    else:
        last = None
        for m in missing:
            if m["file"] != last:
                print(f"\n{m['file']}")
                last = m["file"]
            extra_info = f"   [{', '.join(m['interpolations'])}]" if m["interpolations"] else ""
            print(f"  {m['line']:>4}  {m['key']}{extra_info}")
        if args.catalog and untranslated_catalog:
            print("\nCatalog keys without Japanese:")
            for k in untranslated_catalog:
                print("  " + k)
        print(f"\n{len(missing)} source string(s) without Japanese"
              + (f", {len(untranslated_catalog)} catalog key(s) without ja" if args.catalog else ""),
              file=sys.stderr)
    return 1 if args.check and (missing or (args.catalog and untranslated_catalog)) else 0


if __name__ == "__main__":
    sys.exit(main())
