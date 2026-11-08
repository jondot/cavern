class_name CaveDoc
extends RefCounted
## The level being made in the editor (editor.gd), independent of any UI so tests can drive it.
##
## Prior art / why it works like this:
##  - Worms Armageddon's map editor (worms2d.info/Map_Editor_Guide) paints terrain into a bitmap with
##    a round brush that adds (one button) or removes (the other) land, cycling brush sizes. We do the
##    same: the rock is an engine `BitMap`, one bit per CELL px, so digging and filling are trivially
##    robust (no polygon booleans that slowly degrade), undo is a cheap `BitMap.duplicate()`.
##  - tools/gen_maps.py carves caves out of a solid rectangle and splits the rock into hole-free
##    polygons tile by tile, cutting through any hole with a line (`no_holes`). On save we do the same
##    with the engine: `BitMap.opaque_to_polygons` (marching squares + Ramer-Douglas-Peucker) outlines
##    rock and air, nesting is found with `Geometry2D.is_point_in_polygon`, and each rock outline is cut
##    into 512 px tiles with `Geometry2D.intersect_polygons`, minus its holes with `clip_polygons`; a
##    piece that would get a hole (clip returns a clockwise ring) is split down the hole's middle first.
##  - The flyability check is gen_maps.py's `check_map` on the grid: rock grown by the ship clearance
##    (`BitMap.grow_mask`) gives where a ship's centre fits, a flood fill from each pad finds what it can
##    reach, reach grown back by the clearance shows air nobody can sweep into, and the Euler number of
##    the reachable area (Gray's bit-quads) counts loops.
##  - Placeables are rows of one data table (THINGS), like Mario Maker's / LittleBigPlanet's palettes,
##    so new map objects (checkpoints, turrets, ...) are a few lines each.

const CELL := 8.0           # px per bit
const BORDER := 48.0        # px of rock round the edge that can't be dug (leaving the map kills)
const CLEARANCE := 40.0     # ship clearance radius, px (gen_maps.py CLEARANCE)
const LIFT := 25.0          # a pad's spawn point may sit this far from free space (gen_maps.py LIFT)
const POCKET_MAX := 400.0   # px^2 of unreachable air before we mention it (gen_maps.py POCKET_MAX)
const TILE := 512.0         # solids are cut into tiles this big (gen_maps.py tile)
const SIMPLIFY := 1.2       # outline simplification, in cells
const FORMAT := "cavern-map/1"
const AUTHOR := "cavern-editor"
const HZ := preload("res://scripts/hazards.gd")   # gate / switch / turret sizes

## Everything a kid can drop into a level. One row per kind of object:
##   id / label   tool id and its friendly name (glyph = its tool-button symbol); list = the map JSON array it is saved in
##   kinds        what the tool cycles through; names = friendly name per kind; icon = icons/<icon>.svg per kind
##   width        default footprint width, px (or the `width` prop); ledge = [extra width, depth] of rock put
##                under it; room = [extra width, height] of air cleared above it (so it can't be buried)
##   props        extra JSON keys: {key, label, values, names, kinds (only for these kinds), off (written
##                when the kind doesn't use it)}
##   infer        optional: derive the kind of an entry loaded from a map that has none
## To add a new map object, append a row here (and teach App.validate_map / level.gd about it).
static func things() -> Array:
	return [  # i18n: labels and names are shown in the editor (auto-translated by its buttons)
		{"id": "pad", "label": "Pad", "list": "pads", "glyph": "▬",
			"kinds": ["home", "fuel", "ammo", "missiles"],
			"names": {"home": "Home", "fuel": "Fuel & fix", "ammo": "Bullets", "missiles": "Missiles"},
			"icon": {"home": "home", "fuel": "fuel", "ammo": "ammo", "missiles": "missiles"},
			"width": 110.0, "ledge": [24.0, 40.0], "room": [100.0, 150.0],
			"props": [
				{"key": "home", "label": "Pilot", "values": [0, 1, 2, 3], "names": ["1", "2", "3", "4"], "kinds": ["home"], "off": -1},
				{"key": "width", "label": "Size", "values": [90.0, 110.0, 140.0], "names": ["Small", "Medium", "Big"]},
				{"key": "stock", "label": "Missiles", "values": [1, 2, 3, 4, 6], "names": ["1", "2", "3", "4", "6"], "kinds": ["missiles"]},
			],
			"defaults": {"home": 0, "width": 110.0, "stock": 3},
			"infer": func(e: Dictionary) -> String: return "home" if int(e.get("home", -1)) >= 0 else "fuel"},
		{"id": "crate", "label": "Crate", "list": "crates", "glyph": "▣",
			"kinds": App.CRATE_KINDS,
			"names": {"parachute": "Parachute", "shield": "Shield", "ammo": "Bullets", "missiles": "Missile",
				"mines": "Mines", "spread": "Spread shot", "laser": "Laser", "bomb": "Bouncy bomb", "mystery": "Mystery ?"},
			"icon": {"parachute": "parachute", "shield": "shield", "ammo": "ammo", "missiles": "missiles",
				"mines": "mines", "spread": "spread", "laser": "laser", "bomb": "bomb", "mystery": "mystery"},
			"width": 30.0, "ledge": [40.0, 50.0], "room": [50.0, 80.0],
			"props": [
				{"key": "respawn", "label": "Comes back", "values": [10.0, 20.0, 40.0], "names": ["10 s", "20 s", "40 s"]},
			],
			"defaults": {"respawn": 20.0},
			"infer": func(_e: Dictionary) -> String: return "shield"},
		# ---- game modes and the environment (scripts/modes.gd, scripts/hazards.gd). `place` says how a
		# thing sits in the cave: floor (default: seated on a ledge), air (a race ring), wall (a turret on
		# the nearest wall, facing out), area (a dragged rectangle), link (a gate bar dragged wall to wall,
		# plus its switch). `single`: the map holds one of it (an object, not an array).
		{"id": "pod", "label": "Cargo pod", "list": "pod", "single": true, "glyph": "◉",
			"kinds": ["pod"], "names": {"pod": "Pod"}, "icon": {"pod": "mode_cargo"},
			"width": 36.0, "ledge": [40.0, 50.0], "room": [50.0, 80.0], "props": [], "defaults": {},
			"infer": func(_e: Dictionary) -> String: return "pod"},
		{"id": "checkpoint", "label": "Race ring", "list": "checkpoints", "place": "air", "glyph": "◎",
			"kinds": ["ring"], "names": {"ring": "Ring"}, "icon": {"ring": "ring"},
			"props": [{"key": "radius", "label": "Size", "values": [60.0, 90.0, 130.0], "names": ["Small", "Medium", "Big"]}],
			"defaults": {"radius": 90.0},
			"infer": func(_e: Dictionary) -> String: return "ring"},
		{"id": "zone", "label": "Area", "list": "zones", "place": "area", "glyph": "≈",
			"kinds": ["water", "wind", "lava"], "names": {"water": "Water", "wind": "Wind", "lava": "Lava"}, "icon": {},
			"props": [
				{"key": "dir", "label": "It pushes", "values": ["none", "left", "up", "right", "down"], "names": ["No", "◀", "▲", "▶", "▼"], "kinds": ["water", "wind"]},
				{"key": "strength", "label": "How hard", "values": [60.0, 120.0, 200.0], "names": ["Gently", "Hard", "Wild"], "kinds": ["water", "wind"]},
			],
			"defaults": {"dir": "right", "strength": 120.0},
			"infer": func(_e: Dictionary) -> String: return "water"},
		{"id": "turret", "label": "Turret", "list": "turrets", "place": "wall", "glyph": "▲",
			"kinds": ["turret"], "names": {"turret": "Turret"}, "icon": {},
			"props": [{"key": "range", "label": "Sees", "values": [450.0, 650.0, 900.0], "names": ["Near", "Medium", "Far"]}],
			"defaults": {"range": 650.0, "angle": -90.0},
			"infer": func(_e: Dictionary) -> String: return "turret"},
		{"id": "gate", "label": "Gate", "list": "gates", "place": "link", "glyph": "⊟",
			"kinds": ["gate"], "names": {"gate": "Gate + switch"}, "icon": {},
			"props": [{"key": "open_time", "label": "Stays open", "values": [4.0, 7.0, 12.0], "names": ["4 s", "7 s", "12 s"]}],
			"defaults": {"open_time": 7.0},
			"infer": func(_e: Dictionary) -> String: return "gate"},
	]


