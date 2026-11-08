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
from shapely import affinity, set_precision

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "maps")

CLEARANCE = 40     # ship clearance radius (px): free space is eroded by this much
COMFORT = 55       # informational: are pads still connected with roomier (110 px) passages?
LIFT = 25          # a ship may rise this far off its pad before it needs full clearance
POCKET_MAX = 400   # largest air piece (px^2) a ship can't sweep into before check_map complains
CRATE_KINDS = ("parachute", "shield", "ammo", "missiles", "mines", "spread", "laser", "bomb", "mystery")
WEAPON_KINDS = ("mines", "spread", "laser", "bomb")   # one special-weapon crate per map, cycled
# environment (scripts/hazards.gd): water / wind / lava zones, turrets, switch-operated gates
GATE_THICK = 26    # px, as in hazards.gd
SHOT_RANGE = 450   # a switch counts as usable if it can be shot from reachable air this close
FLOW_MAX = 300     # px/s^2: currents and wind stay below thrust - gravity, so you can always fight them


def polys(g):
    """Geometry -> list of its non-empty polygons."""
    if g.is_empty:
        return []
    gs = list(g.geoms) if hasattr(g, "geoms") else [g]
    return [x for x in gs if x.geom_type == "Polygon" and not x.is_empty]


def reachable(free, seeds):
    """Free space eroded by the ship clearance, keeping only the parts a seed (spawn point) touches."""
    comps = polys(free.buffer(-CLEARANCE))
    keep = [c for c in comps if any(c.distance(Point(x, y)) <= LIFT for x, y in seeds)]
    return unary_union(keep), comps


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


def solid_rings(p):
    """One hole-free piece -> flat rings as written to the map (0.1 px). Rounding each vertex on its own
    could fold a thin spike back over itself (worm-burrow once got a ring that crossed itself, which
    Geometry2D.triangulate_polygon rejects), so the piece is snapped to the 0.1 px grid with GEOS
    (set_precision keeps it valid: spikes collapse, pinches split into separate polygons)."""
    out = []
    for g in polys(set_precision(p.buffer(0), 0.1)):
        for q in no_holes(g):
            cs = [(round(x, 1), round(y, 1)) for x, y in list(q.exterior.coords)[:-1]]
            if q.area >= 30 and len(cs) >= 3 and Polygon(cs).is_valid:
                out.append([v for xy in cs for v in xy])
    return out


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


def crate_json(c):
    """Spec crate -> map crate. pos = bottom centre of the ~30 px crate, resting on rock."""
    out = {"pos": list(c["pos"]), "kind": c["kind"]}
    if "respawn" in c:
        out["respawn"] = c["respawn"]
    return out


def crate(x, y, kind, **kw):
    """Spec helper: a crate at (x, y). perch=r puts it on a floating boulder, else it sits on a small
    rock ledge (ledge = width, plinth = depth) that merges into the floor when placed on one."""
    return dict(pos=[x, y], kind=kind, **kw)


def turret(x, y, angle, **kw):
    """Spec helper: a gun turret at (x, y) whose mount faces `angle` degrees (screen coords: 0 = right,
    -90 = up, 90 = down). The generator adds a rock mount behind it and clears air in front."""
    return dict(pos=[x, y], angle=angle, **kw)


def _normal(t):
    a = math.radians(t["angle"])
    return math.cos(a), math.sin(a)


def _along(t, d):
    nx, ny = _normal(t)
    return t["pos"][0] + nx * d, t["pos"][1] + ny * d


def zone_json(z):
    """Spec zone -> map zone: rect=(x0, y0, x1, y1) or poly=[(x, y), ...]; flow (px/s^2), damp, buoyancy."""
    pts = z.get("poly") or [(z["rect"][0], z["rect"][1]), (z["rect"][2], z["rect"][1]),
                            (z["rect"][2], z["rect"][3]), (z["rect"][0], z["rect"][3])]
    out = {"kind": z["kind"], "polygon": [round(float(v), 1) for xy in pts for v in xy]}
    for k in ("flow", "damp", "buoyancy"):
        if k in z:
            out[k] = list(z[k]) if k == "flow" else z[k]
    return out


def turret_json(t):
    out = {"pos": list(t["pos"]), "angle": t["angle"]}
    for k in ("range", "hp", "respawn"):
        if k in t:
            out[k] = t[k]
    return out


def gate_json(g):
    return {"a": list(g["a"]), "b": list(g["b"]), "switch": list(g["switch"]), "open_time": g.get("open_time", 6)}


def seal_pockets(solid, W, H, seeds):
    """Turn air the ship can't get into (sealed bubbles, crevices narrower than its clearance) into rock,
    so no level has a hole you can see but never reach."""
    free = box(0, 0, W, H).difference(solid)
    reach, _ = reachable(free, seeds)
    left = free.difference(reach.buffer(CLEARANCE + 1, quad_segs=16))
    fill = [g for g in polys(left) if g.area > 150]
    return unary_union([solid] + fill) if fill else solid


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
    for r in spec.get("rooms", []):          # boxy rooms (x0, y0, x1, y1), roughened like the rest
        open_parts.append(box(*r))
    cave = unary_union(open_parts).intersection(box(60, 60, W - 60, H - 60))
    cave = roughen(cave.simplify(4), rng, spec.get("rough", 16))

    # pads: flat floors carved in after roughening so landing surfaces stay true
    pad_rooms = []
    for p in spec["pads"]:
        x, y = p["pos"]; w = p.get("width", 110)
        pad_rooms.append(box(x - w / 2 - 50, y - 150, x + w / 2 + 50, y))
    for c in spec.get("crates", []):
        x, y = c["pos"]
        pad_rooms.append(box(x - 45, y - 100, x + 45, y))
    for r in spec.get("pits", []):          # boxy dips carved after roughening (lava pools), no rng used
        pad_rooms.append(box(*r))
    for t in spec.get("extra_tunnels", []):   # added to older maps later; own rng keeps the rest unchanged
        r2 = np.random.default_rng(spec["seed"] + 1000)
        pad_rooms.append(roughen(noisy_line(t["path"], r2, t.get("wobble", 25)).buffer(t["width"] / 2, quad_segs=6)
                                 .simplify(4), r2, spec.get("rough", 16)))
    cave = unary_union([cave] + pad_rooms)

    solid = frame.difference(cave)
    islands = []
    for isl in spec.get("islands", []):
        x, y, r = isl
        g = affinity.scale(Point(x, y).buffer(1, quad_segs=10), r, r * rng.uniform(0.5, 0.9))
        islands.append(roughen(g, rng, r * 0.12, 18))
    # free-form rock (pillars, stalactites, walls): [(x, y), ...] outlines, lightly roughened
    for pts in spec.get("rocks", []):
        g = pts if isinstance(pts, (Polygon, MultiPolygon)) else Polygon(pts).buffer(0)
        islands.append(roughen(g, rng, spec.get("rock_rough", 10), 20))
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
    # crates rest on a small ledge (or a floating boulder with perch=r)
    for c in spec.get("crates", []):
        x, y = c["pos"]
        if "perch" in c:
            r = c["perch"]
            g = affinity.scale(Point(x, y + 0.75 * r).buffer(1, quad_segs=10), r * 1.1, r * 0.75)
            g = roughen(g, np.random.default_rng(int(x * 7 + y)), r * 0.08, 18)
            islands.append(g.intersection(box(x - 3 * r, y, x + 3 * r, y + 3 * r)))   # flat top under the crate
        lw = c.get("ledge", 70)
        islands.append(box(x - lw / 2, y, x + lw / 2, y + c.get("plinth", 40 if "perch" in c else 50)))
    if islands:
        solid = unary_union([solid] + islands)
    # environment: a rock mount behind each turret, a socket at each end of a gate; air in front of turrets
    env_rock = [Point(*_along(t, -24)).buffer(24, quad_segs=8) for t in spec.get("turrets", [])]
    env_rock += [Point(*g[k]).buffer(18, quad_segs=8) for g in spec.get("gates", []) for k in ("a", "b")]
    if env_rock:
        solid = unary_union([solid] + env_rock)
    env_air = [Point(*_along(t, 34)).buffer(32, quad_segs=8) for t in spec.get("turrets", [])]
    if env_air:
        solid = solid.difference(unary_union(env_air))
    # crates need their air even when they sit on a roughened rock (dune, pillar, bumper)
    crate_air = [box(c["pos"][0] - 40, c["pos"][1] - 80, c["pos"][0] + 40, c["pos"][1]) for c in spec.get("crates", [])]
    if crate_air:
        solid = solid.difference(unary_union(crate_air))
    solid = solid.simplify(1.5)
    seeds = [(p["pos"][0], p["pos"][1] - 30) for p in spec["pads"]]
    solid = seal_pockets(solid, W, H, seeds)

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
        solids.extend(solid_rings(p))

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
        **({"crates": [crate_json(c) for c in spec["crates"]]} if spec.get("crates") else {}),
        # breakable walls are on unless the level's sting is a wall that must stay (keyhole, vault door)
        **({"destructible": spec["destructible"]} if "destructible" in spec else {}),
        **({"zones": [zone_json(z) for z in spec["zones"]]} if spec.get("zones") else {}),
        **({"turrets": [turret_json(t) for t in spec["turrets"]]} if spec.get("turrets") else {}),
        **({"gates": [gate_json(g) for g in spec["gates"]]} if spec.get("gates") else {}),
        "solids": solids,
        "edges": edges,
    }


