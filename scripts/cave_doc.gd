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
	return [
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
	]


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
var meta := {"id": "", "name": "My cave", "description": "", "style": "", "gravity": 150.0, "linear_damp": 0.12, "version": 0}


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
	for t in things():
		for e in m.get(t["list"], []):
			if not (e is Dictionary and e.has("pos")):
				continue
			var kind := str(e.get("kind", t["infer"].call(e)))
			if not kind in t["kinds"]:
				continue
			var it := d.add_item(t["id"], kind, Vector2(float(e["pos"][0]), float(e["pos"][1])))
			for pr in t["props"]:
				if e.has(pr["key"]) and prop_applies(pr, kind):
					it[pr["key"]] = e[pr["key"]]
	return d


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


func _raster(pts: PackedVector2Array) -> void:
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
				rock.set_bit_rect(Rect2i(i0, j, i1 - i0, 1), true)


# ------------------------------------------------------------------ pads, crates & co

func add_item(thing_id: String, kind: String, pos: Vector2) -> Dictionary:
	var t := thing(thing_id)
	var it := {"thing": thing_id, "kind": kind, "pos": pos}
	for k in t.get("defaults", {}):
		it[k] = t["defaults"][k]
	if kind == "home" and thing_id == "pad":
		it["home"] = free_home_slot()
	items.append(it)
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


func item_at(p: Vector2, slack := 18.0) -> int:
	for k in range(items.size() - 1, -1, -1):
		var it := items[k]
		var w := item_width(it)
		var r := Rect2(it["pos"] - Vector2(w / 2.0, 40.0), Vector2(w, 46.0)).grow(slack)
		if r.has_point(p):
			return k
	return -1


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
			if it["thing"] != t["id"]:
				continue
			var e := {"pos": [it["pos"].x, it["pos"].y], "kind": it["kind"]}
			for pr in t["props"]:
				if prop_applies(pr, it["kind"]):
					e[pr["key"]] = it.get(pr["key"], t["defaults"].get(pr["key"]))
				elif pr.has("off"):
					e[pr["key"]] = pr["off"]
			arr.append(e)
		if not arr.is_empty() or t["list"] == "pads":
			m[t["list"]] = arr
	m["solids"] = solids(outl)
	m["edges"] = edges(outl)
	return m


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
	## gen_maps.py's check_map on the grid. Pure data (safe to run on a worker thread on a copy()).
	## Returns {problems: [{level: "stop"|"tip", text, pos?, item?, fix?}], pockets: PackedByteArray (255 = air
	## no ship can get into), pocket_area, loops, reach}
	var problems: Array = []
	var n := gw * gh
	var rock_b := rock.convert_to_image().get_data()
	var grown: BitMap = rock.duplicate()
	grown.grow_mask(int(ceil(CLEARANCE / CELL)), Rect2i(0, 0, gw, gh))
	var blocked := grown.convert_to_image().get_data()      # 255 = no room for a ship's centre
	var label := PackedInt32Array()
	label.resize(n)
	var sizes := [0]
	var seeds := []                                          # per item: component id (0 = none)
	for it in items:
		var c := _free_near(blocked, it["pos"] + Vector2(0, -30))
		var comp := 0
		if c >= 0:
			if label[c] == 0:
				sizes.append(_flood(blocked, label, c, sizes.size()))
			comp = label[c]
		seeds.append(comp)

	# the pads' main region: the one most pads (home pads count double) start in
	var votes := {}
	for k in items.size():
		if items[k]["thing"] == "pad" and seeds[k] > 0:
			votes[seeds[k]] = votes.get(seeds[k], 0) + (2 if items[k]["kind"] == "home" else 1)
	var main := 0
	for c in votes:
		if main == 0 or votes[c] > votes[main]:
			main = c

	var homes := home_slots()
	var n_pads := items.filter(func(it): return it["thing"] == "pad").size()
	if homes.is_empty():
		problems.append({"level": "stop", "text": "Put down a home pad for Player 1" if n_pads else "Put down a home pad for Player 1 (use the Pad tool)"})
	else:
		for s in range(homes.max() + 1):
			if not s in homes:
				problems.append({"level": "stop", "text": "Player %d has no home pad" % (s + 1)})
		if homes.size() == 1:
			problems.append({"level": "tip", "text": "Only Player 1 has a home. Add one for Player 2 so a friend can play!"})

	for k in items.size():
		var it := items[k]
		var p: Vector2 = it["pos"]
		var t := thing(it["thing"])
		var nm := "home pad %d" % (int(it["home"]) + 1) if it["kind"] == "home" else "%s %s" % [t["names"].get(it["kind"], it["kind"]).to_lower(), t["label"].to_lower()]
		var what := "This " + nm
		if seeds[k] == 0:
			problems.append({"level": "stop", "text": "%s is squashed in: no room to fly away" % what, "pos": p, "item": k})
		elif seeds[k] != main:
			problems.append({"level": "stop", "text": "%s can't be reached" % what, "pos": p, "item": k})
		if it["thing"] == "pad":
			if not is_rock(p + Vector2(0, 4)):
				problems.append({"level": "stop", "text": "%s has no ground under it" % what, "pos": p, "item": k})
		else:
			if not (is_rock(p + Vector2(-25, 4)) and is_rock(p + Vector2(0, 4)) and is_rock(p + Vector2(25, 4))):
				problems.append({"level": "stop", "text": "%s needs flat ground under it" % what, "pos": p, "item": k})
			if _any_rock(Rect2(p.x - 15, p.y - 60, 30, 58)):
				problems.append({"level": "stop", "text": "%s is stuck in the rock" % what, "pos": p, "item": k})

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
			if rock_b[c] == 0 and cov[c] == 0:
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
			problems.append({"level": "tip", "text": "No ship can get into the orange air. Tap Fix to fill it with rock.", "pos": spots[0][1], "fix": "seal"})
		if loops < 1:
			problems.append({"level": "tip", "text": "Tip: dig a loop (a tunnel round a rock) so pilots can chase each other"})
	return {"problems": problems, "pockets": pockets, "pocket_area": pocket_area, "loops": loops,
		"ok": not problems.any(func(p): return p["level"] == "stop")}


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