static func place_of(thing_id: String) -> String:
	return str(thing(thing_id).get("place", "floor"))


static func thing(id: String) -> Dictionary:
	for t in things():
		if t["id"] == id:
			return t
	return {}


static func prop_applies(pr: Dictionary, kind: String) -> bool:
	return not pr.has("kinds") or kind in pr["kinds"]


var size := Vector2(2800, 1800)
var gw := 0
var gh := 0
var rock: BitMap                       # true = rock
var items: Array[Dictionary] = []      # {thing, kind, pos: Vector2, <prop keys>}
var meta := {"id": "", "name": App.tr("My cave"), "description": "", "style": "", "gravity": 150.0, "linear_damp": 0.12, "version": 0,
	"destructible": true, "unbreakable": []}   # destructible = the Breakable toggle


# ------------------------------------------------------------------ making

static func empty_box(sz: Vector2, wall := 110.0) -> CaveDoc:
	## a rock frame with one big room inside and a home pad for pilots 1 and 2 on its floor
	var d := CaveDoc.new()
	d._alloc(sz)
	d.set_rect(Rect2(Vector2(wall, wall), sz - Vector2(wall, wall) * 2.0), false)
	d.add_item("pad", "home", Vector2(wall + 220.0, sz.y - wall - 40.0))
	d.add_item("pad", "home", Vector2(sz.x - wall - 220.0, sz.y - wall - 40.0))
	return d


static func solid(sz: Vector2) -> CaveDoc:
	## all rock: dig everything yourself
	var d := CaveDoc.new()
	d._alloc(sz)
	return d


static func from_map(m: Dictionary) -> CaveDoc:
	## a copy of an existing level: its rock rasterised into the grid, its pads and crates re-seated
	var d := CaveDoc.new()
	d._alloc(Vector2(float(m["size"][0]), float(m["size"][1])))
	d.rock.set_bit_rect(Rect2i(0, 0, d.gw, d.gh), false)
	for s in m.get("solids", []):
		var pts := PackedVector2Array()
		for k in range(0, s.size() - 1, 2):
			pts.append(Vector2(float(s[k]), float(s[k + 1])))
		d._raster(pts)
	d._seal_border()
	var ph: Dictionary = m.get("physics", {})
	d.meta["gravity"] = float(ph.get("gravity", 150.0))
	d.meta["linear_damp"] = float(ph.get("linear_damp", 0.12))
	d.meta["style"] = str(m.get("style", ""))
	d.meta["name"] = str(m.get("name", "Cave"))
	d.meta["description"] = str(m.get("description", ""))
	d.meta["destructible"] = bool(m.get("destructible", true))
	d.meta["unbreakable"] = (m.get("unbreakable", []) as Array).duplicate(true)   # kept as it is
	for t in things():
		var list: Variant = m.get(t["list"], [])
		if t.get("single", false):
			list = [list] if list is Dictionary else []
		if not list is Array:
			continue
		for e in list:
			if not e is Dictionary:
				continue
			var kind := str(e.get("kind", t["infer"].call(e)))
			if not kind in t["kinds"]:
				continue
			if place_of(t["id"]) == "floor":
				if not e.has("pos"):
					continue
				var it := d.add_item(t["id"], kind, _v(e["pos"]))   # pads, crates, pod: re-seated
				for pr in t["props"]:
					if e.has(pr["key"]) and prop_applies(pr, kind):
						it[pr["key"]] = e[pr["key"]]
			else:
				d._import(t, kind, e)
	return d


func _import(t: Dictionary, kind: String, e: Dictionary) -> void:
	## a ring / area / turret / gate from a map, kept exactly where it is (not re-seated, so the
	## rock round it doesn't change); keys the editor doesn't know (hp, damp...) ride along in `extra`
	var it := {"thing": t["id"], "kind": kind}
	for k in t["defaults"]:
		it[k] = t["defaults"][k]
	var known := ["kind", "pos", "polygon", "flow", "a", "b", "switch"]
	for pr in t["props"]:
		known.append(pr["key"])
		if e.has(pr["key"]):
			it[pr["key"]] = e[pr["key"]]
	match place_of(t["id"]):
		"area":
			var poly := PackedVector2Array()
			var p: Array = e.get("polygon", [])
			for k in range(0, p.size() - 1, 2):
				poly.append(Vector2(float(p[k]), float(p[k + 1])))
			if poly.size() < 3:
				return
			it["poly"] = poly
			it["pos"] = _bbox(poly).get_center()
			var f := _v(e.get("flow", [0, 0]))
			if f.length() < 1.0:
				it["dir"] = "none"
			elif absf(f.x) >= absf(f.y):
				it["dir"] = "right" if f.x > 0.0 else "left"
			else:
				it["dir"] = "down" if f.y > 0.0 else "up"
			it["strength"] = round(f.length()) if f.length() >= 1.0 else it["strength"]
			it["flow"] = f                                   # exact flow, until dir / strength change
			it["flow_key"] = [it["dir"], it["strength"]]
		"link":
			if not (e.has("a") and e.has("b") and e.has("switch")):
				return
			it["a"] = _v(e["a"])
			it["b"] = _v(e["b"])
			it["switch"] = _v(e["switch"])
			it["pos"] = (it["a"] + it["b"]) / 2.0
		_:
			if not e.has("pos"):
				return
			it["pos"] = _v(e["pos"])
	known.append("angle")
	if e.has("angle"):
		it["angle"] = float(e["angle"])
	var extra := {}
	for k in e:
		if not k in known:
			extra[k] = e[k]
	if not extra.is_empty():
		it["extra"] = extra
	items.append(it)


static func _v(a: Variant) -> Vector2:
	return Vector2(float(a[0]), float(a[1])) if a is Array and a.size() >= 2 else Vector2.ZERO