def placement_rock(m):
    """Rock as placement sees it: solids plus lava pools and (closed) gate bars, so the pod and extra
    crates never land in lava or inside a gate; also returns the lava alone for a clearance margin."""
    rock = unary_union([Polygon(list(zip(s[0::2], s[1::2]))).buffer(0) for s in m["solids"]])
    lava = [Polygon(list(zip(z["polygon"][0::2], z["polygon"][1::2]))).buffer(0)
            for z in m.get("zones", []) if z["kind"] == "lava"]
    bars = [LineString([g["a"], g["b"]]).buffer(GATE_THICK / 2 + 2) for g in m.get("gates", [])]
    lv = unary_union(lava) if lava else None
    return unary_union([rock] + lava + bars), lv


def add_extra_crates(m, idx):
    """Sprinkle a special-weapon crate and a mystery "?" crate onto flat rock the map already has.
    Geometry is untouched (so map versions stay put); spots must pass check_map's crate rules and
    are picked as far as possible from pads and other crates, so they spread through the cave."""
    from shapely.prepared import prep
    W, H = m["size"]
    rock, lava = placement_rock(m)
    prock = prep(rock)
    free = box(0, 0, W, H).difference(rock)
    comps = polys(free.buffer(-CLEARANCE))
    x0, y0 = m["pads"][0]["pos"]
    main = min(range(len(comps)), key=lambda i: comps[i].distance(Point(x0, y0 - 30)))
    pmain = prep(comps[main].buffer(LIFT))
    cands = []
    for x in range(100, W - 100, 10):
        cut = free.intersection(LineString([(x, 0), (x, H)]))
        for seg in (cut.geoms if hasattr(cut, "geoms") else [cut]):
            if seg.is_empty or seg.geom_type != "LineString":
                continue
            yb = max(seg.coords[0][1], seg.coords[-1][1])
            if yb >= H - 1:
                continue
            for y in (math.floor(yb), math.floor(yb) - 1, math.floor(yb) - 2):
                if (all(prock.contains(Point(x + dx, y + 4)) for dx in (-25, 0, 25))
                        and rock.intersection(box(x - 15, y - 60, x + 15, y - 2)).area <= 20
                        and pmain.contains(Point(x, y - 30))
                        and (lava is None or lava.distance(Point(x, y - 15)) >= CLEARANCE + 10)):
                    cands.append((x, y))
                    break
    taken = [(p["pos"], p.get("width", 110) / 2 + 110) for p in m["pads"]]
    taken += [(c["pos"], 220) for c in m.get("crates", [])]
    if m.get("pod"):
        taken.append((m["pod"]["pos"], 80))
    crates = list(m.get("crates", []))
    for kind, respawn in ((WEAPON_KINDS[idx % len(WEAPON_KINDS)], 25), ("mystery", 15)):
        best, score = None, 0.0
        for x, y in cands:
            gap = min(math.hypot(x - q[0], y - q[1]) - r for q, r in taken)
            if gap > score:
                best, score = (x, y), gap
        if best is None:   # a tight map (the-shaft): its last free floor went to the cargo pod
            print(f"  note: {m['id']}: no free floor left for a {kind} crate, skipped")
            continue
        crates.append({"pos": [best[0], best[1]], "kind": kind, "respawn": respawn})
        taken.append((best, 220))
    m["crates"] = crates
    return m


