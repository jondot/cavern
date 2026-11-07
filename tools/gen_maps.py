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
    # free-form rock (pillars, stalactites, walls): [(x, y), ...] outlines, lightly roughened
    for pts in spec.get("rocks", []):
        islands.append(roughen(Polygon(pts).buffer(0), rng, spec.get("rock_rough", 10), 20))
    # "perch": r on a pad puts it on top of a floating boulder of radius r
    for p in spec["pads"]:
        if "perch" in p:
            x, y = p["pos"]; r = p["perch"]
            g = affinity.scale(Point(x, y + 40 + 0.9 * r).buffer(1, quad_segs=10), r * 1.1, r * rng.uniform(0.6, 0.9))
            islands.append(roughen(g, rng, r * 0.1, 18))
    # every pad gets a solid plinth so it's a real landing platform even mid-air
    for p in spec["pads"]:
        x, y = p["pos"]; w = p.get("width", 110)
        plinth = p.get("plinth", 40 + 0.9 * p["perch"] if "perch" in p else 260)
        islands.append(box(x - w / 2 - 12, y, x + w / 2 + 12, y + plinth))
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


def loop_path(cx, cy, rx, ry, n=28):
    """Closed elliptical racetrack centre-line."""
    return [(cx + rx * math.cos(2 * math.pi * i / n), cy + ry * math.sin(2 * math.pi * i / n)) for i in range(n + 1)]


def floor_pillar(x, top, w, base):
    return [(x - w / 2, base), (x - w / 2 + 12, top), (x + w / 2 - 12, top), (x + w / 2, base)]


def ceiling_pillar(x, bottom, w, base=0):
    return [(x - w / 2, base), (x + w / 2, base), (x + w / 2 - 18, bottom), (x - w / 2 + 18, bottom)]