const FLOW_DIRS := {"none": Vector2.ZERO, "left": Vector2.LEFT, "up": Vector2.UP, "right": Vector2.RIGHT, "down": Vector2.DOWN}

static func zone_flow(it: Dictionary) -> Vector2:
	## water / wind push (px/s^2) from the friendly direction + strength pills
	if it["kind"] == "lava":
		return Vector2.ZERO
	if it.has("flow") and it.get("flow_key", []) == [it.get("dir"), it.get("strength")]:
		return it["flow"]
	return FLOW_DIRS.get(str(it.get("dir", "none")), Vector2.ZERO) * float(it.get("strength", 120.0))


func _alloc(sz: Vector2) -> void:
	gw = int(ceil(sz.x / CELL))
	gh = int(ceil(sz.y / CELL))
	size = Vector2(gw, gh) * CELL
	rock = BitMap.new()
	rock.create(Vector2i(gw, gh))
	rock.set_bit_rect(Rect2i(0, 0, gw, gh), true)


func copy() -> CaveDoc:
	var d := CaveDoc.new()
	d.size = size; d.gw = gw; d.gh = gh
	d.rock = rock.duplicate()
	d.items = items.duplicate(true)
	d.meta = meta.duplicate()
	return d


func snapshot() -> Dictionary:
	return {"rock": rock.duplicate(), "items": items.duplicate(true), "meta": meta.duplicate()}


func restore(s: Dictionary) -> void:
	rock = s["rock"].duplicate()
	items = s["items"].duplicate(true)
	meta = s["meta"].duplicate()


# ------------------------------------------------------------------ painting

func _border_cells() -> int:
	return int(BORDER / CELL)


func _clip(r: Rect2i, is_rock: bool) -> Rect2i:
	## air never reaches into the border band
	var b := 0 if is_rock else _border_cells()
	return r.intersection(Rect2i(b, b, gw - 2 * b, gh - 2 * b))


func set_rect(r: Rect2, is_rock: bool) -> void:
	var c := Rect2i(int(floor(r.position.x / CELL)), int(floor(r.position.y / CELL)),
		int(ceil(r.end.x / CELL)) - int(floor(r.position.x / CELL)), int(ceil(r.end.y / CELL)) - int(floor(r.position.y / CELL)))
	c = _clip(c, is_rock)
	if c.has_area():
		rock.set_bit_rect(c, is_rock)


func stamp(center: Vector2, radius: float, is_rock: bool) -> void:
	## a round brush dab: dig (is_rock = false) or fill
	var cc := center / CELL
	var rc := maxf(radius / CELL, 0.75)
	var lim := _clip(Rect2i(0, 0, gw, gh), is_rock)
	for j in range(int(floor(cc.y - rc)), int(ceil(cc.y + rc)) + 1):
		var dy := (j + 0.5) - cc.y
		if absf(dy) > rc or j < lim.position.y or j >= lim.end.y:
			continue
		var half := sqrt(rc * rc - dy * dy)
		var i0 := maxi(int(ceil(cc.x - half - 0.5)), lim.position.x)
		var i1 := mini(int(floor(cc.x + half - 0.5)), lim.end.x - 1)
		if i1 >= i0:
			rock.set_bit_rect(Rect2i(i0, j, i1 - i0 + 1, 1), is_rock)


func stroke(a: Vector2, b: Vector2, radius: float, is_rock: bool) -> void:
	var n := maxi(1, int(ceil(a.distance_to(b) / maxf(radius * 0.35, CELL))))
	for k in n + 1:
		stamp(a.lerp(b, float(k) / n), radius, is_rock)


func is_rock(p: Vector2) -> bool:
	var i := int(p.x / CELL)
	var j := int(p.y / CELL)
	if i < 0 or j < 0 or i >= gw or j >= gh:
		return true
	return rock.get_bit(i, j)


func _seal_border() -> void:
	var b := _border_cells()
	for r in [Rect2i(0, 0, gw, b), Rect2i(0, gh - b, gw, b), Rect2i(0, 0, b, gh), Rect2i(gw - b, 0, b, gh)]:
		rock.set_bit_rect(r, true)


func _raster(pts: PackedVector2Array, bm: BitMap = null) -> void:
	## even-odd scanline fill of one polygon, sampled at cell centres
	if pts.size() < 3:
		return
	var lo := INF
	var hi := -INF
	for p in pts:
		lo = minf(lo, p.y); hi = maxf(hi, p.y)
	for j in range(maxi(0, int(floor(lo / CELL))), mini(gh, int(ceil(hi / CELL)) + 1)):
		var yc := (j + 0.5) * CELL
		var xs: Array[float] = []
		for k in pts.size():
			var a := pts[k]
			var b := pts[(k + 1) % pts.size()]
			if (a.y <= yc) != (b.y <= yc):
				xs.append(a.x + (yc - a.y) / (b.y - a.y) * (b.x - a.x))
		xs.sort()
		for k in range(0, xs.size() - 1, 2):
			var i0 := maxi(0, int(ceil(xs[k] / CELL - 0.5)))
			var i1 := mini(gw, int(ceil(xs[k + 1] / CELL - 0.5)))
			if i1 > i0:
				(bm if bm else rock).set_bit_rect(Rect2i(i0, j, i1 - i0, 1), true)


# ------------------------------------------------------------------ pads, crates & co

func add_item(thing_id: String, kind: String, pos: Vector2, do_seat := true) -> Dictionary:
	## a new thing at pos with its defaults; gates get two ends either side of pos and a switch above,
	## areas a 320 x 200 box round pos (the editor then drags them into shape)
	var t := thing(thing_id)
	var it := {"thing": thing_id, "kind": kind, "pos": pos}
	for k in t.get("defaults", {}):
		it[k] = t["defaults"][k]
	if kind == "home" and thing_id == "pad":
		it["home"] = free_home_slot()
	if t.get("single", false):           # one pod per level: a new one replaces the old
		items = items.filter(func(o): return o["thing"] != thing_id)
	match place_of(thing_id):
		"area":
			it["poly"] = _rect_poly(Rect2(pos - Vector2(160, 100), Vector2(320, 200)))
		"link":
			it["a"] = pos - Vector2(100, 0)
			it["b"] = pos + Vector2(100, 0)
			it["switch"] = pos + Vector2(0, -160)
	items.append(it)
	if do_seat:
		seat(it)
	return it


func add_zone(kind: String, r: Rect2) -> Dictionary:
	var it := add_item("zone", kind, r.get_center(), false)
	it["poly"] = _rect_poly(r.abs())
	seat(it)
	return it


func add_gate(a: Vector2, b: Vector2, sw: Vector2) -> Dictionary:
	var it := add_item("gate", "gate", (a + b) / 2.0, false)
	it["a"] = a
	it["b"] = b
	it["switch"] = sw
	seat(it)
	return it


func free_home_slot() -> int:
	var used := []
	for it in items:
		if it["thing"] == "pad" and it["kind"] == "home":
			used.append(int(it["home"]))
	for s in 4:
		if not s in used:
			return s
	return 0


