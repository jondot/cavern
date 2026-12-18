"""Adds a level sent in through the "Send in a level" issue form to community/.
Reads the issue text on stdin, writes community/<id>.json and lists it in community/index.json.
The game's own checks (./run.sh test validate) run on it afterwards.
Prints the level's name on success; exits 1 with a reason otherwise.
Usage: python3 -I tools/add_community_level.py < issue_body.txt"""
import json
import pathlib
import re
import sys

MAX_BYTES = 1 << 20   # MapLimits.MAX_BYTES
ROOT = pathlib.Path(__file__).resolve().parent.parent / "community"


def fail(why):
    print(why)
    sys.exit(1)


body = sys.stdin.read()
part = body.split("### Level\n", 1)[-1]          # the form's "Level" box
a, b = part.find("{"), part.rfind("}")
if a < 0 or b <= a:
    fail("I couldn't find the level in the issue. Paste it into the Level box.")
text = part[a:b + 1]
if len(text.encode()) > MAX_BYTES:
    fail("That level is too big.")
try:
    level = json.loads(text)
except ValueError:
    fail("The level text is cut off or changed. Press SHARE again and paste it whole.")
if not isinstance(level, dict) or level.get("format") != "cavern-map/1":
    fail("That isn't a Cavern level.")
lid = level.get("id")
if not isinstance(lid, str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", lid):
    fail("The level's id should be short, lowercase letters, digits and dashes.")

file = f"{lid}.json"
index_path = ROOT / "index.json"
index = json.loads(index_path.read_text())
old = ROOT / file
if old.exists():
    was = json.loads(old.read_text()).get("version", 1)
    if int(level.get("version", 1)) <= int(was):
        fail(f"The pack already has this level at version {was}. Save it again in the maker to make a newer version.")
(ROOT / file).write_text(json.dumps(level, indent="\t", ensure_ascii=False) + "\n")
if not any(e.get("file") == file for e in index["maps"]):
    index["maps"].append({"file": file})
index_path.write_text(json.dumps(index, indent="\t") + "\n")
print(str(level.get("name", lid))[:80])