SPECS = [
    {
        "id": "twin-caverns", "version": 4, "name": "Twin Caverns", "style": "luminara", "seed": 7, "players": [2, 4],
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
        "crates": [crate(1260, 1492, "shield"), crate(1100, 382, "parachute")],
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
        "id": "the-shaft", "version": 4, "name": "The Shaft", "style": "umbra", "seed": 21, "players": [2, 4],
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
        "extra_tunnels": [   # v3: side shafts so the mine has loops, not just dead-end branches
            {"path": [(420, 1560), (480, 2000), (380, 2650)], "width": 170},
            {"path": [(1500, 720), (1650, 900), (1650, 1400), (1520, 2250)], "width": 170},
        ],
        "chambers": [(900, 3000, 320, 160), (900, 260, 260, 140)],
        "islands": [(900, 1250, 70), (900, 2650, 80)],
        "crates": [crate(1050, 390, "parachute"), crate(900, 1900, "shield", perch=55)],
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
        "id": "crossroads", "version": 4, "name": "Crossroads", "style": "steel-abyss", "seed": 99, "players": [3, 4],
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
        "crates": [crate(1300, 364, "shield"), crate(1900, 307, "missiles")],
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
        "id": "low-g-arena", "version": 4, "name": "Low-G Arena", "style": "voxel-storm", "seed": 3, "players": [2, 4],
        "description": "A wide moon cavern. Floaty flight, long ballistic arcs.",
        "size": [2800, 1500],
        "physics": {"gravity": 60, "linear_damp": 0.04},
        "tunnels": [
            {"path": [(300, 1200), (800, 700), (1400, 500), (2000, 700), (2500, 1200)], "width": 420, "wobble": 60},
        ],
        "chambers": [(1400, 800, 900, 450)],
        "islands": [(900, 800, 110), (1900, 800, 110), (1400, 1050, 70), (1400, 500, 60)],
        "crates": [crate(1400, 1005, "shield"), crate(600, 1191, "missiles")],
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
        "id": "paper-folds", "version": 3, "name": "Paper Folds", "style": "papercraft", "seed": 42, "players": [2, 4],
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
        "crates": [crate(1250, 566, "parachute"), crate(1750, 1440, "shield")],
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
        "id": "reactor", "destructible": False, "version": 3, "name": "Reactor", "style": "steel-abyss", "seed": 11, "players": [2, 4],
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
        "crates": [crate(850, 1360, "shield"), crate(1950, 1360, "missiles")],
        "turrets": [turret(1400, 1105, 90, range=600)],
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
        "id": "worm-burrow", "version": 3, "name": "Wiggly Worm Burrow", "style": "papercraft", "seed": 101,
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
        "crates": [crate(1700, 1290, "shield"), crate(1250, 514, "parachute")],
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
        "id": "crystal-racetrack", "version": 3, "name": "Crystal Racetrack", "style": "luminara", "seed": 102,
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
        "crates": [crate(350, 1274, "shield"), crate(2850, 1334, "shield")],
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
        "id": "beanstalk-tower", "version": 3, "name": "Beanstalk Tower", "style": "steel-abyss", "seed": 103,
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
        "crates": [crate(950, 700, "parachute", perch=50), crate(950, 2000, "shield", perch=50)],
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
        "id": "shadow-maze", "version": 3, "name": "Shadow Twins Maze", "style": "umbra", "seed": 104,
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
        "crates": [crate(800, 1810, "shield"), crate(2200, 520, "shield")],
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
        "id": "moon-park", "version": 3, "name": "Bouncy Moon Park", "style": "voxel-storm", "seed": 105,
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
        "crates": [crate(520, 828, "shield"), crate(2680, 818, "missiles")],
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
        "id": "zigzag-slide", "version": 3, "name": "Zig-Zag Slide", "style": "papercraft", "seed": 106,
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
        "crates": [crate(1100, 3095, "shield"), crate(800, 520, "parachute")],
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
        "id": "star-hourglass", "version": 3, "name": "Starry Hourglass", "style": "luminara", "seed": 107,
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
        "crates": [crate(300, 1591, "shield"), crate(2300, 1600, "shield")],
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
        "id": "spider-hub", "version": 3, "name": "Spider Hub", "style": "steel-abyss", "seed": 108,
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
        "crates": [crate(1400, 1700, "shield"), crate(1600, 520, "parachute")],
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
        "id": "cheese-cave", "version": 3, "name": "Cheese Cave", "style": "voxel-storm", "seed": 109,
        "players": [2, 4],
        "description": "A cave full of holes and floating rocks to dodge round and hide behind.",
        "size": [3200, 2200],
        "physics": {"gravity": 120, "linear_damp": 0.1},
        "tunnels": [],
        "chambers": [(800, 600, 700, 500), (2400, 600, 700, 500), (800, 1600, 700, 500), (2400, 1600, 700, 500),
                     (1600, 1100, 800, 600)],
        "islands": [(1150, 430, 115), (1600, 680, 170), (2050, 430, 115),
                    (1350, 1720, 95), (1850, 1720, 95), (330, 1250, 100), (2870, 1250, 100)],
        "crates": [crate(2050, 373, "shield"), crate(1150, 353, "parachute")],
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
        "id": "keyhole-duel", "destructible": False, "version": 3, "name": "Keyhole Showdown", "style": "umbra", "seed": 110,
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
        "crates": [crate(1200, 965, "shield")],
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



def rect(x0, y0, x1, y1):
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]


def circle(x, y, r, n=20):
    return [(x + r * math.cos(2 * math.pi * i / n), y + r * math.sin(2 * math.pi * i / n)) for i in range(n)]


def spiral(cx, cy, r0, dr, t1, step=0.12):
    """Spiral centre-line winding inwards: radius r0 - dr*t, angle t (clockwise on screen)."""
    pts, t = [], 0.0
    while t <= t1:
        r = r0 - dr * t
        pts.append((cx + r * math.cos(t), cy + r * math.sin(t)))
        t += step
    return pts


def mirror(pts, W):
    return [(W - x, y) for x, y in pts]


# The hill in King of the Hill, with a low tunnel bored through its foot.
_HILL = Polygon([(760, 1900), (1385, 880), (1615, 880), (2240, 1900)]).difference(
    LineString([(820, 1790), (1500, 1755), (2180, 1790)]).buffer(88))

_SNAIL = spiral(1400, 1400, 1180, 60, 16.0)

# Levels 17-32: one clear idea ("sting") per level, stated in its description.
SPECS += [
    {
        "id": "king-hill", "version": 2, "name": "King of the Hill", "style": "steel-abyss", "seed": 201,
        "players": [2, 4],
        "description": "The only missile depot is on top of the hill. Grab the shield and hold the peak!",
        "size": [3000, 2000],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(250, 1720), (1500, 1740), (2750, 1720)], "width": 320, "wobble": 20},
        ],
        "chambers": [(1500, 1080, 1380, 820)],
        "rocks": [_HILL, rect(60, 1150, 480, 1250), rect(2520, 1150, 2940, 1250)],
        "crates": [crate(1500, 560, "shield", perch=45), crate(440, 1150, "parachute"),
                   crate(2560, 1150, "parachute")],
        "pads": [
            {"pos": [350, 1880], "width": 120, "home": 0},
            {"pos": [2650, 1880], "width": 120, "home": 1},
            {"pos": [280, 1150], "width": 110, "home": 2, "plinth": 60},
            {"pos": [2720, 1150], "width": 110, "home": 3, "plinth": 60},
            {"pos": [1500, 880], "width": 120, "kind": "missiles", "stock": 3, "plinth": 60},
            {"pos": [1500, 1843], "width": 110, "kind": "fuel", "plinth": 60},
            {"pos": [1010, 1460], "width": 100, "kind": "ammo"},
            {"pos": [1990, 1460], "width": 100, "kind": "ammo"},
        ],
    },
    {
        "id": "chimney-race", "version": 2, "name": "Chimney Race", "style": "luminara", "seed": 202,
        "players": [2, 4],
        "description": "Everyone starts at the bottom. Race up the twin chimneys to the shield and missiles at the top!",
        "size": [2000, 3400],
        "physics": {"gravity": 160, "linear_damp": 0.1},
        "tunnels": [
            {"path": [(600, 3100), (600, 450)], "width": 210, "wobble": 20},
            {"path": [(1400, 3100), (1400, 450)], "width": 210, "wobble": 20},
            {"path": [(600, 2300), (1400, 2300)], "width": 160, "wobble": 15},
            {"path": [(600, 1500), (1400, 1500)], "width": 160, "wobble": 15},
            {"path": [(600, 1900), (300, 1900)], "width": 160, "wobble": 15},
            {"path": [(1400, 1100), (1700, 1100)], "width": 160, "wobble": 15},
        ],
        "chambers": [(1000, 380, 540, 210), (1000, 3070, 780, 230), (290, 1910, 170, 130), (1710, 1110, 170, 130)],
        "crates": [crate(790, 560, "shield"), crate(1210, 560, "parachute"), crate(1000, 1580, "missiles")],
        "zones": [{"kind": "wind", "rect": (1270, 700, 1530, 2950), "flow": (0, -110)}],   # updraft: the fast lane
        "pads": [
            {"pos": [420, 3270], "width": 110, "home": 0},
            {"pos": [1580, 3270], "width": 110, "home": 1},
            {"pos": [720, 3270], "width": 110, "home": 2},
            {"pos": [1280, 3270], "width": 110, "home": 3},
            {"pos": [1000, 3270], "width": 110, "kind": "ammo"},
            {"pos": [290, 2030], "width": 110, "kind": "fuel", "plinth": 80},
            {"pos": [1710, 1230], "width": 110, "kind": "fuel", "plinth": 80},
            {"pos": [1000, 585], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "sky-plunge", "version": 2, "name": "Parachute Plunge", "style": "luminara", "seed": 203,
        "players": [2, 4],
        "description": "Grab a parachute and jump into the giant pit. Heavy gravity makes the climb back a real fight!",
        "size": [2400, 3400],
        "physics": {"gravity": 190, "linear_damp": 0.08},
        "tunnels": [
            {"path": [(200, 500), (1200, 520), (2200, 500)], "width": 260, "wobble": 25},
            {"path": [(1200, 520), (1200, 1000)], "width": 420, "wobble": 10},
            {"path": [(190, 560), (150, 1500), (250, 2400), (560, 3060)], "width": 170, "wobble": 30},
            {"path": [(2210, 560), (2250, 1500), (2150, 2400), (1840, 3060)], "width": 170, "wobble": 30},
            {"path": [(560, 3060), (1840, 3060)], "width": 260, "wobble": 15},
        ],
        "chambers": [(1200, 1950, 650, 1150)],
        "crates": [crate(880, 640, "parachute"), crate(1520, 640, "parachute"), crate(1200, 3190, "shield")],
        "pads": [
            {"pos": [380, 630], "width": 110, "home": 0, "plinth": 120},
            {"pos": [2020, 630], "width": 110, "home": 1, "plinth": 120},
            {"pos": [700, 3190], "width": 110, "home": 2},
            {"pos": [1700, 3190], "width": 110, "home": 3},
            {"pos": [960, 3190], "width": 110, "kind": "fuel"},
            {"pos": [1440, 3190], "width": 110, "kind": "missiles", "stock": 3},
            {"pos": [880, 1750], "width": 100, "kind": "ammo", "perch": 80},
            {"pos": [1520, 2350], "width": 100, "kind": "ammo", "perch": 80},
        ],
    },
    {
        "id": "treasure-vault", "destructible": False, "version": 2, "name": "Treasure Vault", "style": "steel-abyss", "seed": 204,
        "players": [2, 4],
        "description": "All the goodies are locked in the vault behind one skinny door. Get in, grab them, get out!",
        "size": [3000, 2200],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "rough": 14,
        "tunnels": [
            {"path": [(350, 420), (1500, 400), (2650, 420)], "width": 240, "wobble": 25},
            {"path": [(350, 1830), (1500, 1850), (2650, 1830)], "width": 260, "wobble": 25},
            {"path": [(350, 420), (350, 1830)], "width": 230, "wobble": 30},
            {"path": [(2650, 420), (2650, 1830)], "width": 230, "wobble": 30},
        ],
        "rooms": [(1425, 480, 1575, 820)],
        "chambers": [(1500, 1130, 560, 350)],
        "crates": [crate(1180, 1410, "shield"), crate(1820, 1410, "missiles"),
                   crate(1240, 1060, "ammo", perch=40), crate(1760, 1060, "missiles", perch=40)],
        "turrets": [turret(948, 1150, 0, range=650), turret(2052, 1150, 180, range=650)],
        "pads": [
            {"pos": [470, 1960], "width": 120, "home": 0},
            {"pos": [2530, 1960], "width": 120, "home": 1},
            {"pos": [560, 540], "width": 110, "home": 2},
            {"pos": [2440, 540], "width": 110, "home": 3},
            {"pos": [1000, 1975], "width": 110, "kind": "fuel"},
            {"pos": [2000, 1975], "width": 110, "kind": "ammo"},
            {"pos": [1500, 1475], "width": 120, "kind": "missiles", "stock": 4},
        ],
    },
    {
        "id": "figure-eight", "version": 2, "name": "Figure-Eight Rally", "style": "voxel-storm", "seed": 205,
        "players": [2, 4],
        "description": "Two racing loops cross in the middle, and the only fuel is right at the crazy crossing!",
        "size": [3200, 1900],
        "physics": {"gravity": 120, "linear_damp": 0.06},
        "tunnels": [
            {"path": loop_path(950, 950, 650, 600, 32), "width": 230, "wobble": 15},
            {"path": loop_path(2250, 950, 650, 600, 32), "width": 230, "wobble": 15},
        ],
        "chambers": [(1600, 950, 260, 230)],
        "crates": [crate(1300, 1570, "shield"), crate(1900, 1570, "shield")],
        "pads": [
            {"pos": [950, 1665], "width": 120, "home": 0},
            {"pos": [2250, 1665], "width": 120, "home": 1},
            {"pos": [950, 465], "width": 110, "home": 2, "plinth": 120},
            {"pos": [2250, 465], "width": 110, "home": 3, "plinth": 120},
            {"pos": [1600, 1175], "width": 120, "kind": "fuel", "plinth": 60},
            {"pos": [560, 1525], "width": 110, "kind": "ammo"},
            {"pos": [2640, 1525], "width": 110, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "sky-islands", "version": 2, "name": "Floating Islands", "style": "luminara", "seed": 206,
        "players": [2, 4],
        "description": "Every pad is its own floating island. Hop from island to island over the deep drop!",
        "size": [3200, 2200],
        "physics": {"gravity": 100, "linear_damp": 0.08},
        "tunnels": [],
        "chambers": [(1600, 1100, 1520, 1020)],
        "crates": [crate(1600, 1010, "shield", perch=50), crate(1100, 520, "parachute", perch=45),
                   crate(2100, 520, "parachute", perch=45)],
        "pads": [
            {"pos": [560, 1600], "width": 120, "home": 0, "perch": 110},
            {"pos": [2640, 1600], "width": 120, "home": 1, "perch": 110},
            {"pos": [700, 800], "width": 110, "home": 2, "perch": 100},
            {"pos": [2500, 800], "width": 110, "home": 3, "perch": 100},
            {"pos": [1600, 1520], "width": 120, "kind": "fuel", "perch": 130},
            {"pos": [1100, 1200], "width": 100, "kind": "ammo", "perch": 90},
            {"pos": [2100, 1200], "width": 100, "kind": "ammo", "perch": 90},
            {"pos": [1600, 640], "width": 110, "kind": "missiles", "stock": 3, "perch": 100},
        ],
    },
    {
        "id": "fuel-desert", "version": 2, "name": "Thirsty Desert", "style": "papercraft", "seed": 207,
        "players": [2, 4],
        "description": "A long, long desert with one oasis in the middle: the only fuel stop, and the missiles too.",
        "size": [3400, 1600],
        "physics": {"gravity": 165, "linear_damp": 0.1},
        "tunnels": [
            {"path": [(300, 300), (1100, 260), (1700, 300), (2300, 260), (3100, 300)], "width": 160, "wobble": 20},
            {"path": [(300, 300), (300, 800)], "width": 180, "wobble": 15},
            {"path": [(3100, 300), (3100, 800)], "width": 180, "wobble": 15},
            {"path": [(1700, 300), (1700, 620)], "width": 160, "wobble": 10},
        ],
        "chambers": [(1700, 860, 1600, 420), (1700, 1240, 320, 190)],
        "rocks": [[(620, 1400), (840, 1060), (960, 1060), (1180, 1400)],
                  [(2220, 1400), (2440, 1060), (2560, 1060), (2780, 1400)]],
        "crates": [crate(900, 1060, "shield"), crate(2500, 1060, "shield"), crate(1700, 380, "ammo")],
        "zones": [{"kind": "wind", "rect": (480, 820, 1420, 1300), "flow": (70, 0)},
                  {"kind": "wind", "rect": (1980, 820, 2920, 1300), "flow": (-70, 0)}],
        "pads": [
            {"pos": [330, 1080], "width": 110, "home": 0},
            {"pos": [3070, 1080], "width": 110, "home": 1},
            {"pos": [520, 1170], "width": 110, "home": 2},
            {"pos": [2880, 1170], "width": 110, "home": 3},
            {"pos": [1590, 1420], "width": 110, "kind": "fuel"},
            {"pos": [1810, 1420], "width": 110, "kind": "missiles", "stock": 3},
            {"pos": [1100, 350], "width": 110, "kind": "ammo", "plinth": 100},
            {"pos": [2300, 350], "width": 110, "kind": "ammo", "plinth": 100},
        ],
    },
    {
        "id": "pinball-palace", "version": 2, "name": "Pinball Palace", "style": "voxel-storm", "seed": 208,
        "players": [2, 4],
        "description": "Weave through a field of round bumpers on slippery air. The prizes sit on top of the bumpers!",
        "size": [2800, 2200],
        "physics": {"gravity": 120, "linear_damp": 0.02},
        "tunnels": [],
        "chambers": [(1400, 1100, 1330, 1030)],
        "rock_rough": 6,
        "rocks": [circle(x, y, 70) for y, xs in ((650, (800, 1100, 1700, 2000)),
                                                  (950, (650, 950, 1250, 1550, 1850, 2150)),
                                                  (1250, (800, 1100, 1400, 1700, 2000)),
                                                  (1550, (950, 1250, 1550, 1850)))
                  for x in xs],
        "crates": [crate(1100, 580, "shield"), crate(1700, 580, "shield"), crate(1400, 1180, "missiles"),
                   crate(950, 1480, "ammo"), crate(1850, 1480, "parachute")],
        "pads": [
            {"pos": [380, 1800], "width": 120, "home": 0},
            {"pos": [2420, 1800], "width": 120, "home": 1},
            {"pos": [300, 700], "width": 110, "home": 2, "plinth": 60},
            {"pos": [2500, 700], "width": 110, "home": 3, "plinth": 60},
            {"pos": [1400, 2090], "width": 120, "kind": "fuel"},
            {"pos": [760, 1975], "width": 110, "kind": "ammo"},
            {"pos": [2040, 1975], "width": 110, "kind": "ammo"},
            {"pos": [1400, 400], "width": 100, "kind": "missiles", "stock": 3, "perch": 70},
        ],
    },
    {
        "id": "heavy-mine", "version": 2, "name": "Heavy Metal Mine", "style": "steel-abyss", "seed": 209,
        "players": [2, 4],
        "description": "Super heavy gravity! Hop floor to floor, fuel up often, and grab a parachute for the big drop.",
        "size": [2600, 2600],
        "physics": {"gravity": 250, "linear_damp": 0.18},
        "tunnels": [
            {"path": [(300, 450), (2300, 450)], "width": 210, "wobble": 20},
            {"path": [(300, 1050), (2300, 1050)], "width": 210, "wobble": 20},
            {"path": [(300, 1650), (2300, 1650)], "width": 210, "wobble": 20},
            {"path": [(300, 2250), (2300, 2250)], "width": 210, "wobble": 20},
            {"path": [(380, 450), (380, 1050)], "width": 170, "wobble": 15},
            {"path": [(2220, 1050), (2220, 1650)], "width": 170, "wobble": 15},
            {"path": [(380, 1650), (380, 2250)], "width": 170, "wobble": 15},
            {"path": [(2220, 450), (2220, 1050)], "width": 170, "wobble": 15},
            {"path": [(1300, 450), (1300, 2250)], "width": 175, "wobble": 15},
        ],
        "chambers": [],
        "crates": [crate(1050, 555, "parachute"), crate(1550, 555, "parachute"), crate(1560, 1755, "shield")],
        "pits": [(1450, 1100, 1650, 1225), (980, 1700, 1160, 1825)],
        "zones": [{"kind": "lava", "rect": (1440, 1172, 1660, 1240)},
                  {"kind": "lava", "rect": (970, 1772, 1170, 1840)}],
        "pads": [
            {"pos": [800, 2355], "width": 110, "home": 0},
            {"pos": [1800, 2355], "width": 110, "home": 1},
            {"pos": [760, 555], "width": 110, "home": 2},
            {"pos": [1840, 555], "width": 110, "home": 3},
            {"pos": [1800, 1155], "width": 110, "kind": "fuel"},
            {"pos": [800, 1755], "width": 110, "kind": "fuel"},
            {"pos": [800, 1155], "width": 110, "kind": "ammo"},
            {"pos": [1840, 1755], "width": 110, "kind": "ammo"},
            {"pos": [1300, 2355], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "space-station", "version": 2, "name": "Space Station Zero", "style": "voxel-storm", "seed": 210,
        "players": [2, 4],
        "description": "Almost no gravity! Drift through the boxy rooms and corridors of a quiet space station.",
        "size": [3000, 2400],
        "physics": {"gravity": 35, "linear_damp": 0.02},
        "rough": 6,
        "tunnels": [],
        "rooms": [
            (1150, 950, 1850, 1450),                                  # hub
            (300, 300, 800, 650), (2200, 300, 2700, 650),             # top pods
            (300, 1750, 800, 2100), (2200, 1750, 2700, 2100),         # bottom pods
            (1300, 250, 1700, 550), (1300, 1850, 1700, 2150),         # top / bottom modules
            (800, 390, 1300, 550), (1700, 390, 2200, 550),            # top corridors
            (800, 1900, 1300, 2060), (1700, 1900, 2200, 2060),        # bottom corridors
            (320, 650, 480, 1750), (2520, 650, 2680, 1750),           # side corridors
            (1330, 550, 1470, 950), (1330, 1450, 1470, 1850),         # hub links
            (480, 1120, 1150, 1280), (1850, 1120, 2520, 1280),        # hub spokes
        ],
        "crates": [crate(1500, 1200, "shield", perch=50), crate(900, 1280, "missiles"), crate(2100, 1280, "ammo")],
        "pads": [
            {"pos": [650, 2100], "width": 110, "home": 0},
            {"pos": [2350, 2100], "width": 110, "home": 1},
            {"pos": [650, 650], "width": 110, "home": 2},
            {"pos": [2350, 650], "width": 110, "home": 3},
            {"pos": [1280, 1450], "width": 110, "kind": "fuel"},
            {"pos": [1720, 1450], "width": 110, "kind": "fuel"},
            {"pos": [1600, 550], "width": 100, "kind": "missiles", "stock": 3},
            {"pos": [1580, 2150], "width": 110, "kind": "ammo"},
        ],
    },
    {
        "id": "snail-shell", "version": 2, "name": "Snail Shell", "style": "umbra", "seed": 211,
        "players": [2, 4],
        "description": "Spiral all the way into the snail's middle for the missiles, or find the two secret shortcuts.",
        "size": [2800, 2800],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": _SNAIL, "width": 200, "wobble": 12},
            {"path": [(400, 1400), (800, 1400)], "width": 160, "wobble": 8},      # shortcut arm 1 -> 2
            {"path": [(2215, 1400), (1810, 1400)], "width": 160, "wobble": 8},    # shortcut arm 2 -> 3
        ],
        "chambers": [(1400, 1400, 260, 210)],
        "crates": [crate(1540, 1570, "shield"), crate(600, 1480, "ammo")],
        "pads": [
            {"pos": [1250, 2585], "width": 110, "home": 0, "plinth": 60},
            {"pos": [1550, 2585], "width": 110, "home": 1, "plinth": 60},
            {"pos": [1250, 600], "width": 110, "home": 2, "plinth": 60},
            {"pos": [1550, 600], "width": 110, "home": 3, "plinth": 60},
            {"pos": [1400, 2210], "width": 110, "kind": "fuel", "plinth": 60},
            {"pos": [1400, 980], "width": 110, "kind": "ammo", "plinth": 60},
            {"pos": [1330, 1600], "width": 110, "kind": "missiles", "stock": 3, "plinth": 60},
        ],
    },
    {
        "id": "castle-clash", "version": 2, "name": "Castle Clash", "style": "papercraft", "seed": 212,
        "players": [2, 4],
        "description": "Two castles face each other across a valley. Guard your castle and raid theirs!",
        "size": [3400, 2000],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "rough": 12,
        "tunnels": [
            {"path": [(150, 330), (1700, 300), (3250, 330)], "width": 300, "wobble": 15},
        ],
        "chambers": [(1700, 1150, 620, 750)],
        "rooms": [
            (220, 1350, 880, 1620), (250, 700, 650, 1050), (480, 1050, 640, 1350),
            (860, 1450, 1180, 1620), (640, 820, 1130, 960), (480, 460, 620, 700),
            (3400 - 880, 1350, 3400 - 220, 1620), (3400 - 650, 700, 3400 - 250, 1050), (3400 - 640, 1050, 3400 - 480, 1350),
            (3400 - 1180, 1450, 3400 - 860, 1620), (3400 - 1130, 820, 3400 - 640, 960), (3400 - 620, 460, 3400 - 480, 700),
        ],
        "crates": [crate(1000, 480, "parachute"), crate(2400, 480, "parachute"), crate(1700, 1100, "shield", perch=55)],
        "gates": [{"a": (1120, 1425), "b": (1120, 1645), "switch": (1260, 1400), "open_time": 8},
                  {"a": (2280, 1425), "b": (2280, 1645), "switch": (2140, 1400), "open_time": 8}],
        "pads": [
            {"pos": [380, 1620], "width": 110, "home": 0},
            {"pos": [3020, 1620], "width": 110, "home": 1},
            {"pos": [360, 1050], "width": 110, "home": 2, "plinth": 120},
            {"pos": [3040, 1050], "width": 110, "home": 3, "plinth": 120},
            {"pos": [740, 1620], "width": 110, "kind": "fuel"},
            {"pos": [2660, 1620], "width": 110, "kind": "fuel"},
            {"pos": [800, 480], "width": 110, "kind": "ammo", "plinth": 120},
            {"pos": [2600, 480], "width": 110, "kind": "ammo", "plinth": 120},
            {"pos": [1700, 1890], "width": 130, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "slalom", "version": 2, "name": "Stalactite Slalom", "style": "papercraft", "seed": 213,
        "players": [2, 4],
        "description": "Weave up-down-up between rock spikes down the twistiest race lane in the caves.",
        "size": [3600, 1600],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(250, 850), (3350, 850)], "width": 660, "wobble": 15},
            {"path": [(250, 260), (3350, 260)], "width": 200, "wobble": 20},
            {"path": [(250, 1400), (3350, 1400)], "width": 200, "wobble": 20},
            {"path": [(300, 260), (300, 1400)], "width": 260, "wobble": 15},
            {"path": [(3300, 260), (3300, 1400)], "width": 260, "wobble": 15},
        ],
        "rock_rough": 7,
        "rocks": [([(x - 65, 1260), (x - 45, 750), (x + 45, 750), (x + 65, 1260)] if i % 2 == 0 else
                   [(x - 65, 450), (x + 65, 450), (x + 45, 950), (x - 45, 950)])
                  for i, x in enumerate(range(700, 2901, 275))],
        "crates": [crate(700, 750, "shield", ledge=60), crate(2900, 750, "shield", ledge=60),
                   crate(1200, 345, "missiles")],
        "pads": [
            {"pos": [470, 1180], "width": 110, "home": 0, "plinth": 80},
            {"pos": [3130, 1180], "width": 110, "home": 1, "plinth": 80},
            {"pos": [560, 345], "width": 110, "home": 2, "plinth": 80},
            {"pos": [3040, 345], "width": 110, "home": 3, "plinth": 80},
            {"pos": [1800, 1485], "width": 110, "kind": "fuel", "plinth": 50},
            {"pos": [2400, 345], "width": 110, "kind": "fuel", "plinth": 80},
            {"pos": [1250, 750], "width": 90, "kind": "ammo", "plinth": 40},
            {"pos": [2350, 750], "width": 90, "kind": "ammo", "plinth": 40},
            {"pos": [1800, 750], "width": 90, "kind": "missiles", "stock": 3, "plinth": 40},
        ],
    },
    {
        "id": "back-door", "version": 2, "name": "Sneaky Back Door", "style": "umbra", "seed": 214,
        "players": [2, 4],
        "description": "A secret tunnel runs under the big hall from base to base, with a treasure stash on the way.",
        "size": [3000, 2000],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(780, 950), (1050, 900)], "width": 200, "wobble": 15},
            {"path": [(1950, 900), (2220, 950)], "width": 200, "wobble": 15},
            {"path": [(520, 640), (900, 420), (1500, 360), (2100, 420), (2480, 640)], "width": 170, "wobble": 20},
            {"path": [(250, 1150), (200, 1500), (600, 1720), (1500, 1760), (2400, 1720), (2800, 1500), (2750, 1150)],
             "width": 150, "wobble": 20},
        ],
        "chambers": [(520, 900, 330, 300), (2480, 900, 330, 300), (1500, 850, 520, 420), (1500, 1740, 230, 140)],
        "crates": [crate(1420, 1875, "shield"), crate(1580, 1875, "missiles")],
        "pads": [
            {"pos": [430, 1185], "width": 110, "home": 0},
            {"pos": [2570, 1185], "width": 110, "home": 1},
            {"pos": [690, 1160], "width": 110, "home": 2},
            {"pos": [2310, 1160], "width": 110, "home": 3},
            {"pos": [1290, 1255], "width": 110, "kind": "fuel"},
            {"pos": [1710, 1255], "width": 110, "kind": "ammo"},
            {"pos": [1500, 800], "width": 110, "kind": "missiles", "stock": 3, "perch": 80},
        ],
    },
    {
        "id": "sniper-alley", "version": 2, "name": "Sniper Alley", "style": "steel-abyss", "seed": 215,
        "players": [2, 4],
        "description": "One dead-straight alley for long-range shots, and a winding cave below for sneaking round.",
        "size": [3600, 1700],
        "physics": {"gravity": 130, "linear_damp": 0.1},
        "rough": 10,
        "tunnels": [
            {"path": [(300, 650), (3300, 650)], "width": 220, "wobble": 0},
            {"path": [(150, 850), (200, 1300), (600, 1450), (1100, 1450), (1800, 1300), (2500, 1450),
                      (3000, 1450), (3400, 1300), (3450, 850)], "width": 190, "wobble": 25},
            {"path": [(1800, 760), (1800, 1300)], "width": 150, "wobble": 10},
        ],
        "chambers": [(330, 700, 260, 250), (3270, 700, 260, 250),
                     (1000, 500, 110, 100), (1800, 500, 110, 100), (2600, 500, 110, 100),
                     (1400, 820, 120, 110), (2200, 820, 120, 110)],
        "crates": [crate(1400, 915, "shield"), crate(2200, 915, "shield"), crate(1450, 1540, "missiles")],
        "pads": [
            {"pos": [300, 945], "width": 110, "home": 0},
            {"pos": [3300, 945], "width": 110, "home": 1},
            {"pos": [800, 1540], "width": 110, "home": 2},
            {"pos": [2800, 1540], "width": 110, "home": 3},
            {"pos": [470, 900], "width": 100, "kind": "ammo"},
            {"pos": [3130, 900], "width": 100, "kind": "ammo"},
            {"pos": [1150, 1540], "width": 110, "kind": "fuel"},
            {"pos": [2450, 1540], "width": 110, "kind": "fuel"},
            {"pos": [2050, 1500], "width": 110, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "treasure-hunt", "version": 2, "name": "Treasure Hunt", "style": "umbra", "seed": 216,
        "players": [2, 4],
        "description": "The missile depot holds just one. The rest are hidden in treasure crates in secret nooks!",
        "size": [3200, 2400],
        "physics": {"gravity": 140, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(400, 450), (2800, 450)], "width": 220, "wobble": 25},
            {"path": [(400, 1950), (2800, 1950)], "width": 230, "wobble": 25},
            {"path": [(400, 450), (400, 1950)], "width": 210, "wobble": 25},
            {"path": [(2800, 450), (2800, 1950)], "width": 210, "wobble": 25},
            {"path": [(400, 1200), (2800, 1200)], "width": 200, "wobble": 25},
            {"path": [(1600, 450), (1600, 1950)], "width": 190, "wobble": 25},
            {"path": [(400, 850), (800, 820)], "width": 180, "wobble": 10},     # nooks
            {"path": [(2800, 850), (2400, 820)], "width": 180, "wobble": 10},
            {"path": [(1600, 1620), (1200, 1650)], "width": 180, "wobble": 10},
            {"path": [(2800, 1600), (2400, 1580)], "width": 180, "wobble": 10},
        ],
        "chambers": [(850, 820, 150, 110), (2350, 820, 150, 110), (1150, 1650, 150, 110), (2350, 1580, 150, 110),
                     (1600, 1200, 260, 170)],
        "crates": [crate(850, 915, "missiles"), crate(2350, 915, "missiles"), crate(1150, 1745, "missiles"),
                   crate(2350, 1675, "missiles"), crate(1420, 1330, "shield")],
        "pads": [
            {"pos": [650, 2065], "width": 110, "home": 0},
            {"pos": [2550, 2065], "width": 110, "home": 1},
            {"pos": [650, 560], "width": 110, "home": 2},
            {"pos": [2550, 560], "width": 110, "home": 3},
            {"pos": [1100, 2065], "width": 110, "kind": "fuel"},
            {"pos": [2100, 560], "width": 110, "kind": "fuel"},
            {"pos": [1100, 1300], "width": 110, "kind": "ammo", "plinth": 120},
            {"pos": [2100, 1300], "width": 110, "kind": "ammo", "plinth": 120},
            {"pos": [1250, 560], "width": 110, "kind": "missiles", "stock": 1},
        ],
    },
]