# Levels 7-16: each one is a route network (chambers + tunnels with loops), checked by check_map().
SPECS += [
    {
        "id": "worm-burrow", "version": 1, "name": "Wiggly Worm Burrow", "style": "papercraft", "seed": 101,
        "players": [2, 4],
        "description": "Zoom along two long wiggly burrows and loop round to surprise your friends.",
        "size": [3400, 1600],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(330, 420), (900, 380), (1500, 470), (2100, 390), (2700, 460), (3070, 420)], "width": 175},
            {"path": [(330, 1180), (900, 1230), (1500, 1140), (2100, 1240), (2700, 1150), (3070, 1180)], "width": 185},
            {"path": [(320, 420), (320, 1180)], "width": 165, "wobble": 30},
            {"path": [(3080, 420), (3080, 1180)], "width": 165, "wobble": 30},
            {"path": [(1700, 440), (1700, 1190)], "width": 160, "wobble": 25},
        ],
        "chambers": [(330, 1180, 230, 150), (3070, 1180, 230, 150), (360, 420, 230, 140), (3040, 420, 230, 140),
                     (1700, 820, 290, 170), (1000, 1230, 180, 120), (2400, 430, 180, 120)],
        "pads": [
            {"pos": [330, 1300], "width": 120, "home": 0},
            {"pos": [3070, 1300], "width": 120, "home": 1},
            {"pos": [500, 530], "width": 110, "home": 2, "plinth": 80},
            {"pos": [2900, 530], "width": 110, "home": 3, "plinth": 80},
            {"pos": [1520, 960], "width": 100, "kind": "ammo", "plinth": 60},
            {"pos": [1880, 960], "width": 100, "kind": "ammo", "plinth": 60},
            {"pos": [1000, 1330], "width": 110, "kind": "fuel"},
            {"pos": [2400, 530], "width": 110, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "crystal-racetrack", "version": 1, "name": "Crystal Racetrack", "style": "luminara", "seed": 102,
        "players": [2, 4],
        "description": "Race round the glowing loop and ambush your friends from the middle shortcut.",
        "size": [3200, 2000],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": loop_path(1600, 1000, 1250, 680), "width": 210, "wobble": 20},
            {"path": [(350, 1000), (1000, 960), (1600, 1000), (2200, 960), (2850, 1000)], "width": 165, "wobble": 30},
        ],
        "chambers": [(350, 1000, 200, 170), (2850, 1000, 200, 170), (1600, 1680, 300, 140), (1600, 320, 300, 140),
                     (1600, 1000, 280, 170), (900, 1560, 190, 130), (2300, 1560, 190, 130),
                     (900, 440, 190, 130), (2300, 440, 190, 130)],
        "pads": [
            {"pos": [900, 1670], "width": 120, "home": 0},
            {"pos": [2300, 1670], "width": 120, "home": 1},
            {"pos": [900, 550], "width": 110, "home": 2},
            {"pos": [2300, 550], "width": 110, "home": 3},
            {"pos": [1600, 450], "width": 120, "kind": "ammo"},
            {"pos": [1600, 1800], "width": 120, "kind": "fuel", "plinth": 130},
            {"pos": [1600, 1150], "width": 120, "kind": "missiles", "stock": 3, "plinth": 120},
        ],
    },
    {
        "id": "beanstalk-tower", "version": 1, "name": "Beanstalk Tower", "style": "steel-abyss", "seed": 103,
        "players": [2, 4],
        "description": "Climb the giant tower ledge by ledge and grab fuel on the way up.",
        "size": [1900, 3400],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(950, 300), (950, 3100)], "width": 440, "wobble": 15},
            {"path": [(300, 620), (300, 2820)], "width": 165, "wobble": 25},
            {"path": [(1600, 620), (1600, 2820)], "width": 165, "wobble": 25},
            {"path": [(300, 650), (950, 650)], "width": 170, "wobble": 15},
            {"path": [(300, 1700), (950, 1700)], "width": 170, "wobble": 15},
            {"path": [(300, 2800), (950, 2800)], "width": 170, "wobble": 15},
            {"path": [(950, 650), (1600, 650)], "width": 170, "wobble": 15},
            {"path": [(950, 1200), (1600, 1200)], "width": 170, "wobble": 15},
            {"path": [(950, 2250), (1600, 2250)], "width": 170, "wobble": 15},
            {"path": [(950, 2800), (1600, 2800)], "width": 170, "wobble": 15},
        ],
        "chambers": [(950, 330, 420, 170), (950, 3080, 460, 170),
                     (560, 2800, 170, 120), (1340, 1200, 170, 120), (560, 650, 170, 120), (1340, 2250, 170, 120)],
        "pads": [
            {"pos": [560, 2910], "width": 110, "home": 0, "plinth": 90},
            {"pos": [1340, 1310], "width": 110, "home": 1},
            {"pos": [560, 760], "width": 110, "home": 2},
            {"pos": [1340, 2360], "width": 110, "home": 3},
            {"pos": [790, 1350], "width": 100, "kind": "fuel", "plinth": 70},
            {"pos": [790, 2400], "width": 100, "kind": "fuel", "plinth": 70},
            {"pos": [1110, 1800], "width": 100, "kind": "ammo", "plinth": 70},
            {"pos": [950, 3230], "width": 130, "kind": "ammo", "plinth": 100},
            {"pos": [1250, 470], "width": 110, "kind": "missiles", "stock": 3, "plinth": 80},
        ],
    },
    {
        "id": "shadow-maze", "version": 1, "name": "Shadow Twins Maze", "style": "umbra", "seed": 104,
        "players": [2, 4],
        "description": "Two spooky mazes side by side; find the two secret ways across.",
        "size": [3000, 2200],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            # left maze: rows + columns at x=350/1250 full, x=800 upper half only
            {"path": [(350, 450), (800, 450), (1250, 450)], "width": 155, "wobble": 25},
            {"path": [(350, 1100), (800, 1100), (1250, 1100)], "width": 155, "wobble": 25},
            {"path": [(350, 1750), (800, 1750), (1250, 1750)], "width": 155, "wobble": 25},
            {"path": [(350, 450), (350, 1100), (350, 1750)], "width": 155, "wobble": 25},
            {"path": [(1250, 450), (1250, 1100), (1250, 1750)], "width": 155, "wobble": 25},
            {"path": [(800, 450), (800, 1100)], "width": 155, "wobble": 25},
            # right maze: mirror, but x=2200 lower half only
            {"path": [(1750, 450), (2200, 450), (2650, 450)], "width": 155, "wobble": 25},
            {"path": [(1750, 1100), (2200, 1100), (2650, 1100)], "width": 155, "wobble": 25},
            {"path": [(1750, 1750), (2200, 1750), (2650, 1750)], "width": 155, "wobble": 25},
            {"path": [(1750, 450), (1750, 1100), (1750, 1750)], "width": 155, "wobble": 25},
            {"path": [(2650, 450), (2650, 1100), (2650, 1750)], "width": 155, "wobble": 25},
            {"path": [(2200, 1100), (2200, 1750)], "width": 155, "wobble": 25},
            # the two secret ways across
            {"path": [(1250, 450), (1750, 450)], "width": 165, "wobble": 20},
            {"path": [(1250, 1750), (1750, 1750)], "width": 165, "wobble": 20},
        ],
        "chambers": [(350, 1750, 170, 130), (2650, 1750, 170, 130), (370, 450, 200, 130), (2630, 450, 200, 130),
                     (800, 1100, 170, 120), (2200, 1750, 170, 120), (1500, 450, 230, 130), (1500, 1750, 260, 140),
                     (800, 450, 120, 100), (1250, 1100, 120, 100), (1750, 1100, 120, 100), (2200, 450, 120, 100)],
        "pads": [
            {"pos": [350, 1860], "width": 120, "home": 0},
            {"pos": [2650, 1860], "width": 120, "home": 1},
            {"pos": [490, 560], "width": 110, "home": 2, "plinth": 70},
            {"pos": [2510, 560], "width": 110, "home": 3, "plinth": 70},
            {"pos": [800, 1210], "width": 110, "kind": "ammo"},
            {"pos": [2200, 1860], "width": 110, "kind": "ammo"},
            {"pos": [1500, 570], "width": 120, "kind": "fuel"},
            {"pos": [1500, 1880], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "moon-park", "version": 1, "name": "Bouncy Moon Park", "style": "voxel-storm", "seed": 105,
        "players": [2, 4],
        "description": "Float between tall moon pillars where everything drifts slowly.",
        "size": [3200, 1900],
        "physics": {"gravity": 70, "linear_damp": 0.05},
        "tunnels": [
            {"path": [(250, 1500), (1600, 1520), (2950, 1500)], "width": 500, "wobble": 30},
            {"path": [(250, 450), (1600, 430), (2950, 450)], "width": 400, "wobble": 30},
        ],
        "chambers": [(1600, 950, 1500, 820)],
        "rocks": [floor_pillar(900, 1150, 190, 1900), floor_pillar(2300, 1150, 190, 1900),
                  floor_pillar(1600, 1350, 230, 1900),
                  ceiling_pillar(1250, 680, 170), ceiling_pillar(1950, 680, 170)],
        "islands": [(520, 900, 110), (2680, 900, 110)],
        "pads": [
            {"pos": [350, 1740], "width": 120, "home": 0},
            {"pos": [2850, 1740], "width": 120, "home": 1},
            {"pos": [900, 1150], "width": 110, "home": 2, "plinth": 100},
            {"pos": [2300, 1150], "width": 110, "home": 3, "plinth": 100},
            {"pos": [1600, 1350], "width": 120, "kind": "ammo", "plinth": 100},
            {"pos": [1250, 1740], "width": 110, "kind": "fuel"},
            {"pos": [1950, 1740], "width": 110, "kind": "ammo"},
            {"pos": [1600, 700], "width": 110, "kind": "missiles", "stock": 3, "perch": 120},
        ],
    },
    {
        "id": "zigzag-slide", "version": 1, "name": "Zig-Zag Slide", "style": "papercraft", "seed": 106,
        "players": [2, 4],
        "description": "Swoop down the zig-zag slide and zip back up the shortcut shaft.",
        "size": [2200, 3400],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(350, 320), (1850, 750), (350, 1250), (1850, 1750), (350, 2250), (1850, 2750), (550, 3150)],
             "width": 190, "wobble": 30},
            {"path": [(1100, 480), (1100, 3000)], "width": 165, "wobble": 30},
        ],
        "chambers": [(330, 320, 230, 150), (1870, 750, 230, 150), (330, 1250, 230, 150), (1870, 1750, 230, 150),
                     (330, 2250, 230, 150), (1870, 2750, 230, 150), (600, 3150, 380, 150)],
        "pads": [
            {"pos": [250, 450], "width": 110, "home": 0, "plinth": 120},
            {"pos": [1950, 880], "width": 110, "home": 1, "plinth": 120},
            {"pos": [250, 2380], "width": 110, "home": 2, "plinth": 120},
            {"pos": [1950, 2880], "width": 110, "home": 3, "plinth": 120},
            {"pos": [250, 1380], "width": 110, "kind": "fuel", "plinth": 120},
            {"pos": [1950, 1880], "width": 110, "kind": "fuel", "plinth": 120},
            {"pos": [420, 3280], "width": 120, "kind": "missiles", "stock": 3, "plinth": 60},
            {"pos": [820, 3280], "width": 120, "kind": "ammo", "plinth": 60},
        ],
    },
    {
        "id": "star-hourglass", "version": 1, "name": "Starry Hourglass", "style": "luminara", "seed": 107,
        "players": [2, 4],
        "description": "Two big glowing caves joined by a skinny middle and two secret side paths.",
        "size": [2600, 3200],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(1300, 1300), (1300, 1900)], "width": 190, "wobble": 15},
            {"path": [(520, 1150), (230, 1600), (520, 2050)], "width": 165, "wobble": 25},
            {"path": [(2080, 1150), (2370, 1600), (2080, 2050)], "width": 165, "wobble": 25},
        ],
        "chambers": [(1300, 850, 1000, 560), (1300, 2350, 1000, 560)],
        "pads": [
            {"pos": [800, 1320], "width": 120, "home": 0},
            {"pos": [1800, 1320], "width": 120, "home": 1},
            {"pos": [800, 2820], "width": 120, "home": 2},
            {"pos": [1800, 2820], "width": 120, "home": 3},
            {"pos": [1300, 2895], "width": 130, "kind": "ammo", "plinth": 100},
            {"pos": [1300, 620], "width": 110, "kind": "missiles", "stock": 3, "perch": 130},
            {"pos": [1300, 2200], "width": 110, "kind": "fuel", "perch": 110},
        ],
    },
    {
        "id": "spider-hub", "version": 1, "name": "Spider Hub", "style": "steel-abyss", "seed": 108,
        "players": [2, 4],
        "description": "Four tunnels meet in a giant hub, with an outer ring for sneaky flanking.",
        "size": [2800, 2800],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(1400, 1100), (1400, 420)], "width": 175, "wobble": 25},
            {"path": [(1400, 1700), (1400, 2380)], "width": 175, "wobble": 25},
            {"path": [(1020, 1400), (420, 1400)], "width": 175, "wobble": 25},
            {"path": [(1780, 1400), (2380, 1400)], "width": 175, "wobble": 25},
            {"path": loop_path(1400, 1400, 1020, 1020, 32), "width": 155, "wobble": 20},
        ],
        "chambers": [(1400, 1400, 380, 300), (1400, 380, 280, 150), (1400, 2420, 280, 150),
                     (380, 1400, 220, 170), (2420, 1400, 220, 170),
                     (679, 679, 170, 130), (2121, 679, 170, 130), (679, 2121, 170, 130), (2121, 2121, 170, 130)],
        "pads": [
            {"pos": [560, 1560], "width": 110, "home": 0, "plinth": 120},
            {"pos": [2240, 1560], "width": 110, "home": 1, "plinth": 120},
            {"pos": [1200, 520], "width": 110, "home": 2},
            {"pos": [1400, 2560], "width": 120, "home": 3, "plinth": 160},
            {"pos": [1180, 1640], "width": 110, "kind": "ammo"},
            {"pos": [1620, 1640], "width": 110, "kind": "ammo"},
            {"pos": [1400, 1300], "width": 100, "kind": "missiles", "stock": 3, "perch": 90},
            {"pos": [679, 2240], "width": 110, "kind": "fuel"},
            {"pos": [2121, 2240], "width": 110, "kind": "fuel"},
        ],
    },
    {
        "id": "cheese-cave", "version": 1, "name": "Cheese Cave", "style": "voxel-storm", "seed": 109,
        "players": [2, 4],
        "description": "A cave full of holes and floating rocks to dodge round and hide behind.",
        "size": [3200, 2200],
        "physics": {"gravity": 120, "linear_damp": 0.1},
        "tunnels": [],
        "chambers": [(800, 600, 700, 500), (2400, 600, 700, 500), (800, 1600, 700, 500), (2400, 1600, 700, 500),
                     (1600, 1100, 800, 600)],
        "islands": [(1150, 430, 115), (1600, 680, 170), (2050, 430, 115),
                    (1350, 1720, 95), (1850, 1720, 95), (330, 1250, 100), (2870, 1250, 100)],
        "pads": [
            {"pos": [400, 2000], "width": 120, "home": 0},
            {"pos": [2800, 2000], "width": 120, "home": 1},
            {"pos": [600, 560], "width": 110, "home": 2, "perch": 150},
            {"pos": [2600, 560], "width": 110, "home": 3, "perch": 150},
            {"pos": [1000, 1000], "width": 110, "kind": "ammo", "perch": 160},
            {"pos": [2200, 1000], "width": 110, "kind": "ammo", "perch": 160},
            {"pos": [1600, 1340], "width": 110, "kind": "missiles", "stock": 3, "perch": 150},
            {"pos": [1100, 2020], "width": 110, "kind": "fuel"},
            {"pos": [2100, 2020], "width": 110, "kind": "fuel"},
        ],
    },
    {
        "id": "keyhole-duel", "version": 1, "name": "Keyhole Showdown", "style": "umbra", "seed": 110,
        "players": [2, 2],
        "description": "A two-pilot duel where the quick way through is a tiny keyhole in the wall.",
        "size": [2400, 1800],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(420, 1000), (800, 920), (1200, 890), (1600, 920), (1980, 1000)], "width": 220, "wobble": 30},
            {"path": [(420, 800), (700, 330), (1200, 230), (1700, 330), (1980, 800)], "width": 165, "wobble": 25},
            {"path": [(520, 1350), (750, 1560), (1200, 1610), (1650, 1560), (1880, 1350)], "width": 165, "wobble": 25},
        ],
        "chambers": [(420, 1100, 300, 350), (1980, 1100, 300, 350), (1200, 900, 450, 480)],
        "rocks": [[(1140, 350), (1260, 350), (1250, 820), (1150, 820)],
                  [(1150, 965), (1250, 965), (1260, 1450), (1140, 1450)]],
        "rock_rough": 7,
        "pads": [
            {"pos": [330, 1440], "width": 120, "home": 0},
            {"pos": [2070, 1440], "width": 120, "home": 1},
            {"pos": [950, 1290], "width": 110, "kind": "ammo"},
            {"pos": [1450, 1290], "width": 110, "kind": "ammo"},
            {"pos": [1200, 300], "width": 110, "kind": "missiles", "stock": 2, "plinth": 60},
            {"pos": [1200, 1680], "width": 110, "kind": "fuel", "plinth": 50},
        ],
    },
]


