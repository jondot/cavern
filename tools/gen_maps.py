#!/usr/bin/env python3
"""
Cavern map generator (authoring tool, not part of the game runtime).

Maps are plain JSON (format "cavern-map/1"). This script carves caves out of a
solid rectangle with Shapely (GEOS) boolean ops, roughens the walls, then
decomposes the solid rock into hole-free polygons the physics engine can use.

    pip install shapely numpy
    python3 tools/gen_maps.py            # writes maps/*.json + maps/index.json

Hand-written or editor-made maps only need to follow the same JSON format.
"""
import json, math, os, sys
import numpy as np
from shapely.geometry import Polygon, MultiPolygon, LineString, Point, box
from shapely.ops import unary_union, split
from shapely import affinity

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "maps")


def noisy_line(pts, rng, wobble=40, step=60):
    """Densify a polyline and wobble it so tunnels look organic."""
    line = LineString(pts).segmentize(step)
    coords = list(line.coords)
    out = [coords[0]]
    phase = rng.uniform(0, 100)
    for i, (x, y) in enumerate(coords[1:-1], 1):
        out.append((x + wobble * math.sin(i * 0.9 + phase), y + wobble * math.cos(i * 0.7 + phase * 1.3)))
    out.append(coords[-1])
    return LineString(out)


def roughen(poly, rng, amp=14, seg=22):
    """Displace boundary vertices along a smooth noise field (rocky walls)."""
    def jit(ring):
        ring = LineString(ring.coords).segmentize(seg)
        cs = list(ring.coords)[:-1]
        n = len(cs)
        f1, f2, p1, p2 = rng.uniform(0.15, 0.35), rng.uniform(0.6, 1.2), rng.uniform(0, 7), rng.uniform(0, 7)
        res = []
        for i, (x, y) in enumerate(cs):
            d = amp * (0.7 * math.sin(i * f1 + p1) + 0.3 * math.sin(i * f2 + p2)) + rng.normal(0, amp * 0.15)
            res.append((x + d * math.sin(x * 0.011 + y * 0.007), y + d * math.cos(x * 0.009 - y * 0.013)))
        return res
    geoms = poly.geoms if isinstance(poly, MultiPolygon) else [poly]
    parts = []
    for g in geoms:
        p = Polygon(jit(g.exterior), [jit(i) for i in g.interiors]).buffer(0)
        parts.append(p)
    return unary_union(parts)


def no_holes(geom):
    """Split polygons until none has interior rings (collision polygons can't have holes)."""
    todo = list(geom.geoms) if hasattr(geom, "geoms") else [geom]
    done = []
    while todo:
        g = todo.pop()
        if g.is_empty or g.area < 30:
            continue
        if g.geom_type == "MultiPolygon":
            todo.extend(g.geoms); continue
        if g.geom_type != "Polygon":
            continue
        if not g.interiors:
            done.append(g); continue
        hole = Polygon(g.interiors[0]).representative_point()
        minx, miny, maxx, maxy = g.bounds
        cut = LineString([(hole.x, miny - 10), (hole.x, maxy + 10)])
        pieces = split(g, cut)
        todo.extend(pieces.geoms)
    return done


def tile(geom, size):
    minx, miny, maxx, maxy = geom.bounds
    out = []
    x = minx
    while x < maxx:
        y = miny
        while y < maxy:
            c = geom.intersection(box(x, y, x + size, y + size))
            if not c.is_empty:
                out.append(c)
            y += size
        x += size
    return unary_union([]) if not out else out


def pad_json(p):
    """Spec pad -> map pad. kind: home | fuel | ammo | missiles (see level.gd); plinth is generator-only."""
    out = {"pos": p["pos"], "width": p.get("width", 110), "home": p.get("home", -1)}
    for k in ("kind", "stock"):
        if k in p:
            out[k] = p[k]
    return out