# ------------------------------------------------------------------ game-mode data (race loop, cargo pod)
# Every map gets an ordered checkpoint loop for Race and a pod spot for Cargo, derived from the same
# open-space graph check_map() uses: free space eroded by the ship clearance. Its holes are the
# cave's loops (a ring of air around rock). We race around the loop with the longest perimeter, on
# the ring we get by eroding further until that loop would close: it runs through the middle of the
# narrowest gap and hugs the inner wall elsewhere, like a racing line.
POD_R = 18          # pod radius (px); "pod.pos" is where it rests, bottom centre like crates
POD_AWAY = 300      # pods sit at least this far from every home pad (the farthest good spot is picked)


def _rock_free(m):
    W, H = m["size"]
    rock, _ = placement_rock(m)
    return rock, box(0, 0, W, H).difference(rock)


def _main_comp(m, free):
    comps = polys(free.buffer(-CLEARANCE))
    seeds = [Point(p["pos"][0], p["pos"][1] - 30) for p in m["pads"]]
    return max(comps, key=lambda c: sum(c.distance(s) <= LIFT for s in seeds)) if comps else Polygon()


def race_checkpoints(m, rock, free, main):
    if main.is_empty or not main.interiors:
        return []
    ring = max(main.interiors, key=lambda r: r.length)
    probe = Polygon(ring).representative_point()
    for rr in range(CLEARANCE + 10, 260, 10):
        found = None
        for c in polys(free.buffer(-rr)):
            if not c.within(main.buffer(1)):
                continue
            for x in c.interiors:
                if Polygon(x).contains(probe):
                    found = x
        if found is None:
            break
        ring = found
    line = LineString(ring.coords)
    if not ring.is_ccw:            # one direction everywhere (counter-clockwise in map coords)
        line = LineString(list(ring.coords)[::-1])
    n = max(4, min(10, round(line.length / 650)))
    pts = [line.interpolate(line.length * i / n) for i in range(n)]
    # start next to pilot 1's home so the first leg is short
    home = next((p for p in m["pads"] if p.get("home", -1) == 0), m["pads"][0])
    hp = Point(home["pos"][0], home["pos"][1] - 30)
    k = min(range(n), key=lambda i: pts[i].distance(hp))
    pts = pts[k:] + pts[:k]
    edge = rock.boundary
    return [{"pos": [round(p.x), round(p.y)], "radius": int(max(60, min(130, edge.distance(p) - 8)))} for p in pts]