func item_width(it: Dictionary) -> float:
	return float(it.get("width", thing(it["thing"]).get("width", 60.0)))


func surface(p: Vector2) -> float:
	## y of the ground under p: inside rock it climbs to the top (if that's close), in air it falls to rock
	var i := clampi(int(p.x / CELL), 0, gw - 1)
	var j := clampi(int(p.y / CELL), 0, gh - 1)
	var top := _border_cells() + 2
	if rock.get_bit(i, j):
		var k := j
		while k > top and rock.get_bit(i, k - 1) and j - k < 30:
			k -= 1
		return (k if not rock.get_bit(i, k - 1) else j) * CELL
	while j < gh - 1 and not rock.get_bit(i, j):
		j += 1
	return j * CELL


func seat(it: Dictionary) -> void:
	## settle a thing into the cave after it was placed or moved
	match place_of(it["thing"]):
		"air": _seat_ring(it)
		"wall": _seat_turret(it)
		"area": _seat_area(it)
		"link": _seat_gate(it)
		_: _seat_floor(it)


func _seat_floor(it: Dictionary) -> void:
	## put a thing on the ground: a flat ledge of rock under it and some air above, so it is never
	## floating or buried (like gen_maps.py's plinths and pad rooms)
	var t := thing(it["thing"])
	var w := item_width(it)
	var x := clampf(it["pos"].x, BORDER + w / 2.0 + 30.0, size.x - BORDER - w / 2.0 - 30.0)
	var y := surface(Vector2(x, it["pos"].y))
	y = clampf(y, BORDER + t["room"][1] + CELL, size.y - BORDER)
	y = round(y / CELL) * CELL
	it["pos"] = Vector2(round(x), y)
	var lw: float = w + t["ledge"][0]
	set_rect(Rect2(x - lw / 2.0, y, lw, t["ledge"][1]), true)
	var rw: float = w + t["room"][0]
	set_rect(Rect2(x - rw / 2.0, y - t["room"][1], rw, t["room"][1]), false)


func _inner(p: Vector2, margin: float) -> Vector2:
	return p.clamp(Vector2.ONE * (BORDER + margin), size - Vector2.ONE * (BORDER + margin))


func _seat_ring(it: Dictionary) -> void:
	## a race ring floats where it is put (check() says if it is in the rock); it just stays in the map
	it["pos"] = _inner(it["pos"], minf(float(it.get("radius", 90.0)), 120.0)).round()


func _seat_area(it: Dictionary) -> void:
	## keep the area inside the map, at least 48 px each way; pos = its middle (what Move drags)
	var poly: PackedVector2Array = it["poly"]
	var bb := _bbox(poly)
	if bb.size.x < 48.0 or bb.size.y < 48.0:
		bb = Rect2(bb.get_center() - Vector2(24, 24), Vector2(48, 48)).merge(bb)
		poly = _rect_poly(bb)
	var shift := _inner(bb.position, 0.0) - bb.position
	shift += _inner(bb.end + shift, 0.0) - (bb.end + shift)
	for k in poly.size():
		poly[k] = (poly[k] + shift).clamp(Vector2.ZERO, size).round()
	it["poly"] = poly
	it["pos"] = _bbox(poly).get_center()


func _seat_gate(it: Dictionary) -> void:
	## a gate bar between two ends, each pushed into a rock socket (gen_maps.py's 18 px discs), so
	## it never leaks round its ends; length kept within what App.validate_map accepts
	var a: Vector2 = _inner(it["a"], 0.0)
	var b: Vector2 = _inner(it["b"], 0.0)
	if a.distance_to(b) < 40.0:
		b = a + ((b - a).normalized() if a.distance_to(b) > 1.0 else Vector2.RIGHT) * 40.0
	if a.distance_to(b) > 1400.0:
		b = a + (b - a).normalized() * 1400.0
	it["a"] = a.round()
	it["b"] = b.round()
	it["switch"] = _inner(it["switch"], 0.0).round()
	it["pos"] = (it["a"] + it["b"]) / 2.0
	stamp(it["a"], 18.0, true)
	stamp(it["b"], 18.0, true)


func _seat_turret(it: Dictionary) -> void:
	## snap a turret onto the nearest wall, facing out of it (normal from the rock round the spot),
	## then make a rock mount behind it and clear air in front (gen_maps.py's turret mount)
	var p: Vector2 = it["pos"]
	var cc := Vector2i(p / CELL)
	var best := Vector2i(-1, -1)
	var bd := INF
	var r := 24
	for j in range(cc.y - r, cc.y + r + 1):
		for i in range(cc.x - r, cc.x + r + 1):
			if i < 1 or j < 1 or i >= gw - 1 or j >= gh - 1 or not rock.get_bit(i, j):
				continue
			if rock.get_bit(i - 1, j) and rock.get_bit(i + 1, j) and rock.get_bit(i, j - 1) and rock.get_bit(i, j + 1):
				continue                 # not a surface cell
			var d := Vector2(i - cc.x, j - cc.y).length_squared()
			if d < bd:
				bd = d
				best = Vector2i(i, j)
	var n := Vector2.UP
	if best.x >= 0:
		var acc := Vector2.ZERO
		for j in range(-5, 6):
			for i in range(-5, 6):
				var v := Vector2(i, j)
				if v.length() > 5.0 or v == Vector2.ZERO:
					continue
				acc += -v if is_rock((Vector2(best) + Vector2(0.5, 0.5) + v) * CELL) else v
		if acc.length() > 0.1:
			n = acc.normalized()
		p = (Vector2(best) + Vector2(0.5, 0.5)) * CELL + n * CELL * 0.5
	p = _inner(p, 40.0)
	stamp(p - n * 24.0, 24.0, true)
	stamp(p + n * 34.0, 32.0, false)
	it["pos"] = p.round()
	it["angle"] = round(rad_to_deg(n.angle()))


static func turret_normal(it: Dictionary) -> Vector2:
	return Vector2.RIGHT.rotated(deg_to_rad(float(it.get("angle", -90.0))))


func move_item(it: Dictionary, delta: Vector2) -> void:
	## shift a thing and all its points (an area's corners, a gate's ends and switch)
	it["pos"] += delta
	if it.has("poly"):
		var poly: PackedVector2Array = it["poly"]
		for k in poly.size():
			poly[k] += delta
		it["poly"] = poly
	for key in ["a", "b", "switch"]:
		if it.has(key):
			it[key] += delta


func move_handle(k: int, handle: String, to: Vector2) -> void:
	## drag one handle from handle_at(): "pos" moves the whole thing, a/b/switch one point of a gate,
	## "corner" resizes an area from its top-left corner
	var it := items[k]
	match handle:
		"a", "b", "switch":
			it[handle] = to
			it["pos"] = (it["a"] + it["b"]) / 2.0
		"corner":
			var fixed := _bbox(it["poly"]).position
			it["poly"] = _rect_poly(Rect2(fixed, (to - fixed).max(Vector2(48, 48))))
			it["pos"] = _bbox(it["poly"]).get_center()
		_:
			move_item(it, to - it["pos"])


