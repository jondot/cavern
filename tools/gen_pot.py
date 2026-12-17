#!/usr/bin/env python3
"""Make locale/cavern.pot from the game's sources, and merge it into every locale/*.po.

    python3 tools/gen_pot.py            # write locale/cavern.pot, update locale/*.po (keeps translations)
    python3 tools/gen_pot.py --check    # also print each language's coverage; exit 1 if a .po misses
                                        # a msgid or breaks (or reorders) a %d / %s placeholder
    python3 tools/gen_pot.py --pot-only # only the template

Needs `pip install polib`. Translators can use any gettext tool (Poedit, Weblate, msgmerge) on the
.po files as well; this script is just the extractor + merge, because Godot's own POT generator
(Project Settings > Localization > Template Generation) runs only inside the editor and only sees
tr() calls and `text = "..."` assignments, not our Ui.* helper calls or the map / mission JSON.

What counts as player text (scripts/l10n.gd has the coding rules):
  * the first string of tr() / atr() (any object: tr(), App.tr()), both strings of tr_n() / atr_n()
  * string literals inside Ui.label / heading / button / big_button / row / pills / choice calls and on
    the right of `text =`, `tooltip_text =`, `placeholder_text =`, `title =`, `dialog_text =`
  * every string literal of a statement marked with a `# i18n` comment (constant word tables)
  * maps/*.json name + description, missions/*.json name + brief
Outside tr() calls, id-looking strings (lower case, no spaces: "local", "help_fuel") are skipped, and
a statement with a NO_TRANSLATE comment is skipped. A `# TRANSLATORS: ...` comment on the statement
becomes a note for translators.
"""
import glob
import json
import os
import re
import sys

import polib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
POT = os.path.join(ROOT, "locale", "cavern.pot")
UI_CALL = re.compile(r"\bUi\.(label|heading|caption|button|item|primary|big_button|row|pills|choice)\s*\(")
TR_CALL = re.compile(r"\b(a?tr_n|a?tr)\s*\(")
PROP = re.compile(r"\b(text|tooltip_text|placeholder_text|title|dialog_text)\s*(\+?=)(?!=)")
ID_LIKE = re.compile(r"[a-z0-9_.\-/:%#]*")
LETTERS = re.compile(r"[A-Za-zÀ-￿]{2}")
FORMAT = re.compile(r"%[-+ 0#]*\d*(?:\.\d+)?[sdifxXc]")


def scan(src):
    """GDScript -> list of statements: (masked code, [(string, line)], [comments], first line).
    Strings become S<n> in the masked code; a statement ends at a newline outside brackets."""
    stmts, code, strs, comments = [], [], [], []
    depth, i, line, start = 0, 0, 1, 1
    n = len(src)
    while i < n:
        c = src[i]
        if c == "#":
            j = src.find("\n", i)
            j = n if j < 0 else j
            comments.append(src[i + 1:j].strip())
            i = j
            continue
        if c in "\"'" or (c in "&^r" and i + 1 < n and src[i + 1] in "\"'" and (i == 0 or not (src[i - 1].isalnum() or src[i - 1] == "_"))):
            prefix = ""
            if c in "&^r":
                prefix, i = c, i + 1
            q = src[i]
            triple = src.startswith(q * 3, i)
            end = q * 3 if triple else q
            i += len(end)
            buf = []
            while i < n and not src.startswith(end, i):
                ch = src[i]
                if ch == "\\" and prefix != "r" and i + 1 < n:
                    nx = src[i + 1]
                    buf.append({"n": "\n", "t": "\t", "\"": "\"", "'": "'", "\\": "\\"}.get(nx, "\\" + nx))
                    i += 2
                    continue
                if ch == "\n":
                    line += 1
                buf.append(ch)
                i += 1
            i += len(end)
            if prefix in ("&", "^"):
                code.append("N")      # StringName / NodePath: never text
            else:
                code.append(" S%d " % len(strs))
                strs.append(("".join(buf), line))
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth = max(0, depth - 1)
        if c == "\n":
            if depth == 0 and not (code and "".join(code).rstrip().endswith("\\")):
                stmts.append(("".join(code), strs, comments, start))
                code, strs, comments = [], [], []
                start = line + 1
            line += 1
        code.append(c)
        i += 1
    stmts.append(("".join(code), strs, comments, start))
    return stmts


def close_paren(code, open_at):
    depth = 0
    for k in range(open_at, len(code)):
        if code[k] in "([{":
            depth += 1
        elif code[k] in ")]}":
            depth -= 1
            if depth == 0:
                return k
    return len(code)


def text_like(s):
    return bool(LETTERS.search(s)) and not ID_LIKE.fullmatch(s) and not s.startswith(("res://", "user://"))


class Catalog:
    def __init__(self):
        self.entries = {}   # (msgid, plural) -> {refs, notes}
        self.order = []

    def add(self, msgid, ref, plural="", note=""):
        if msgid == "":
            return
        key = (msgid, plural)
        if key not in self.entries:
            # a plural entry replaces a singular one with the same msgid (gettext needs one entry)
            if plural == "" and any(k[0] == msgid and k[1] for k in self.entries):
                key = next(k for k in self.entries if k[0] == msgid and k[1])
            else:
                if plural:
                    for k in [k for k in self.entries if k[0] == msgid and k[1] == ""]:
                        old = self.entries.pop(k)
                        self.order.remove(k)
                        self.entries[key] = old
                        self.order.append(key)
                if key not in self.entries:
                    self.entries[key] = {"refs": [], "notes": []}
                    self.order.append(key)
        e = self.entries[key]
        if ref not in e["refs"]:
            e["refs"].append(ref)
        if note and note not in e["notes"]:
            e["notes"].append(note)