def pod_spot(m, rock, free, main):
    from shapely.prepared import prep
    W, H = m["size"]
    pr = prep(rock)
    lava = placement_rock(m)[1]
    homes = [Point(p["pos"]) for p in m["pads"] if p.get("home", -1) >= 0] or [Point(p["pos"]) for p in m["pads"]]
    taken = [(p["pos"][0], p["pos"][1], p.get("width", 110) / 2 + 50) for p in m["pads"]]
    taken += [(c["pos"][0], c["pos"][1], 70) for c in m.get("crates", [])]
    best, best_s = None, -1
    seen = set()
    for x in range(90, W - 90, 50):
        for y0 in range(90, H - 90, 120):
            if main.distance(Point(x, y0)) > 1:
                continue
            hit = LineString([(x, y0), (x, H)]).intersection(rock)
            if hit.is_empty:
                continue
            fy = min(c[1] for g in (hit.geoms if hasattr(hit, "geoms") else [hit]) for c in g.coords)
            if (x, round(fy)) in seen:
                continue
            seen.add((x, round(fy)))
            if not all(pr.contains(Point(x + dx, fy + 4)) for dx in (-22, 0, 22)):
                continue
            if rock.intersection(box(x - 26, fy - 70, x + 26, fy - 2)).area > 10:
                continue
            if main.distance(Point(x, fy - 30)) > LIFT:
                continue
            if any(abs(x - tx) < tw and abs(fy - ty) < 60 for tx, ty, tw in taken):
                continue
            if lava is not None and lava.distance(Point(x, fy - 15)) < CLEARANCE + 10:
                continue
            s = min(h.distance(Point(x, fy)) for h in homes)
            if s > best_s:
                best, best_s = [x, round(fy)], s
    return {"pos": best} if best and best_s >= POD_AWAY else None