CLEARANCE = 40     # ship clearance radius (px): free space is eroded by this much
COMFORT = 55       # informational: are pads still connected with roomier (110 px) passages?
LIFT = 25          # a ship may rise this far off its pad before it needs full clearance


def check_map(m):
    """Traversability check on the map as the game sees it (its solids).

    Free space = map rectangle minus solids, eroded by CLEARANCE. Every pad's spawn point
    (pos + (0, -30)) must reach ONE connected component of it within LIFT px (the floor is
    right under it, so the point itself sits inside the eroded band), and the point just
    below each pad must be rock. Returns (ok, report_line, problems)."""
    W, H = m["size"]
    rock = unary_union([Polygon(list(zip(s[0::2], s[1::2]))).buffer(0) for s in m["solids"]])
    free = box(0, 0, W, H).difference(rock)
    problems = []

    def comps_of(r):
        e = free.buffer(-r)
        return [g for g in (e.geoms if hasattr(e, "geoms") else [e]) if not g.is_empty]

    def pad_comp(comps, p, lift=LIFT):
        x, y = p["pos"]
        sp = Point(x, y - 30)
        best, dist = None, 1e9
        for i, c in enumerate(comps):
            d = c.distance(sp)
            if d < dist:
                best, dist = i, d
        return (best if dist <= lift else None), dist

    comps = comps_of(CLEARANCE)
    hit = []
    for k, p in enumerate(m["pads"]):
        ci, d = pad_comp(comps, p)
        hit.append(ci)
        if ci is None:
            problems.append(f"pad {k} {p['pos']}: no clearance within {LIFT}px of spawn (nearest {d:.0f}px)")
        x, y = p["pos"]
        if not rock.contains(Point(x, y + 4)):
            problems.append(f"pad {k} {p['pos']}: no rock under the pad")
    used = {c for c in hit if c is not None}
    if len(used) > 1:
        groups = {c: [k for k, h in enumerate(hit) if h == c] for c in used}
        problems.append(f"pads split across {len(used)} regions: {sorted(groups.values())}")
    # free space nobody can reach from a pad (sealed pockets); not fatal, but reported
    pockets = [c for i, c in enumerate(comps) if i not in used and c.area > 2000]
    comfy = comps_of(COMFORT)
    ch = {pad_comp(comfy, p, LIFT + COMFORT - CLEARANCE)[0] for p in m["pads"]}
    comfort = "yes" if len(ch) == 1 and None not in ch else "no"
    ok = not problems
    line = (f"{m['id']:<18} {'OK  ' if ok else 'FAIL'} pads={len(m['pads'])} regions@{CLEARANCE}px={len(comps)} "
            f"sealed_pockets={len(pockets)} connected@{COMFORT}px={comfort}")
    return ok, line, problems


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

    # every map in maps/ (built-in or hand-made) must be traversable pad to pad
    print(f"\nconnectivity (clearance {CLEARANCE}px, spawn = pad + (0,-30)):")
    failed = 0
    for fn in sorted(os.listdir(OUT)):
        if not fn.endswith(".json") or fn == "index.json":
            continue
        with open(os.path.join(OUT, fn)) as f:
            m = json.load(f)
        ok, line, problems = check_map(m)
        print("  " + line)
        for pr in problems:
            print("      ! " + pr)
        failed += not ok
    if failed:
        print(f"\nFAILED: {failed} map(s) are not traversable", file=sys.stderr)
        sys.exit(1)
    print("all maps traversable")