func handle_at(p: Vector2, slack := 18.0) -> Dictionary:
	## {item, handle} under p, or {}: small things win over the areas they sit in
	for areas in [false, true]:
		for k in range(items.size() - 1, -1, -1):
			var it := items[k]
			var pl := place_of(it["thing"])
			if (pl == "area") != areas:
				continue
			match pl:
				"air":
					var d: float = p.distance_to(it["pos"])
					if d <= 30.0 + slack or absf(d - float(it.get("radius", 90.0))) <= slack:
						return {"item": k, "handle": "pos"}
				"wall":
					if p.distance_to(it["pos"]) <= 22.0 + slack:
						return {"item": k, "handle": "pos"}
				"link":
					for h in ["switch", "a", "b"]:
						if p.distance_to(it[h]) <= 16.0 + slack:
							return {"item": k, "handle": h}
					if p.distance_to(Geometry2D.get_closest_point_to_segment(p, it["a"], it["b"])) <= 13.0 + slack:
						return {"item": k, "handle": "pos"}
				"area":
					var bb := _bbox(it["poly"])
					if p.distance_to(bb.end) <= 14.0 + slack:
						return {"item": k, "handle": "corner"}
					if bb.has_point(p):
						return {"item": k, "handle": "pos"}
				_:
					var w := item_width(it)
					if Rect2(it["pos"] - Vector2(w / 2.0, 40.0), Vector2(w, 46.0)).grow(slack).has_point(p):
						return {"item": k, "handle": "pos"}
	return {}


func item_at(p: Vector2, slack := 18.0) -> int:
	return int(handle_at(p, slack).get("item", -1))


func order_of(k: int) -> int:
	## 1-based place of item k among the things of its kind (race ring 1, 2, ...)
	var n := 0
	for j in k + 1:
		if items[j]["thing"] == items[k]["thing"]:
			n += 1
	return n


func count_of(thing_id: String) -> int:
	return items.filter(func(it): return it["thing"] == thing_id).size()


func reorder(k: int, step: int) -> int:
	## swap item k with the previous (-1) or next (+1) thing of the same kind (race ring order);
	## returns its new index
	var j := k + step
	while j >= 0 and j < items.size() and items[j]["thing"] != items[k]["thing"]:
		j += step
	if j < 0 or j >= items.size():
		return k
	var t := items[k]
	items[k] = items[j]
	items[j] = t
	return j


func describe(k: int) -> String:
	## a friendly name for item k, for the checklist ("home pad 2", "race ring 3", "lava area")
	var it := items[k]
	var t := thing(it["thing"])
	var nm: String = L10n.lower(App.tr(str(t["names"].get(it["kind"], it["kind"]))))
	match it["thing"]:
		"pad": return App.tr("home pad %d") % (int(it["home"]) + 1) if it["kind"] == "home" else App.tr("%s pad") % nm
		"crate": return App.tr("%s crate") % nm
		"pod": return App.tr("cargo pod")
		"checkpoint": return App.tr("race ring %d") % order_of(k)
		"zone": return App.tr("%s area") % nm
		"turret": return App.tr("turret %d") % order_of(k)
		"gate": return App.tr("gate %d") % order_of(k)
	return nm


func home_slots() -> Array:
	var s := []
	for it in items:
		if it["thing"] == "pad" and it["kind"] == "home" and not int(it["home"]) in s:
			s.append(int(it["home"]))
	s.sort()
	return s


# ------------------------------------------------------------------ export

func slug() -> String:
	var s := ""
	for ch in str(meta["name"]).to_lower():
		s += ch if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") else "-"
	while s.contains("--"):
		s = s.replace("--", "-")
	s = s.trim_prefix("-").trim_suffix("-")
	return s if s != "" else "cave"


func to_map() -> Dictionary:
	## the level as cavern-map/1 JSON data
	var outl := outlines()
	var m := {
		"format": FORMAT, "id": meta["id"] if meta["id"] != "" else "my-" + slug(),
		"name": str(meta["name"]).strip_edges() if str(meta["name"]).strip_edges() != "" else "My cave",
		"author": AUTHOR, "version": maxi(1, int(meta["version"])),
		"description": str(meta["description"]),
	}
	if meta["style"] != "":
		m["style"] = meta["style"]
	var homes := home_slots()
	m["players"] = [mini(2, maxi(1, homes.size())), clampi(homes.size(), 1, 4)]
	m["size"] = [size.x, size.y]
	m["physics"] = {"gravity": float(meta["gravity"]), "linear_damp": float(meta["linear_damp"])}
	for t in things():
		var arr := []
		for it in items:
			if it["thing"] == t["id"]:
				arr.append(_entry(t, it))
		if t.get("single", false):
			if not arr.is_empty():
				m[t["list"]] = arr[-1]
		elif not arr.is_empty() or t["list"] == "pads":
			m[t["list"]] = arr
	if not bool(meta.get("destructible", true)):
		m["destructible"] = false
	if not (meta.get("unbreakable", []) as Array).is_empty():
		m["unbreakable"] = meta["unbreakable"]
	m["modes"] = modes()
	m["solids"] = solids(outl)
	m["edges"] = edges(outl)
	return m


func modes() -> Array:
	## the game modes this level supports, derived like gen_maps.py does: race needs 3+ rings, cargo a pod
	var out := ["dogfight", "teams"]
	if count_of("checkpoint") >= 3:
		out.append("race")
	if count_of("pod") > 0:
		out.append("cargo")
	return out


func _entry(t: Dictionary, it: Dictionary) -> Dictionary:
	## one item as its map JSON entry
	var e: Dictionary = (it.get("extra", {}) as Dictionary).duplicate(true)
	var pl := place_of(t["id"])
	match pl:
		"area":
			var flat := []
			for v in it["poly"]:
				flat.append(v.x); flat.append(v.y)
			e["kind"] = it["kind"]
			e["polygon"] = flat
			var f := zone_flow(it)
			if it["kind"] != "lava":
				e["flow"] = [f.x, f.y]
			return e
		"link":
			for k in ["a", "b", "switch"]:
				e[k] = [it[k].x, it[k].y]
		_:
			e["pos"] = [it["pos"].x, it["pos"].y]
	if pl == "wall":
		e["angle"] = float(it.get("angle", -90.0))
	if pl == "floor" and not t.get("single", false):
		e["kind"] = it["kind"]
	for pr in t["props"]:
		if prop_applies(pr, it["kind"]):
			e[pr["key"]] = it.get(pr["key"], t["defaults"].get(pr["key"]))
		elif pr.has("off"):
			e[pr["key"]] = pr["off"]
	return e


func to_json() -> String:
	return JSON.stringify(to_map())