def add_mode_data(m):
    """Fill in checkpoints / pod / modes unless the spec gave them."""
    rock, free = _rock_free(m)
    main = _main_comp(m, free)
    if "checkpoints" not in m:
        cps = race_checkpoints(m, rock, free, main)
        if cps:
            m["checkpoints"] = cps
    if "pod" not in m:
        pod = pod_spot(m, rock, free, main)
        if not pod:   # no free floor far from the homes: park it on the neutral pad farthest from them
            homes = [p["pos"] for p in m["pads"] if p.get("home", -1) >= 0]
            far = [p for p in m["pads"] if p.get("home", -1) < 0]
            if far and homes:
                p = max(far, key=lambda p: min(math.dist(p["pos"], h) for h in homes))
                pod = {"pos": list(p["pos"])}
        if pod:
            m["pod"] = pod
    m["modes"] = ["dogfight", "teams"] + (["race"] if m.get("checkpoints") else []) + (["cargo"] if m.get("pod") else [])
    return m


def check_modes(m, rock, reach):
    """Race checkpoints must sit in the open space a ship can reach; the pod on rock, reachable, away from homes."""
    problems = []
    cps = m.get("checkpoints", [])
    if "race" in m.get("modes", []) and len(cps) < 3:
        problems.append("race: fewer than 3 checkpoints")
    for k, c in enumerate(cps):
        x, y = c["pos"]
        if reach.distance(Point(x, y)) > 2:
            problems.append(f"checkpoint {k} {c['pos']}: not in open space a ship can reach")
    pod = m.get("pod")
    if pod:
        x, y = pod["pos"]
        if not rock.contains(Point(x, y + 4)):
            problems.append(f"pod {pod['pos']}: no rock under it")
        if rock.intersection(box(x - POD_R, y - 2 * POD_R - 2, x + POD_R, y - 2)).area > 10:
            problems.append(f"pod {pod['pos']}: buried in rock")
        if reach.distance(Point(x, y - 30)) > LIFT:
            problems.append(f"pod {pod['pos']}: not reachable")
    elif "cargo" in m.get("modes", []):
        problems.append("cargo: no pod")
    return problems