def build(spec):
    rng = np.random.default_rng(spec["seed"])
    W, H = spec["size"]
    frame = box(0, 0, W, H)
    open_parts = []
    for t in spec["tunnels"]:
        open_parts.append(noisy_line(t["path"], rng, t.get("wobble", 40)).buffer(t["width"] / 2, quad_segs=6))
    for c in spec.get("chambers", []):
        x, y, rx, ry = c
        open_parts.append(affinity.scale(Point(x, y).buffer(1, quad_segs=24), rx, ry))
    cave = unary_union(open_parts).intersection(box(60, 60, W - 60, H - 60))
    cave = roughen(cave.simplify(4), rng, spec.get("rough", 16))

    # pads: flat floors carved in after roughening so landing surfaces stay true
    pad_rooms = []
    for p in spec["pads"]:
        x, y = p["pos"]; w = p.get("width", 110)
        pad_rooms.append(box(x - w / 2 - 50, y - 150, x + w / 2 + 50, y))
    cave = unary_union([cave] + pad_rooms)

    solid = frame.difference(cave)
    islands = []
    for isl in spec.get("islands", []):
        x, y, r = isl
        g = affinity.scale(Point(x, y).buffer(1, quad_segs=10), r, r * rng.uniform(0.5, 0.9))
        islands.append(roughen(g, rng, r * 0.12, 18))
    # every pad gets a solid plinth so it's a real landing platform even mid-air
    for p in spec["pads"]:
        x, y = p["pos"]; w = p.get("width", 110)
        islands.append(box(x - w / 2 - 12, y, x + w / 2 + 12, y + p.get("plinth", 260)))
    if islands:
        solid = unary_union([solid] + islands)
    solid = solid.simplify(1.5)

    edges = []
    for g in (solid.geoms if hasattr(solid, "geoms") else [solid]):
        for ring in [g.exterior] + list(g.interiors):
            cs = list(ring.coords)[:-1]
            # skip the outer frame ring (it's off-screen border)
            if all(x in (0, W) or y in (0, H) for x, y in cs):
                continue
            edges.append({"closed": True, "points": [round(v, 1) for xy in cs for v in xy]})

    pieces = []
    for chunk in tile(solid, 512):
        pieces.extend(no_holes(chunk))
    solids = []
    for p in pieces:
        p = p.buffer(0)
        if p.geom_type != "Polygon" or p.area < 30:
            continue
        cs = list(p.exterior.coords)[:-1]
        if len(cs) >= 3:
            solids.append([round(v, 1) for xy in cs for v in xy])

    return {
        "format": "cavern-map/1",
        "id": spec["id"],
        "name": spec["name"],
        "author": "cavern-gen",
        "version": spec.get("version", 1),
        "description": spec["description"],
        "style": spec["style"],          # style id from styles/*.json; players can override in the menu
        "players": spec["players"],
        "size": [W, H],
        "physics": spec["physics"],
        "pads": [pad_json(p) for p in spec["pads"]],
        "solids": solids,
        "edges": edges,
    }