func outlines() -> Dictionary:
	## rock and air outlines (px) from the grid. opaque_to_polygons gives each connected blob's outer
	## ring only, so rock and air are traced separately: holes in rock = outer rings of air.
	var all := Rect2i(0, 0, gw, gh)
	var air := BitMap.new()
	air.create(Vector2i(gw, gh))
	var img := rock.convert_to_image()   # L8: 255 = rock
	var bytes := img.get_data()
	for j in gh:
		var row := j * gw
		var i := 0
		while i < gw:                    # runs of air -> one set_bit_rect each
			if bytes[row + i] == 0:
				var i0 := i
				while i < gw and bytes[row + i] == 0:
					i += 1
				air.set_bit_rect(Rect2i(i0, j, i - i0, 1), true)
			else:
				i += 1
	var res := {"rock": [], "air": []}
	for pair in [["rock", rock], ["air", air]]:
		for poly in (pair[1] as BitMap).opaque_to_polygons(all, SIMPLIFY):
			var p := PackedVector2Array()
			for v in poly:
				p.append(v * CELL)
			if p.size() >= 3 and absf(_area(p)) >= 30.0:
				res[pair[0]].append(p)
	return res


func edges(outl: Dictionary) -> Array:
	## every cave outline, unsplit (for drawing); the frame ring round the map is left out
	var out := []
	for kind in ["rock", "air"]:
		for p in outl[kind]:
			if kind == "rock" and _on_frame(p):
				continue
			var flat := []
			for v in p:
				flat.append(snappedf(v.x, 0.1)); flat.append(snappedf(v.y, 0.1))
			out.append({"closed": true, "points": flat})
	return out


func _on_frame(p: PackedVector2Array) -> bool:
	for v in p:
		if not (is_zero_approx(v.x) or is_zero_approx(v.y) or is_equal_approx(v.x, size.x) or is_equal_approx(v.y, size.y)):
			return false
	return true


func solids(outl: Dictionary) -> Array:
	## hole-free rock polygons for CollisionPolygon2D: each rock ring minus the air rings directly
	## inside it, cut into TILE squares, any piece that would get a hole split through the hole
	var rings: Array = []          # [poly, is_rock, bbox, area]
	for kind in ["rock", "air"]:
		for p in outl[kind]:
			rings.append([p, kind == "rock", _bbox(p), absf(_area(p))])
	var parent := []
	for a in rings.size():
		var best := -1
		for b in rings.size():
			if a == b or rings[b][3] <= rings[a][3] or not rings[b][2].encloses(rings[a][2]):
				continue
			if _inside(rings[a][0], rings[b][0]) and (best < 0 or rings[b][3] < rings[best][3]):
				best = b
		parent.append(best)
	var out := []
	for r in rings.size():
		if not rings[r][1]:
			continue
		var holes: Array = []
		for a in rings.size():
			if parent[a] == r and not rings[a][1]:
				holes.append(rings[a])
		var bb: Rect2 = rings[r][2]
		var tx := floorf(bb.position.x / TILE) * TILE
		while tx < bb.end.x:
			var ty := floorf(bb.position.y / TILE) * TILE
			while ty < bb.end.y:
				var tile := Rect2(tx, ty, TILE, TILE)
				var pieces: Array = []
				for q in Geometry2D.intersect_polygons(rings[r][0], _rect_poly(tile)):
					if not Geometry2D.is_polygon_clockwise(q):
						pieces.append(q)
				for h in holes:
					if (h[2] as Rect2).intersects(tile):
						pieces = _subtract(pieces, h[0], h[2])
				for q in pieces:
					if absf(_area(q)) >= 30.0:
						var flat := []
						for v in q:
							flat.append(snappedf(v.x, 0.1)); flat.append(snappedf(v.y, 0.1))
						out.append(flat)
				ty += TILE
			tx += TILE
	return out


func _subtract(pieces: Array, hole: PackedVector2Array, hb: Rect2) -> Array:
	var out := []
	for p in pieces:
		if not _bbox(p).intersects(hb):
			out.append(p)
			continue
		var res := Geometry2D.clip_polygons(p, hole)
		if res.any(func(q): return Geometry2D.is_polygon_clockwise(q)):
			# the hole is wholly inside this piece: cut the piece down the hole's middle, then retry
			var pb := _bbox(p).grow(1.0)
			var x := hb.get_center().x
			for half in [Rect2(pb.position, Vector2(x - pb.position.x, pb.size.y)), Rect2(Vector2(x, pb.position.y), Vector2(pb.end.x - x, pb.size.y))]:
				var parts: Array = []
				for q in Geometry2D.intersect_polygons(p, _rect_poly(half)):
					if not Geometry2D.is_polygon_clockwise(q):
						parts.append(q)
				out.append_array(_subtract(parts, hole, hb))
		else:
			out.append_array(res)
	return out


static func _inside(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	## a's ring lies inside b's (rings never cross; vote over a few vertices in case one touches b)
	var votes := 0
	for k in 3:
		if Geometry2D.is_point_in_polygon(a[(a.size() * k) / 3], b):
			votes += 1
	return votes >= 2


static func _area(p: PackedVector2Array) -> float:
	var s := 0.0
	for k in p.size():
		var a := p[k]
		var b := p[(k + 1) % p.size()]
		s += a.x * b.y - b.x * a.y
	return s / 2.0


static func _bbox(p: PackedVector2Array) -> Rect2:
	var r := Rect2(p[0], Vector2.ZERO)
	for v in p:
		r = r.expand(v)
	return r


static func _rect_poly(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])


# ------------------------------------------------------------------ flyability