# Levels 33-36: the environment (scripts/hazards.gd): water with currents, wind, lava, turrets, gates.
SPECS += [
    {
        "id": "flooded-grotto", "version": 1, "name": "Flooded Grotto", "style": "luminara", "seed": 301,
        "players": [2, 4],
        "description": "Half the cave is flooded: dive in to sneak around, but the current pushes you along.",
        "size": [3000, 2300],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(350, 420), (1500, 400), (2650, 420)], "width": 240, "wobble": 25},
            {"path": [(350, 1850), (1500, 1870), (2650, 1850)], "width": 260, "wobble": 25},
            {"path": [(350, 420), (350, 1850)], "width": 220, "wobble": 25},
            {"path": [(2650, 420), (2650, 1850)], "width": 220, "wobble": 25},
            {"path": [(1500, 420), (1500, 950)], "width": 180, "wobble": 15},
        ],
        "chambers": [(1500, 1300, 650, 400)],
        "zones": [{"kind": "water", "rect": (60, 1450, 2940, 2240), "flow": (110, 0)}],
        "crates": [crate(1500, 1150, "missiles", perch=50), crate(700, 1985, "shield"), crate(2300, 1985, "parachute")],
        "pads": [
            {"pos": [550, 540], "width": 110, "home": 0},
            {"pos": [2450, 540], "width": 110, "home": 1},
            {"pos": [850, 535], "width": 110, "home": 2},
            {"pos": [2150, 535], "width": 110, "home": 3},
            {"pos": [1150, 530], "width": 110, "kind": "ammo"},
            {"pos": [1850, 530], "width": 110, "kind": "fuel"},
            {"pos": [1000, 1990], "width": 110, "kind": "ammo"},
            {"pos": [1500, 2000], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "wind-tunnel", "version": 1, "name": "Wind Tunnel", "style": "voxel-storm", "seed": 302,
        "players": [2, 4],
        "description": "Giant fans blow through the long tunnels: ride the wind one way, fight it the other.",
        "size": [3400, 2100],
        "physics": {"gravity": 150, "linear_damp": 0.1},
        "tunnels": [
            {"path": [(300, 600), (1700, 580), (3100, 600)], "width": 260, "wobble": 20},
            {"path": [(300, 1500), (1700, 1520), (3100, 1500)], "width": 260, "wobble": 20},
            {"path": [(300, 600), (300, 1500)], "width": 240, "wobble": 20},
            {"path": [(3100, 600), (3100, 1500)], "width": 240, "wobble": 20},
            {"path": [(1700, 600), (1700, 1500)], "width": 200, "wobble": 15},
        ],
        "zones": [{"kind": "wind", "rect": (480, 420, 2920, 760), "flow": (150, 0)},
                  {"kind": "wind", "rect": (480, 1340, 2920, 1680), "flow": (-150, 0)},
                  {"kind": "wind", "rect": (1580, 760, 1820, 1340), "flow": (0, -110)}],
        "crates": [crate(950, 1630, "shield"), crate(2450, 730, "missiles"), crate(2900, 1630, "parachute")],
        "pads": [
            {"pos": [700, 725], "width": 110, "home": 0},
            {"pos": [2700, 1630], "width": 110, "home": 1},
            {"pos": [700, 1630], "width": 110, "home": 2},
            {"pos": [2700, 730], "width": 110, "home": 3},
            {"pos": [1200, 720], "width": 110, "kind": "fuel"},
            {"pos": [2200, 1630], "width": 110, "kind": "fuel"},
            {"pos": [2200, 730], "width": 110, "kind": "ammo"},
            {"pos": [1200, 1640], "width": 110, "kind": "ammo"},
            {"pos": [1700, 1640], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "lava-lake", "version": 1, "name": "Lava Lake", "style": "umbra", "seed": 303,
        "players": [2, 4],
        "description": "A glowing lava lake fills the middle: hop across on the rocks, and never touch the lava!",
        "size": [3200, 2000],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [],
        "rooms": [(150, 330, 3050, 1880)],
        "islands": [(1600, 720, 170)],
        "rocks": [[(60, 1360), (640, 1360), (760, 1950), (60, 1950)],
                  [(3140, 1360), (2560, 1360), (2440, 1950), (3140, 1950)],
                  floor_pillar(1050, 1310, 230, 1950), floor_pillar(1600, 1265, 250, 1950),
                  floor_pillar(2150, 1310, 230, 1950)],
        "zones": [{"kind": "lava", "rect": (60, 1460, 3140, 1940)}],
        "crates": [crate(1330, 1050, "shield", perch=45), crate(1870, 1050, "parachute", perch=45)],
        "pads": [
            {"pos": [260, 1360], "width": 110, "home": 0},
            {"pos": [2940, 1360], "width": 110, "home": 1},
            {"pos": [500, 1360], "width": 110, "home": 2},
            {"pos": [2700, 1360], "width": 110, "home": 3},
            {"pos": [1050, 1290], "width": 110, "kind": "ammo"},
            {"pos": [2150, 1290], "width": 110, "kind": "fuel"},
            {"pos": [1600, 1245], "width": 120, "kind": "missiles", "stock": 3},
        ],
    },
    {
        "id": "turret-fortress", "version": 1, "name": "Turret Fortress", "style": "steel-abyss", "seed": 304,
        "players": [2, 4],
        "description": "A fortress of guard turrets: shoot the switch to open the gate and grab the missiles inside.",
        "size": [3200, 2250],
        "physics": {"gravity": 150, "linear_damp": 0.12},
        "tunnels": [
            {"path": [(350, 400), (1600, 390), (2850, 400)], "width": 240, "wobble": 20},
            {"path": [(350, 1850), (1600, 1860), (2850, 1850)], "width": 260, "wobble": 20},
            {"path": [(350, 400), (350, 1850)], "width": 220, "wobble": 25},
            {"path": [(2850, 400), (2850, 1850)], "width": 220, "wobble": 25},
            {"path": [(1600, 400), (1600, 900)], "width": 170, "wobble": 10},
            {"path": [(1600, 1400), (1600, 1850)], "width": 170, "wobble": 10},
        ],
        "chambers": [(1600, 1150, 450, 300)],
        "turrets": [turret(1330, 282, 90, range=550), turret(1870, 282, 90, range=550),
                    turret(1162, 1150, 0, range=600), turret(2038, 1150, 180, range=600)],
        "gates": [{"a": (1480, 700), "b": (1720, 700), "switch": (1600, 330), "open_time": 7},
                  {"a": (1480, 1620), "b": (1720, 1620), "switch": (1600, 1010), "open_time": 7}],
        "crates": [crate(1900, 1395, "missiles"), crate(900, 1980, "shield")],
        "pads": [
            {"pos": [650, 1980], "width": 110, "home": 0},
            {"pos": [2550, 1980], "width": 110, "home": 1},
            {"pos": [1150, 1985], "width": 110, "home": 2},
            {"pos": [2050, 1985], "width": 110, "home": 3},
            {"pos": [650, 520], "width": 110, "kind": "fuel"},
            {"pos": [2550, 520], "width": 110, "kind": "ammo"},
            {"pos": [1600, 1990], "width": 120, "kind": "ammo"},
            {"pos": [1300, 1400], "width": 120, "kind": "missiles", "stock": 4},
        ],
    },
]

def check_environment(m, rock, problems):
    """Zones, turrets and gates (scripts/hazards.gd), checked honestly:
    - lava is solid for reachability: no pad, crate or loop may need a swim through lava;
    - water and wind are passable, but their push must stay below what a ship can fight;
    - a gate is solid until its switch target can be shot from reachable air (within SHOT_RANGE px,
      with a clear line); opening one gate can make the next switch reachable, so iterate;
    - a turret needs rock behind it and air in front.
    Returns (rock as the ship must treat it, report suffix)."""
    zones = m.get("zones", [])
    lava = [Polygon(list(zip(z["polygon"][0::2], z["polygon"][1::2]))).buffer(0) for z in zones if z["kind"] == "lava"]
    for k, z in enumerate(zones):
        fx, fy = z.get("flow", [0, 0])
        if math.hypot(fx, fy) > FLOW_MAX:
            problems.append(f"zone {k} ({z['kind']}): flow {math.hypot(fx, fy):.0f} > {FLOW_MAX} px/s^2")
    if lava:
        lv = unary_union(lava)
        for k, p in enumerate(m["pads"]):
            if lv.distance(Point(p["pos"][0], p["pos"][1] - 30)) < CLEARANCE:
                problems.append(f"pad {k} {p['pos']}: spawns in or next to lava")
        for k, c in enumerate(m.get("crates", [])):
            if lv.distance(Point(c["pos"][0], c["pos"][1] - 15)) < CLEARANCE:
                problems.append(f"crate {k} {c['pos']}: in or next to lava")
        rock = unary_union([rock, lv])
    for k, t in enumerate(m.get("turrets", [])):
        if not rock.contains(Point(*_along(t, -22))):
            problems.append(f"turret {k} {t['pos']}: no rock behind it")
        if rock.intersects(Point(*_along(t, 30)).buffer(12)):
            problems.append(f"turret {k} {t['pos']}: no air in front of it")
    gates = m.get("gates", [])
    bars = [LineString([g["a"], g["b"]]).buffer(GATE_THICK / 2 + 2) for g in gates]
    closed = set(range(len(gates)))
    W, H = m["size"]
    # ships start on home pads; any other pad may be the prize behind a gate
    seeds = [(p["pos"][0], p["pos"][1] - 30) for p in m["pads"] if p.get("home", -1) >= 0]
    for k, g in enumerate(gates):
        for e in ("a", "b"):
            if not rock.buffer(4).contains(Point(*g[e])):
                problems.append(f"gate {k}: end {e} {g[e]} is not in rock, the gate leaks")
    while closed:
        solid = unary_union([rock] + [bars[i] for i in closed])
        reach, _ = reachable(box(0, 0, W, H).difference(solid), seeds)
        opened = []
        for i in closed:
            sw = Point(*gates[i]["switch"])
            if reach.is_empty or reach.distance(sw) > SHOT_RANGE:
                continue
            from shapely.ops import nearest_points
            near = nearest_points(reach, sw)[0]
            shot = LineString([near, sw])
            if shot.length < 1 or not solid.intersects(shot.difference(sw.buffer(14))):
                opened.append(i)
        if not opened:
            break
        closed -= set(opened)
    for i in sorted(closed):
        problems.append(f"gate {i}: its switch {gates[i]['switch']} can't be shot from reachable air")
    if closed:
        rock = unary_union([rock] + [bars[i] for i in closed])
    n = (len(zones), len(m.get("turrets", [])), len(gates))
    return rock, (f" env={n[0]}z/{n[1]}t/{n[2]}g" if any(n) else "")


def check_map(m):
    """Traversability check on the map as the game sees it (its solids).

    Free space = map rectangle minus solids, eroded by CLEARANCE. Every pad's spawn point
    (pos + (0, -30)) must reach ONE connected component of it within LIFT px (the floor is
    right under it, so the point itself sits inside the eroded band), and the point just
    below each pad must be rock. Crates must sit on a rock ledge with air above and be
    reachable the same way. Air the ship can't sweep into (reachable space grown back by
    the clearance) must be negligible, no air bubble may be sealed off from the cave, and
    the cave must have at least one loop (no dead-end-only levels).
    Returns (ok, report_line, problems)."""
    W, H = m["size"]
    rock = unary_union([Polygon(list(zip(s[0::2], s[1::2]))).buffer(0) for s in m["solids"]])
    problems = []
    rock, env_line = check_environment(m, rock, problems)
    free = box(0, 0, W, H).difference(rock)

    def comps_of(r):
        return polys(free.buffer(-r))

    def comp_near(comps, x, y, lift=LIFT):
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
        x, y = p["pos"]
        ci, d = comp_near(comps, x, y)
        hit.append(ci)
        if ci is None:
            problems.append(f"pad {k} {p['pos']}: no clearance within {LIFT}px of spawn (nearest {d:.0f}px)")
        if not rock.contains(Point(x, y + 4)):
            problems.append(f"pad {k} {p['pos']}: no rock under the pad")
    used = {c for c in hit if c is not None}
    if len(used) > 1:
        groups = {c: [k for k, h in enumerate(hit) if h == c] for c in used}
        problems.append(f"pads split across {len(used)} regions: {sorted(groups.values())}")
    main = max(used, key=lambda c: hit.count(c)) if used else None

    for k, c in enumerate(m.get("crates", [])):
        x, y = c["pos"]
        if c.get("kind") not in CRATE_KINDS:
            problems.append(f"crate {k}: unknown kind {c.get('kind')!r}")
        ci, d = comp_near(comps, x, y)
        if ci is None or ci != main:
            problems.append(f"crate {k} {c['pos']}: not reachable from the pads (nearest clearance {d:.0f}px)")
        if not all(rock.contains(Point(x + dx, y + 4)) for dx in (-25, 0, 25)):
            problems.append(f"crate {k} {c['pos']}: no 50px rock ledge under it")
        if rock.intersection(box(x - 15, y - 60, x + 15, y - 2)).area > 20:
            problems.append(f"crate {k} {c['pos']}: rock in the 60px of air above it")

    reach = comps[main] if main is not None else Polygon()
    # air no ship can get into: free space minus what the ship's clearance disc can sweep
    left = free.difference(reach.buffer(CLEARANCE + 6, quad_segs=16))
    holes = [g for g in polys(left) if g.area > POCKET_MAX]
    for g in sorted(holes, key=lambda g: -g.area)[:5]:
        c = g.representative_point()
        problems.append(f"unreachable air {g.area:.0f}px^2 near ({c.x:.0f}, {c.y:.0f})")
    if len(holes) > 5:
        problems.append(f"... and {len(holes) - 5} more unreachable air pieces")
    sealed = [g for g in polys(free) if not reach.is_empty and not g.intersects(reach) and g.area > 30]
    for g in sealed:
        c = g.representative_point()
        problems.append(f"air bubble sealed in rock ({g.area:.0f}px^2) near ({c.x:.0f}, {c.y:.0f})")
    loops = len(reach.interiors) if reach.geom_type == "Polygon" else 0
    if loops < 1:
        problems.append("no loop: every route is a dead end")
    problems += check_modes(m, rock, reach)

    comfy = comps_of(COMFORT)
    ch = {comp_near(comfy, *p["pos"], LIFT + COMFORT - CLEARANCE)[0] for p in m["pads"]}
    comfort = "yes" if len(ch) == 1 and None not in ch else "no"
    ok = not problems
    line = (f"{m['id']:<20} {'OK  ' if ok else 'FAIL'} pads={len(m['pads'])} crates={len(m.get('crates', []))} "
            f"loops={loops} cps={len(m.get('checkpoints', []))} pod={'yes' if m.get('pod') else 'no'} lost_air={left.area:.0f}px^2 connected@{COMFORT}px={comfort}{env_line}")
    return ok, line, problems


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    index = {"format": "cavern-index/1", "maps": []}
    for i, s in enumerate(SPECS):
        m = add_extra_crates(add_mode_data(build(s)), i)   # pod picks its floor first; crates avoid it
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