SPECS = [
    {
        "id": "twin-caverns", "version": 2, "name": "Twin Caverns", "style": "luminara", "seed": 7, "players": [2, 4],
        "description": "Two home caves joined by a winding gallery. The classic duel.",
        "size": [2600, 1700],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(350, 1350), (420, 900), (700, 600), (1300, 700), (1900, 600), (2180, 900), (2250, 1350)], "width": 260},
            {"path": [(700, 600), (900, 300), (1300, 250), (1700, 300), (1900, 600)], "width": 200},
            {"path": [(420, 900), (800, 1200), (1300, 1350), (1800, 1200), (2180, 900)], "width": 220},
            {"path": [(1300, 700), (1300, 1350)], "width": 170, "wobble": 25},
        ],
        "chambers": [(1300, 1000, 300, 160)],
        "islands": [(1050, 980, 90), (1560, 980, 90)],
        "pads": [
            {"pos": [350, 1420], "width": 120, "home": 0},
            {"pos": [2250, 1420], "width": 120, "home": 1},
            {"pos": [700, 1000], "width": 110, "home": 2},
            {"pos": [1900, 1000], "width": 110, "home": 3},
            {"pos": [1050, 905], "width": 100, "kind": "ammo", "plinth": 60},
            {"pos": [1560, 905], "width": 100, "kind": "ammo", "plinth": 60},
            {"pos": [1300, 330], "width": 110, "kind": "missiles", "stock": 3, "plinth": 160},
        ],
    },
    {
        "id": "the-shaft", "version": 2, "name": "The Shaft", "style": "umbra", "seed": 21, "players": [2, 4],
        "description": "A deep vertical mine. Fuel is tight, gravity is not your friend.",
        "size": [1800, 3400],
        "physics": {"gravity": 175, "linear_damp": 0.1},
        "tunnels": [
            {"path": [(900, 250), (800, 900), (1000, 1600), (820, 2300), (950, 3050)], "width": 300},
            {"path": [(800, 900), (350, 1100), (300, 1600)], "width": 200},
            {"path": [(1000, 1600), (1450, 1800), (1500, 2300)], "width": 200},
            {"path": [(820, 2300), (400, 2600), (350, 3000)], "width": 190},
            {"path": [(900, 250), (1400, 400), (1450, 800)], "width": 190},
        ],
        "chambers": [(900, 3000, 320, 160), (900, 260, 260, 140)],
        "islands": [(900, 1250, 70), (900, 2650, 80)],
        "pads": [
            {"pos": [300, 1700], "width": 110, "home": 0},
            {"pos": [1500, 2400], "width": 110, "home": 1},
            {"pos": [1450, 900], "width": 110, "home": 2},
            {"pos": [350, 3100], "width": 110, "home": 3},
            {"pos": [900, 3140], "width": 140, "kind": "missiles", "stock": 4},
            {"pos": [900, 1195], "width": 90, "kind": "ammo", "plinth": 50},
            {"pos": [900, 2590], "width": 90, "kind": "ammo", "plinth": 50},
        ],
    },
    {
        "id": "crossroads", "version": 2, "name": "Crossroads", "style": "steel-abyss", "seed": 99, "players": [3, 4],
        "description": "Four corners, one central hall full of rocks. Built for four.",
        "size": [3200, 2200],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(450, 450), (1000, 700), (1600, 1100), (2200, 1500), (2750, 1750)], "width": 230},
            {"path": [(2750, 450), (2200, 700), (1600, 1100), (1000, 1500), (450, 1750)], "width": 230},
            {"path": [(450, 450), (450, 1750)], "width": 180},
            {"path": [(2750, 450), (2750, 1750)], "width": 180},
            {"path": [(1000, 300), (1600, 250), (2200, 300)], "width": 170},
            {"path": [(1000, 300), (1000, 700)], "width": 160},
            {"path": [(2200, 300), (2200, 700)], "width": 160},
        ],
        "chambers": [(1600, 1100, 480, 330)],
        "islands": [(1450, 1050, 70), (1760, 1180, 80), (1600, 920, 45)],
        "pads": [
            {"pos": [450, 560], "width": 110, "home": 0},
            {"pos": [2750, 1860], "width": 110, "home": 1},
            {"pos": [2750, 560], "width": 110, "home": 2},
            {"pos": [450, 1860], "width": 110, "home": 3},
            {"pos": [1600, 1420], "width": 130, "kind": "fuel"},
            {"pos": [1600, 335], "width": 120, "kind": "ammo", "plinth": 200},
            {"pos": [1600, 885], "width": 90, "kind": "missiles", "stock": 3, "plinth": 40},
        ],
    },
    {
        "id": "low-g-arena", "version": 2, "name": "Low-G Arena", "style": "voxel-storm", "seed": 3, "players": [2, 4],
        "description": "A wide moon cavern. Floaty flight, long ballistic arcs.",
        "size": [2800, 1500],
        "physics": {"gravity": 60, "linear_damp": 0.04},
        "tunnels": [
            {"path": [(300, 1200), (800, 700), (1400, 500), (2000, 700), (2500, 1200)], "width": 420, "wobble": 60},
        ],
        "chambers": [(1400, 800, 900, 450)],
        "islands": [(900, 800, 110), (1900, 800, 110), (1400, 1050, 70), (1400, 500, 60)],
        "pads": [
            {"pos": [300, 1300], "width": 120, "home": 0},
            {"pos": [2500, 1300], "width": 120, "home": 1},
            {"pos": [1000, 1240], "width": 110, "home": 2},
            {"pos": [1800, 1240], "width": 110, "home": 3},
            {"pos": [900, 715], "width": 110, "kind": "ammo", "plinth": 70},
            {"pos": [1900, 715], "width": 110, "kind": "ammo", "plinth": 70},
            {"pos": [1400, 450], "width": 90, "kind": "missiles", "stock": 3, "plinth": 50},
        ],
    },
    {
        "id": "paper-folds", "version": 1, "name": "Paper Folds", "style": "papercraft", "seed": 42, "players": [2, 4],
        "description": "Two long folds joined by three chutes. Ammo up top, missiles down in the basin.",
        "size": [3000, 1800],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(300, 400), (1000, 350), (1500, 450), (2000, 350), (2700, 400)], "width": 240},
            {"path": [(300, 1400), (900, 1450), (1500, 1350), (2100, 1450), (2700, 1400)], "width": 260},
            {"path": [(300, 400), (300, 1400)], "width": 180, "wobble": 30},
            {"path": [(2700, 400), (2700, 1400)], "width": 180, "wobble": 30},
            {"path": [(1500, 450), (1500, 1350)], "width": 200, "wobble": 30},
        ],
        "chambers": [(1500, 900, 320, 210)],
        "islands": [(1500, 930, 85)],
        "pads": [
            {"pos": [560, 500], "width": 110, "home": 0},
            {"pos": [2440, 500], "width": 110, "home": 1},
            {"pos": [600, 1530], "width": 110, "home": 2},
            {"pos": [2400, 1530], "width": 110, "home": 3},
            {"pos": [1000, 465], "width": 110, "kind": "ammo"},
            {"pos": [2000, 465], "width": 110, "kind": "ammo"},
            {"pos": [1500, 860], "width": 100, "kind": "fuel", "plinth": 60},
            {"pos": [1500, 1470], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "reactor", "version": 1, "name": "Reactor", "style": "steel-abyss", "seed": 11, "players": [2, 4],
        "description": "A ring around a sealed core. The missile depot sits in the core; get in and out alive.",
        "size": [2800, 2600],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(1400 + 850 * math.cos(a * math.pi / 12), 1300 + 850 * math.sin(a * math.pi / 12)) for a in range(25)],
             "width": 230, "wobble": 25},
            {"path": [(1150, 1300), (560, 1300)], "width": 120, "wobble": 15},
            {"path": [(1650, 1300), (2240, 1300)], "width": 120, "wobble": 15},
            {"path": [(800, 700), (430, 430)], "width": 190, "wobble": 15},
            {"path": [(2000, 700), (2370, 430)], "width": 190, "wobble": 15},
            {"path": [(800, 1900), (430, 2170)], "width": 190, "wobble": 15},
            {"path": [(2000, 1900), (2370, 2170)], "width": 190, "wobble": 15},
        ],
        "chambers": [(1400, 1300, 270, 200)],
        "pads": [
            {"pos": [420, 520], "width": 110, "home": 0},
            {"pos": [2380, 2260], "width": 110, "home": 1},
            {"pos": [2380, 520], "width": 110, "home": 2},
            {"pos": [420, 2260], "width": 110, "home": 3},
            {"pos": [1400, 560], "width": 120, "kind": "ammo"},
            {"pos": [1400, 2260], "width": 120, "kind": "ammo"},
            {"pos": [1400, 1480], "width": 120, "kind": "missiles", "stock": 4},
        ],
    },
]

if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    index = {"format": "cavern-index/1", "maps": []}
    for s in SPECS:
        m = build(s)
        fn = f"{m['id']}.json"
        with open(os.path.join(OUT, fn), "w") as f:
            json.dump(m, f, separators=(",", ":"))
        index["maps"].append({"id": m["id"], "name": m["name"], "file": fn, "version": m["version"]})
        print(f"{fn}: {len(m['solids'])} solids, {len(m['edges'])} edges")
    with open(os.path.join(OUT, "index.json"), "w") as f:
        json.dump(index, f, indent=1)