func check() -> Dictionary:
	## gen_maps.py's check_map + check_environment on the grid. Pure data (safe to run on a worker
	## thread on a copy()). Returns {problems: [{level: "stop"|"tip", text, pos?, item?, fix?}],
	## pockets: PackedByteArray (255 = air no ship can get into), pocket_area, loops, ok}
	## Like gen_maps.py, lava and closed gates are solid for reachability, and a gate opens once its
	## switch can be shot from where ships can fly. The shot test is a SIMPLER, CONSERVATIVE version
	## of gen_maps.py's: instead of the nearest point of the reachable area (GEOS), it tries the
	## nearest few reachable grid cells within SHOT_RANGE and ray-marches the grid for a clear line.
	var problems: Array = []
	var n := gw * gh
	var base: BitMap = rock.duplicate()          # rock + lava
	var lava: Array = []
	var gates: Array = []
	for k in items.size():
		if items[k]["thing"] == "zone" and items[k]["kind"] == "lava":
			lava.append(items[k]["poly"])
			_raster(items[k]["poly"], base)
		elif items[k]["thing"] == "gate":
			gates.append(k)
	var closed := gates.duplicate()
	var st: Dictionary
	while true:                                  # open every gate whose switch can be shot, repeat
		var solid: BitMap = base.duplicate()
		for k in closed:
			_raster(_bar_poly(items[k]), solid)
		st = _regions(solid)
		var opened := closed.filter(func(k): return _shootable(st, items[k]["switch"]))
		if opened.is_empty():
			break
		closed = closed.filter(func(k): return not k in opened)
	var label: PackedInt32Array = st["label"]
	var seeds: Array = st["seeds"]
	var main: int = st["main"]
	var solid_b: PackedByteArray = st["solid"]

	var homes := home_slots()
	var n_pads := count_of("pad")
	if homes.is_empty():
		problems.append({"level": "stop", "text": App.tr("Put down a home pad for Player 1") if n_pads else App.tr("Put down a home pad for Player 1 (use the Pad tool)")})
	else:
		for s in range(homes.max() + 1):
			if not s in homes:
				problems.append({"level": "stop", "text": App.tr("Player %d has no home pad") % (s + 1)})
		if homes.size() == 1:
			problems.append({"level": "tip", "text": App.tr("Only Player 1 has a home. Add one for Player 2 so a friend can play!")})

	for k in items.size():
		var it := items[k]
		var p: Vector2 = it["pos"]
		# TRANSLATORS: the start of a checklist line, %s = "shield crate", "home pad 2"...
		var what := App.tr("This %s") % describe(k)
		var pl := place_of(it["thing"])
		if pl == "floor":
			if seeds[k] == 0:
				problems.append({"level": "stop", "text": App.tr("%s is squashed in: no room to fly away") % what, "pos": p, "item": k})
			elif seeds[k] != main:
				problems.append({"level": "stop", "text": App.tr("%s can't be reached") % what, "pos": p, "item": k})
			if it["thing"] == "pad":
				if not is_rock(p + Vector2(0, 4)):
					problems.append({"level": "stop", "text": App.tr("%s has no ground under it") % what, "pos": p, "item": k})
			else:
				if not (is_rock(p + Vector2(-25, 4)) and is_rock(p + Vector2(0, 4)) and is_rock(p + Vector2(25, 4))):
					problems.append({"level": "stop", "text": App.tr("%s needs flat ground under it") % what, "pos": p, "item": k})
				if _any_rock(Rect2(p.x - 15, p.y - 60, 30, 58)):
					problems.append({"level": "stop", "text": App.tr("%s is stuck in the rock") % what, "pos": p, "item": k})
			var lift := 30.0 if it["thing"] == "pad" else 15.0
			for lp in lava:
				if _dist_to_poly(p - Vector2(0, lift), lp) < CLEARANCE:
					problems.append({"level": "stop", "text": App.tr("%s is too close to the lava") % what, "pos": p, "item": k})
					break
		match pl:
			"air":
				if is_rock(p):
					problems.append({"level": "stop", "text": App.tr("%s is inside the rock") % L10n.cap(describe(k)), "pos": p, "item": k})
				elif seeds[k] == 0 or seeds[k] != main:
					problems.append({"level": "stop", "text": App.tr("%s is where no ship can fly") % L10n.cap(describe(k)), "pos": p, "item": k})
			"wall":
				var nv := turret_normal(it)
				if not is_rock(p - nv * 22.0):
					problems.append({"level": "stop", "text": App.tr("%s needs rock behind it") % what, "pos": p, "item": k})
				elif _any_rock(Rect2(p + nv * 30.0 - Vector2(12, 12), Vector2(24, 24))):
					problems.append({"level": "stop", "text": App.tr("%s is looking into the rock") % what, "pos": p, "item": k})
			"link":
				var nm := L10n.cap(describe(k))
				for e in ["a", "b"]:
					if not _rockish(it[e]):
						problems.append({"level": "stop", "text": App.tr("%s has a gap at its end: push the end into the rock") % nm, "pos": it[e], "item": k})
						break
				if is_rock(it["switch"]):
					problems.append({"level": "stop", "text": App.tr("%s's switch is inside the rock") % nm, "pos": it["switch"], "item": k})
				elif k in closed:
					problems.append({"level": "stop", "text": App.tr("Nobody can shoot %s's switch: put it where ships can see it") % describe(k), "pos": it["switch"], "item": k})
	var rings := count_of("checkpoint")
	if rings > 0 and rings < 3:
		problems.append({"level": "tip", "text": App.tr_n("A race needs 3 or more race rings. Add %d more!", "A race needs 3 or more race rings. Add %d more!", 3 - rings) % (3 - rings)})

	# air nobody can sweep into, and loops in the reachable space
	var pockets := PackedByteArray()
	pockets.resize(n)
	var pocket_area := 0.0
	var loops := 0
	if main > 0:
		var reach := BitMap.new()
		reach.create(Vector2i(gw, gh))
		var rb := PackedByteArray()
		rb.resize(n)
		for j in gh:
			var row := j * gw
			var i := 0
			while i < gw:
				if label[row + i] == main:
					var i0 := i
					while i < gw and label[row + i] == main:
						rb[row + i] = 1
						i += 1
					reach.set_bit_rect(Rect2i(i0, j, i - i0, 1), true)
				else:
					i += 1
		loops = _holes(rb)
		reach.grow_mask(int(ceil(CLEARANCE / CELL)) + 1, Rect2i(0, 0, gw, gh))
		var cov := reach.convert_to_image().get_data()
		for c in n:
			if solid_b[c] == 0 and cov[c] == 0:     # lava and closed gates aren't pockets
				pockets[c] = 255
		var seen := PackedInt32Array()
		seen.resize(n)
		var spots := []
		for c in n:
			if pockets[c] == 255 and seen[c] == 0:
				var cells := _flood_val(pockets, seen, c)
				var area := cells.size() * CELL * CELL
				if area > POCKET_MAX:
					pocket_area += area
					spots.append([area, Vector2((cells[0] % gw) + 0.5, (cells[0] / gw) + 0.5) * CELL])
				else:
					for cc in cells:     # crumbs too small to matter: not shown, not filled
						pockets[cc] = 0
		if pocket_area > 0.0:
			spots.sort_custom(func(a, b): return a[0] > b[0])
			problems.append({"level": "tip", "text": App.tr("No ship can get into the orange air. Tap Fix to fill it with rock."), "pos": spots[0][1], "fix": "seal"})
		if loops < 1:
			problems.append({"level": "tip", "text": App.tr("Tip: dig a loop (a tunnel round a rock) so pilots can chase each other")})
	return {"problems": problems, "pockets": pockets, "pocket_area": pocket_area, "loops": loops,
		"ok": not problems.any(func(p): return p["level"] == "stop")}


func _regions(solid: BitMap) -> Dictionary:
	## where a ship's centre fits (solid grown by the clearance), split into flood-filled regions;
	## seeds = each item's region (0 = none / not a flying spot), main = where most pads start
	var grown: BitMap = solid.duplicate()
	grown.grow_mask(int(ceil(CLEARANCE / CELL)), Rect2i(0, 0, gw, gh))
	var blocked := grown.convert_to_image().get_data()      # 255 = no room for a ship's centre
	var label := PackedInt32Array()
	label.resize(gw * gh)
	var next_id := 1
	var seeds := []
	for it in items:
		var pl := place_of(it["thing"])
		var comp := 0
		if pl == "floor" or pl == "air":
			var c := _free_near(blocked, it["pos"] + (Vector2(0, -30) if pl == "floor" else Vector2.ZERO))
			if c >= 0:
				if label[c] == 0:
					_flood(blocked, label, c, next_id)
					next_id += 1
				comp = label[c]
		seeds.append(comp)
	var votes := {}
	for k in items.size():
		if items[k]["thing"] == "pad" and seeds[k] > 0:
			votes[seeds[k]] = votes.get(seeds[k], 0) + (2 if items[k]["kind"] == "home" else 1)
	var main := 0
	for c in votes:
		if main == 0 or votes[c] > votes[main]:
			main = c
	return {"label": label, "seeds": seeds, "main": main, "solid": solid.convert_to_image().get_data()}