def from_script(cat, path):
    rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
    for code, strs, comments, _start in scan(open(path, encoding="utf-8").read()):
        if not strs:
            continue
        if any("NO_TRANSLATE" in c for c in comments):
            continue
        note = " ".join(c.split("TRANSLATORS:", 1)[1].strip() for c in comments if "TRANSLATORS:" in c)
        picked = set()

        def take(idx, always=False):
            s, ln = strs[idx]
            if always or text_like(s):
                cat.add(s, "%s:%d" % (rel, ln), note=note)
            picked.add(idx)

        for m in TR_CALL.finditer(code):
            args = code[m.end():close_paren(code, m.end() - 1)]
            ids = re.findall(r"^\s*S(\d+)\s*(?:,\s*S(\d+))?", args)
            if not ids:
                continue
            a, b = ids[0]
            if m.group(1).endswith("tr_n") and b:
                s, ln = strs[int(a)]
                cat.add(s, "%s:%d" % (rel, ln), plural=strs[int(b)][0], note=note)
                picked.update([int(a), int(b)])
            else:
                take(int(a), always=True)
        if any(re.search(r"\bi18n\b", c) for c in comments):
            for k in range(len(strs)):
                if k not in picked:
                    take(k)
            continue
        spans = []
        for m in UI_CALL.finditer(code):
            spans.append((m.end(), close_paren(code, m.end() - 1)))
        for m in PROP.finditer(code):
            spans.append((m.end(), len(code)))
        for a, b in spans:
            for k in re.findall(r"S(\d+)", code[a:b]):
                if int(k) not in picked:
                    take(int(k))


def from_json(cat):
    for pattern, keys in (("maps/*.json", ("name", "description")), ("missions/*.json", ("name", "brief"))):
        for path in sorted(glob.glob(os.path.join(ROOT, pattern))):
            if path.endswith("index.json"):
                continue
            d = json.load(open(path, encoding="utf-8"))
            rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
            for k in keys:
                if isinstance(d.get(k), str):
                    cat.add(d[k], rel, note="%s %s (%s)" % (pattern.split("/")[0][:-1], k, d.get("id", "")))


def build_pot():
    cat = Catalog()
    for path in sorted(glob.glob(os.path.join(ROOT, "scripts", "*.gd"))):
        from_script(cat, path)
    from_json(cat)
    pot = polib.POFile(wrapwidth=0)
    pot.metadata = {
        "Project-Id-Version": "Cavern",
        "MIME-Version": "1.0",
        "Content-Type": "text/plain; charset=UTF-8",
        "Content-Transfer-Encoding": "8bit",
    }
    pot.header = "Cavern player text. Made by tools/gen_pot.py; do not edit, edit locale/<lang>.po instead."
    for key in cat.order:
        msgid, plural = key
        e = cat.entries[key]
        flags = ["c-format"] if FORMAT.search(msgid) or FORMAT.search(plural) else []
        ent = polib.POEntry(msgid=msgid, msgstr="", occurrences=[(r.rsplit(":", 1)[0], r.rsplit(":", 1)[1]) if ":" in r else (r, "") for r in e["refs"]],
                            flags=flags, comment="\n".join(e["notes"]))
        if plural:
            ent.msgid_plural = plural
            ent.msgstr_plural = {0: "", 1: ""}
        pot.append(ent)
    return pot


def placeholders(s):
    """in order: GDScript's % has no positional %1$s, so a translation must keep the order"""
    return FORMAT.findall(s.replace("%%", ""))


def check(po, lang):
    """problems in one translation: missing / fuzzy entries, placeholder mismatches"""
    missing, bad = [], []
    for e in po:
        if e.obsolete:
            continue
        outs = list(e.msgstr_plural.values()) if e.msgid_plural else [e.msgstr]
        if "fuzzy" in e.flags or any(o == "" for o in outs):
            missing.append(e.msgid)
            continue
        want = placeholders(e.msgid)
        for o in outs:
            if placeholders(o) != want:
                bad.append("%s: %r -> %r" % (lang, e.msgid, o))
    return missing, bad


def main():
    pot = build_pot()
    os.makedirs(os.path.dirname(POT), exist_ok=True)
    pot.save(POT)
    print("locale/cavern.pot: %d messages" % len(pot))
    if "--pot-only" in sys.argv:
        return 0
    status = 0
    for path in sorted(glob.glob(os.path.join(ROOT, "locale", "*.po"))):
        po = polib.pofile(path, wrapwidth=0)
        po.merge(pot)
        for e in [e for e in po if e.obsolete]:
            po.remove(e)
        po.wrapwidth = 0
        po.save(path)
        missing, bad = check(po, os.path.basename(path)[:-3])
        done = len(po) - len(missing)
        print("%s: %d / %d translated (%d%%)%s" % (os.path.relpath(path, ROOT), done, len(po), 100 * done // max(1, len(po)),
                                                  "" if not bad else ", %d placeholder problems" % len(bad)))
        if "--check" in sys.argv:
            for m in missing[:20]:
                print("   missing: %r" % m)
            for b in bad:
                print("   " + b)
            if missing or bad:
                status = 1
    return status


if __name__ == "__main__":
    sys.exit(main())
