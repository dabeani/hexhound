#!/usr/bin/env python3
# Writes the String Catalogs from strings.py:
#   HexHound/Resources/Localizable.xcstrings   (every tr("key") in the app)
#   HexHound/Resources/InfoPlist.xcstrings     (permission prompts, display name)
# and checks that every tr("…") key used in the Swift sources exists, and every
# translation keeps the same format specifiers as the English text.
# Usage: python3 l10n/build.py
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from strings import LANGS, S, INFOPLIST  # noqa: E402

APP = os.path.join(HERE, "..", "HexHound")
WIDGETS = os.path.join(HERE, "..", "HexHoundWidgets")
TV = os.path.join(HERE, "..", "HexHoundTV")
WATCH = os.path.join(HERE, "..", "HexHoundWatch")
WATCHW = os.path.join(HERE, "..", "HexHoundWatchWidgets")
SPEC = re.compile(r"%(?:\d+\$)?[@dlfs]|%lld|%%")

# A key written twice in strings.py: Python keeps the last silently, so one text replaced
# another (set.discard said "Discard waiting receptions" on the Discard-changes button).
with open(os.path.join(HERE, "strings.py"), encoding="utf-8") as f:
    _keys = re.findall(r'^    "([A-Za-z0-9_.]+)":', f.read(), re.M)
_dupes = sorted({k for k in _keys if _keys.count(k) > 1})
if _dupes:
    sys.exit("keys written twice in strings.py: " + ", ".join(_dupes))


def catalog(table):
    out = {"sourceLanguage": "en", "version": "1.0", "strings": {}}
    for key, vals in sorted(table.items()):
        assert len(vals) == len(LANGS), key
        en_specs = sorted(SPEC.findall(vals[0]))
        locs = {}
        for lang, v in zip(LANGS, vals):
            if sorted(SPEC.findall(v)) != en_specs:
                sys.exit(f"format specifiers differ in {key} [{lang}]: {v!r}")
            locs[lang] = {"stringUnit": {"state": "translated", "value": v}}
        out["strings"][key] = {"extractionState": "manual", "localizations": locs}
    return out


def used_keys():
    keys = set()
    for root, _, files in [w for d in (APP, WIDGETS, TV, WATCH, WATCHW) for w in os.walk(d)]:
        for f in files:
            if f.endswith(".swift"):
                keys |= set(re.findall(r'\bw?tr\("([a-zA-Z0-9_.]+)"', open(os.path.join(root, f)).read()))
    return keys


missing = sorted(used_keys() - set(S))
if missing:
    sys.exit("keys used in Swift but missing in strings.py: " + ", ".join(missing))

res = os.path.join(APP, "Resources")
for name, table in [("Localizable.xcstrings", S), ("InfoPlist.xcstrings", INFOPLIST)]:
    with open(os.path.join(res, name), "w", encoding="utf-8") as fh:
        json.dump(catalog(table), fh, ensure_ascii=False, indent=2, sort_keys=True)
        fh.write("\n")
# The widget extension is its own bundle: it gets the Live Activity strings.
with open(os.path.join(WIDGETS, "Localizable.xcstrings"), "w", encoding="utf-8") as fh:
    json.dump(catalog({k: v for k, v in S.items() if k.startswith("la.")}), fh, ensure_ascii=False, indent=2, sort_keys=True)
    fh.write("\n")
# The watch face complications are their own bundle too.
with open(os.path.join(WATCHW, "Localizable.xcstrings"), "w", encoding="utf-8") as fh:
    json.dump(catalog({k: v for k, v in S.items() if k.startswith("wc.")}), fh, ensure_ascii=False, indent=2, sort_keys=True)
    fh.write("\n")
unused = sorted(set(S) - used_keys())
print(f"wrote {len(S)} strings × {len(LANGS)} languages" + (f"; unused: {', '.join(unused)}" if unused else ""))