const SHOT_RANGE := 450.0   # a switch counts if it can be shot from reachable air this close (gen_maps.py)

func _shootable(st: Dictionary, sw: Vector2) -> bool:
	var label: PackedInt32Array = st["label"]
	var solid: PackedByteArray = st["solid"]
	var main: int = st["main"]
	if main == 0:
		return false
	var cc := Vector2i(sw / CELL)
	var r := int(SHOT_RANGE / CELL)
	var cand := []
	for j in range(maxi(0, cc.y - r), mini(gh, cc.y + r + 1), 2):
		for i in range(maxi(0, cc.x - r), mini(gw, cc.x + r + 1), 2):
			if label[j * gw + i] == main:
				var d := ((Vector2(i, j) + Vector2(0.5, 0.5)) * CELL).distance_to(sw)
				if d <= SHOT_RANGE:
					cand.append([d, (Vector2(i, j) + Vector2(0.5, 0.5)) * CELL])
	cand.sort_custom(func(a, b): return a[0] < b[0])
	for c in cand.slice(0, 48):
		if _clear_line(solid, c[1], sw, 14.0):
			return true
	return false


func _clear_line(solid: PackedByteArray, a: Vector2, b: Vector2, stop_short: float) -> bool:
	var dist := a.distance_to(b) - stop_short
	var steps := int(ceil(dist / (CELL * 0.5)))
	for s in steps + 1:
		var p := a.move_toward(b, minf(s * CELL * 0.5, dist))
		var i := int(p.x / CELL)
		var j := int(p.y / CELL)
		if i < 0 or j < 0 or i >= gw or j >= gh or solid[j * gw + i] != 0:
			return false
	return true


func _bar_poly(it: Dictionary) -> PackedVector2Array:
	## a closed gate's bar as rock (GATE_THICK wide, + 2 px either side like gen_maps.py)
	var a: Vector2 = it["a"]
	var b: Vector2 = it["b"]
	var nv := (b - a).normalized().orthogonal() * (HZ.GATE_THICK / 2.0 + 2.0)
	return PackedVector2Array([a + nv, b + nv, b - nv, a - nv])


func _rockish(p: Vector2) -> bool:
	## p is in rock or within 4 px of it (gen_maps.py: rock.buffer(4).contains)
	for o in [Vector2.ZERO, Vector2(4, 0), Vector2(-4, 0), Vector2(0, 4), Vector2(0, -4)]:
		if is_rock(p + o):
			return true
	return false


static func _dist_to_poly(p: Vector2, poly: PackedVector2Array) -> float:
	if Geometry2D.is_point_in_polygon(p, poly):
		return 0.0
	var best := INF
	for k in poly.size():
		best = minf(best, p.distance_to(Geometry2D.get_closest_point_to_segment(p, poly[k], poly[(k + 1) % poly.size()])))
	return best


func seal(pockets: PackedByteArray) -> void:
	## the "Fix" for unreachable air: make it rock
	for j in gh:
		var row := j * gw
		var i := 0
		while i < gw:
			if pockets[row + i] == 255:
				var i0 := i
				while i < gw and pockets[row + i] == 255:
					i += 1
				rock.set_bit_rect(Rect2i(i0, j, i - i0, 1), true)
			else:
				i += 1


func _any_rock(r: Rect2) -> bool:
	for j in range(int(floor(r.position.y / CELL)), int(floor(r.end.y / CELL)) + 1):
		for i in range(int(floor(r.position.x / CELL)), int(floor(r.end.x / CELL)) + 1):
			if i < 0 or j < 0 or i >= gw or j >= gh or rock.get_bit(i, j):
				return true
	return false


func _free_near(blocked: PackedByteArray, p: Vector2) -> int:
	## nearest cell a ship's centre fits in, within LIFT of p (-1 = none)
	var r := int(ceil(LIFT / CELL)) + 1
	var cc := p / CELL
	var best := -1
	var bd := INF
	for j in range(int(cc.y) - r, int(cc.y) + r + 1):
		for i in range(int(cc.x) - r, int(cc.x) + r + 1):
			if i < 0 or j < 0 or i >= gw or j >= gh or blocked[j * gw + i] != 0:
				continue
			var d := (Vector2(i + 0.5, j + 0.5) - cc).length() * CELL
			if d <= LIFT + CELL * 0.71 and d < bd:
				bd = d; best = j * gw + i
	return best


func _flood(blocked: PackedByteArray, label: PackedInt32Array, start: int, id: int) -> int:
	## 4-connected flood fill over free cells; returns its size
	var stack := PackedInt32Array([start])
	label[start] = id
	var count := 0
	while not stack.is_empty():
		var c: int = stack[stack.size() - 1]
		stack.resize(stack.size() - 1)
		count += 1
		var i := c % gw
		if i > 0 and blocked[c - 1] == 0 and label[c - 1] == 0:
			label[c - 1] = id; stack.append(c - 1)
		if i < gw - 1 and blocked[c + 1] == 0 and label[c + 1] == 0:
			label[c + 1] = id; stack.append(c + 1)
		if c >= gw and blocked[c - gw] == 0 and label[c - gw] == 0:
			label[c - gw] = id; stack.append(c - gw)
		if c < gw * (gh - 1) and blocked[c + gw] == 0 and label[c + gw] == 0:
			label[c + gw] = id; stack.append(c + gw)
	return count


func _flood_val(vals: PackedByteArray, seen: PackedInt32Array, start: int) -> PackedInt32Array:
	## cells of one 4-connected blob of vals == 255
	var out := PackedInt32Array()
	var stack := PackedInt32Array([start])
	seen[start] = 1
	while not stack.is_empty():
		var c: int = stack[stack.size() - 1]
		stack.resize(stack.size() - 1)
		out.append(c)
		var i := c % gw
		for nb in [c - 1 if i > 0 else -1, c + 1 if i < gw - 1 else -1, c - gw, c + gw]:
			if nb >= 0 and nb < gw * gh and vals[nb] == 255 and seen[nb] == 0:
				seen[nb] = 1
				stack.append(nb)
	return out


func _holes(rb: PackedByteArray) -> int:
	## holes in a 4-connected blob from its Euler number (Gray's bit-quads): E4 = (Q1 - Q3 - 2 QD) / 4,
	## holes = 1 - E4. Cells outside the grid count as empty.
	var q1 := 0
	var q3 := 0
	var qd := 0
	for j in range(-1, gh):
		for i in range(-1, gw):
			var a := 1 if i >= 0 and j >= 0 and rb[j * gw + i] else 0
			var b := 1 if i + 1 < gw and j >= 0 and rb[j * gw + i + 1] else 0
			var c := 1 if i >= 0 and j + 1 < gh and rb[(j + 1) * gw + i] else 0
			var d := 1 if i + 1 < gw and j + 1 < gh and rb[(j + 1) * gw + i + 1] else 0
			var s := a + b + c + d
			if s == 1:
				q1 += 1
			elif s == 3:
				q3 += 1
			elif s == 2 and a == d:
				qd += 1
	return 1 - (q1 - q3 - 2 * qd) / 4
