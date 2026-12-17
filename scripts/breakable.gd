extends Node
## Destructible rock: blasts carve roughened holes out of the map's solids.
##
## Prior art (what we took):
##  - V-Wing / Wings / Luola / Gravity Force 2 lineage: walls crumble under heavy weapons, the classic
##    cave-flyer feature; bullets don't dig, blasts do. Those games use a bitmap mask (one bit per pixel,
##    like Worms; Noita simulates every pixel). We keep POLYGONS instead: our maps, physics and 3D
##    extrusion are all polygon based, and a polygon edit is a tiny deterministic event to send.
##    https://www.mobygames.com/game/v-wing  https://packages.debian.org/sid/luola-nostalgy
##  - Godot polygon destruction (forum "2D polygon based level design", DestructiblePolygon2D asset,
##    milesturin/Godot-Destructable-Terrain): Geometry2D.clip_polygons (Clipper2) for the difference;
##    it returns outlines and holes as separate polygons, told apart by is_polygon_clockwise; collision
##    can't take holes, so a polygon with a hole is cut in two through the hole (the "LevelCutter" seam
##    idea) and each half clipped again.
##    https://forum.godotengine.org/t/2d-polygon-based-level-design/67365
##    https://docs.godotengine.org/en/stable/classes/class_geometry2d.html
##  - Deterministic netplay the lockstep way: the host decides and sends the *command* (pos, radius,
##    seed), never geometry; every peer runs the same ops in the same order on the same polygons.
##    Clipper2 works in fixed-point integers internally, the cutter is quantised to 1/16 px and its
##    jitter comes from a seeded PCG RandomNumberGenerator, so peers agree bit for bit.
##
## Data flow: Level owns the StaticBody2D; this node keeps the solids in stable *slots* (a carved
## solid's slot is emptied and its pieces get new slots appended at the end, so slot order is the same
## on every peer), a uniform grid for spatial lookup, one CollisionPolygon2D per slot, and the 3D rock
## as 512 px chunks (slab + fresh edge trim) so a carve only re-extrudes the chunks it touched.
## Never carved: a band around the map frame, pad plinths, crate rest spots, any `pos` anchor in the map
## (turrets, gates...) and the map's optional `unbreakable` polygons.

const CELL := 256.0            # spatial grid cell, px
const CHUNK := 512.0           # 3D rock chunk, px (the map generator tiles solids on the same grid)
const FRAME := 48.0            # rock band around the map border that never breaks
const PLINTH := 48.0           # rock kept under a pad, px deep
const PAD_MARGIN := 14.0       # ... and this much past each end of the pad
const ANCHOR := 40.0           # default half-size kept around unknown `pos` anchors (turrets, gates...)
const MIN_AREA := 60.0         # rock crumbs smaller than this (px²) are dropped
const QUANT := 16.0            # cutter vertices snap to 1/16 px
const SUB := 24.0              # edge sampling step for trims, px

var level: Node2D
var body: StaticBody2D
var enabled := true            # map's "destructible" and the "Breakable walls" rule (host decides)
var chunked := false           # 3D rock built per chunk (needed to rebuild only carved areas)

var solids: Array[PackedVector2Array] = []   # slot -> polygon (empty = gone)
var _cps: Array = []                         # slot -> CollisionPolygon2D or null
var _boxes: Array[Rect2] = []                # slot -> AABB
var _grid := {}                              # Vector2i -> Array[int] of slots
var _protect: Array[PackedVector2Array] = []
var _protect_boxes: Array[Rect2] = []
var _inner := PackedVector2Array()           # the map minus the frame band
var _orig: Array[PackedVector2Array] = []

var _chunk_nodes := {}         # Vector2i -> Array[MeshInstance3D] (current baked chunk meshes)
var _gen := 0                  # bumps on every full visual rebuild; stale chunk jobs are dropped
var _busy := false
var _pending := {}             # chunk keys waiting for the running rebuild to finish

var feedback := true           # rubble, dust and sound on carve (off for offscreen test levels)
var last_ms := 0.0             # cost of the last carve (geometry + collision), for tests / tuning


func setup(lv: Node2D, b: StaticBody2D, polys: Array[PackedVector2Array], cps: Array, map: Dictionary) -> void:
	level = lv
	body = b
	enabled = bool(map.get("destructible", true)) and bool(App.settings.get("breakable", true))
	chunked = enabled
	for i in polys.size():
		_orig.append(polys[i])
	_load(polys, cps)
	var s: Vector2 = lv.size
	_inner = _rect_poly(Rect2(FRAME, FRAME, s.x - 2.0 * FRAME, s.y - 2.0 * FRAME))
	for p in map.get("pads", []):
		var w := float(p.get("width", 110))
		_add_protect(Rect2(p["pos"][0] - w / 2.0 - PAD_MARGIN, p["pos"][1] - 6.0, w + 2.0 * PAD_MARGIN, PLINTH + 6.0))
	for c in map.get("crates", []):
		_add_protect(Rect2(c["pos"][0] - 26.0, c["pos"][1] - 6.0, 52.0, 40.0))
	for f in map.get("unbreakable", []):
		var pts := PackedVector2Array()
		for i in range(0, f.size() - 1, 2):
			pts.append(Vector2(f[i], f[i + 1]))
		_protect.append(pts)
		_protect_boxes.append(_box(pts))
	# anything else in the map that is a list of things with a `pos` (turrets, gates, ...) is an anchor
	for k in map:
		if k in ["pads", "crates"] or not (map[k] is Array):
			continue
		for e in map[k]:
			if e is Dictionary and App._num_pair(e.get("pos")):
				var r := float(e.get("radius", ANCHOR)) if (e.get("radius") is float or e.get("radius") is int) else ANCHOR
				_add_protect(Rect2(e["pos"][0] - r, e["pos"][1] - r, 2.0 * r, 2.0 * r))


func _load(polys: Array[PackedVector2Array], cps: Array) -> void:
	solids.clear(); _cps.clear(); _boxes.clear(); _grid.clear()
	for i in polys.size():
		solids.append(polys[i])
		_cps.append(cps[i] if i < cps.size() else null)
		_boxes.append(_box(polys[i]))
		_grid_add(i)


# ------------------------------------------------------------------ carving (deterministic)

func carve(pos: Vector2, radius: float, seed: int) -> Dictionary:
	## Removes a roughened disc of rock (minus protected rock). Same inputs, same slot state -> same
	## result on every peer. Returns {"removed": px², "slots": changed slot count, "rect": Rect2}.
	var t0 := Time.get_ticks_usec()
	last_ms = 0.0
	var out := {"removed": 0.0, "slots": 0, "rect": Rect2()}
	var cutter := _cutter(pos, radius, seed)
	if cutter.is_empty():
		return out
	var cbox := _box(cutter[0])
	for c in cutter:
		cbox = cbox.merge(_box(c))
	var removed_polys: Array[PackedVector2Array] = []
	for s in _query(cbox):
		var poly := solids[s]
		if poly.is_empty() or not cbox.intersects(_boxes[s]):
			continue
		var hit := false
		for c in cutter:
			if not Geometry2D.intersect_polygons(poly, c).is_empty():
				hit = true
				break
		if not hit:
			continue
		var pieces: Array[PackedVector2Array] = [poly]
		for c in cutter:
			var next: Array[PackedVector2Array] = []
			for pc in pieces:
				next.append_array(hole_free(Geometry2D.clip_polygons(pc, c)))
			pieces = next
		pieces = _clean(pieces)
		var before := absf(_area(poly))
		var after := 0.0
		_remove_slot(s)
		removed_polys.append(poly)
		for pc in pieces:
			var a := absf(_area(pc))
			if a >= MIN_AREA:
				after += a
				_add_slot(pc)
		out["removed"] += before - after
		out["slots"] += 1
	out["rect"] = cbox
	if out["slots"] > 0:
		level.terrain_rev += 1
		level._polys = live_polys()
		_after_carve(pos, radius, cbox, removed_polys, out["removed"])
	last_ms = (Time.get_ticks_usec() - t0) / 1000.0
	if "--trace" in OS.get_cmdline_user_args():     # peers' lines must match (run.sh check / duo)
		print("[carve rev%d] at %s r%.0f -> terrain %x, %.2f ms" % [level.terrain_rev, pos.round(), radius, state_hash(), last_ms])
	return out


func _cutter(pos: Vector2, radius: float, seed: int) -> Array[PackedVector2Array]:
	## a jittered disc, kept inside the frame and outside every protected shape; hole-free pieces
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var n := clampi(int(radius / 5.0), 14, 32)
	var disc := PackedVector2Array()
	var a0 := rng.randf() * TAU
	for i in n:
		var a := a0 + (i + rng.randf_range(-0.3, 0.3)) * TAU / n
		var r := radius * rng.randf_range(0.8, 1.06)
		disc.append(_q(pos + Vector2(cos(a), sin(a)) * r))
	var pieces: Array[PackedVector2Array] = []
	pieces.append_array(Geometry2D.intersect_polygons(disc, _inner))   # convex clip: no holes
	var dbox := _box(disc)
	for i in _protect.size():
		if not dbox.intersects(_protect_boxes[i]):
			continue
		var next: Array[PackedVector2Array] = []
		for p in pieces:
			next.append_array(hole_free(Geometry2D.clip_polygons(p, _protect[i])))
		pieces = next
	return pieces.filter(func(p): return absf(_area(p)) >= 1.0)


static func hole_free(polys: Array[PackedVector2Array], depth := 0) -> Array[PackedVector2Array]:
	## Clipper hands back outlines and holes as separate polygons (holes wind clockwise in Godot's
	## y-down sense). Physics wants hole-free polygons, so an outline with a hole is cut in two by a
	## vertical line through the hole and each half is clipped again; recursion handles the rest.
	var outers: Array[PackedVector2Array] = []
	var holes: Array[PackedVector2Array] = []
	for p in polys:
		if p.size() < 3:
			continue
		if Geometry2D.is_polygon_clockwise(p):
			holes.append(p)
		else:
			outers.append(p)
	if holes.is_empty():
		return outers
	var out: Array[PackedVector2Array] = []
	for o in outers:
		var mine: Array[PackedVector2Array] = []
		for h in holes:
			if Geometry2D.is_point_in_polygon(h[0], o):
				mine.append(h)
		if mine.is_empty():
			out.append(o)
			continue
		if depth >= 6:
			out.append(o)      # give up on splitting: keep the rock (filling a hole is always safe)
			continue
		var ob := _box(o).grow(2.0)
		var hb := _box(mine[0])
		var cx := snappedf(hb.get_center().x, 1.0 / QUANT)
		for half in [Rect2(ob.position.x, ob.position.y, cx - ob.position.x, ob.size.y),
				Rect2(cx, ob.position.y, ob.end.x - cx, ob.size.y)]:
			for piece in Geometry2D.intersect_polygons(o, _rect_poly(half)):
				var res: Array[PackedVector2Array] = [piece]
				for h in mine:
					var next: Array[PackedVector2Array] = []
					for r in res:
						next.append_array(Geometry2D.clip_polygons(r, h))
					res = next
				out.append_array(hole_free(res, depth + 1))
	return out


static func _clean(polys: Array[PackedVector2Array]) -> Array[PackedVector2Array]:
	## Clipper may return a piece that touches itself at a point or carries a hair-thin spike;
	## those don't triangulate (no collision, no drawing). Open them up (shrink then grow a hair,
	## which splits pinches and drops slivers), harder if needed; a crumb that still fails is dropped.
	var out: Array[PackedVector2Array] = []
	for p in polys:
		if not Geometry2D.triangulate_polygon(p).is_empty():
			out.append(p)
			continue
		for d in [0.5, 2.0]:
			var fixed: Array[PackedVector2Array] = []
			for q in Geometry2D.offset_polygon(p, -d, Geometry2D.JOIN_MITER):
				fixed.append_array(Geometry2D.offset_polygon(q, d, Geometry2D.JOIN_MITER))
			fixed = hole_free(fixed).filter(func(f): return not Geometry2D.triangulate_polygon(f).is_empty())
			if not fixed.is_empty():
				out.append_array(fixed)
				break
	return out


func reset() -> void:
	## back to the map as loaded (rematch)
	for s in solids.size():
		if _cps[s]:
			_cps[s].queue_free()
	var cps: Array = []
	for p in _orig:
		cps.append(_new_cp(p))
	_load(_orig, cps)
	level.terrain_rev += 1
	level._polys = live_polys()
	if chunked and level._vis:
		level._rebuild_visuals()


func live_polys() -> Array[PackedVector2Array]:
	var out: Array[PackedVector2Array] = []
	for p in solids:
		if not p.is_empty():
			out.append(p)
	return out


func state_hash() -> int:
	## for tests: identical on every peer after the same carves
	var h := PackedByteArray()
	for p in solids:
		h.append_array(var_to_bytes(p))
	return hash(h)


func is_rock(p: Vector2) -> bool:
	return _solid_at(p, -1)


# ------------------------------------------------------------------ slots, grid, collision

func _remove_slot(s: int) -> void:
	_grid_remove(s)
	solids[s] = PackedVector2Array()
	if _cps[s]:
		_cps[s].queue_free()     # we never run inside a physics flush (Game defers the carve)
		_cps[s] = null


func _add_slot(p: PackedVector2Array) -> void:
	solids.append(p)
	_boxes.append(_box(p))
	_cps.append(_new_cp(p))
	_grid_add(solids.size() - 1)


func _new_cp(p: PackedVector2Array) -> CollisionPolygon2D:
	var cp := CollisionPolygon2D.new()
	cp.polygon = p
	cp.build_mode = CollisionPolygon2D.BUILD_SOLIDS
	body.add_child(cp)
	return cp


func _cells(r: Rect2) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for y in range(floori(r.position.y / CELL), floori(r.end.y / CELL) + 1):
		for x in range(floori(r.position.x / CELL), floori(r.end.x / CELL) + 1):
			out.append(Vector2i(x, y))
	return out


func _grid_add(s: int) -> void:
	for c in _cells(_boxes[s]):
		if not _grid.has(c):
			_grid[c] = []
		_grid[c].append(s)


func _grid_remove(s: int) -> void:
	for c in _cells(_boxes[s]):
		if _grid.has(c):
			_grid[c].erase(s)


func _query(r: Rect2) -> Array:
	## slots whose AABB may touch r, ascending (the op order every peer must share)
	var seen := {}
	for c in _cells(r):
		for s in _grid.get(c, []):
			seen[s] = true
	var out := seen.keys()
	out.sort()
	return out


func _solid_at(p: Vector2, skip: int) -> bool:
	for s in _grid.get(Vector2i(floori(p.x / CELL), floori(p.y / CELL)), []):
		if s != skip and _boxes[s].grow(0.5).has_point(p) and Geometry2D.is_point_in_polygon(p, solids[s]):
			return true
	return false


func _add_protect(r: Rect2) -> void:
	_protect.append(_rect_poly(r))
	_protect_boxes.append(r)


# ------------------------------------------------------------------ feedback: wake bodies, rubble, dust, sound

func _after_carve(pos: Vector2, radius: float, cbox: Rect2, removed: Array[PackedVector2Array], area: float) -> void:
	# bodies resting on rock that just vanished must fall: wake anything asleep nearby
	var world := level.get_parent()
	for root in world.get_children():
		for b in root.get_children():
			if b is RigidBody2D and b.sleeping and cbox.grow(60.0).has_point(b.position):
				b.sleeping = false
	_rubble(pos, radius, removed, area)
	level.props_carved(pos, radius)
	if chunked:
		_rebuild_chunks(_chunk_keys(cbox.grow(_trim_width() + 2.0)))
	else:
		chunked = true          # first carve on a map built the plain way: switch to chunks once
		level._rebuild_visuals()


func _rubble(pos: Vector2, radius: float, removed: Array[PackedVector2Array], area: float) -> void:
	## cosmetic and local (plain randf): chunks of the style's rock tumble out, and a puff of dust
	if area <= 1.0 or not feedback:
		return
	Sound.play("rock_break", pos, level)
	var n := clampi(int(area / 450.0), 2, 12)
	var tries := 0
	while n > 0 and tries < 60:
		tries += 1
		var p := pos + Vector2.from_angle(randf() * TAU) * radius * sqrt(randf())
		if not removed.any(func(poly): return Geometry2D.is_point_in_polygon(p, poly)):
			continue
		n -= 1
		var d: RigidBody2D = Fx.DebrisScript.new()
		d.position = p
		d.linear_velocity = (p - pos).normalized() * randf_range(40.0, 200.0) + Vector2(0, -60)
		d.ready.connect(_rock_chunk.bind(d))
		level.add_child(d)          # carves never run inside a physics flush (Game defers them)
	if DisplayServer.get_name() == "headless":
		return
	var dust := CPUParticles3D.new()
	dust.position = Look.to3(pos, 0.1)
	dust.one_shot = true
	dust.explosiveness = 0.7
	dust.amount = 16
	dust.lifetime = 2.6
	dust.direction = Vector3.UP
	dust.spread = 180.0
	dust.flatness = 0.5
	dust.initial_velocity_min = 0.1
	dust.initial_velocity_max = 0.5
	dust.gravity = Vector3(0, -0.15, 0)
	dust.damping_min = 0.4
	dust.damping_max = 0.8
	dust.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	dust.emission_sphere_radius = radius * Look.K * 0.6
	dust.scale_amount_min = 2.0
	dust.scale_amount_max = 4.5
	var c := App.col("fx.dust", App.col("rock.wall", Color(0.4, 0.37, 0.33)))
	c.a = minf(c.a, 0.55)
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.2, 1.0])
	g.colors = PackedColorArray([Color(c, 0.0), c, Color(c, 0.0)])
	dust.color_ramp = g
	dust.mesh = Look.particle_mesh("smoke", 0.12)
	dust.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	level.add_child(dust)
	dust.emitting = true
	get_tree().create_timer(3.0).timeout.connect(dust.queue_free)


func _rock_chunk(d: RigidBody2D) -> void:
	d._vis.material_override = Look.material("rock")
	d._size *= 1.6


# ------------------------------------------------------------------ 3D rock in chunks

func rock_jobs() -> Array:
	## full rebuild (Level._rebuild_visuals): every chunk's slab and trims, as [csg, material, shadows, key]
	_gen += 1
	_chunk_nodes.clear()
	_pending.clear()
	var jobs := []
	for key in _chunk_keys(Rect2(Vector2.ZERO, level.size)):
		jobs.append_array(_chunk_jobs(key))
	return jobs


func own(key: Vector2i, mi: MeshInstance3D) -> void:
	if not _chunk_nodes.has(key):
		_chunk_nodes[key] = []
	_chunk_nodes[key].append(mi)


func _rebuild_chunks(keys: Array) -> void:
	if DisplayServer.get_name() == "headless" or not is_instance_valid(level._vis):
		return            # no renderer: bake_static_mesh would return null anyway
	if level._building:
		level._dirty = true      # a full rebuild is mid-flight with the old rock: run it again
		return
	if _busy:
		for k in keys:
			_pending[k] = true
		return
	_busy = true
	var gen := _gen
	var root: Node3D = level._vis
	var jobs := []
	for k in keys:
		jobs.append_array(_chunk_jobs(k))
	for j in jobs:
		j[0].visible = false
		root.add_child(j[0])
	await get_tree().process_frame     # CSG evaluates a frame late
	var fresh := {}
	for j in jobs:
		var csg: CSGShape3D = j[0]
		if gen == _gen and is_instance_valid(root):
			var mi := _bake(csg, j[1], j[2])
			if mi:
				root.add_child(mi)
				if not fresh.has(j[3]):
					fresh[j[3]] = []
				fresh[j[3]].append(mi)
		csg.queue_free()
	if gen == _gen:
		for k in keys:
			for old in _chunk_nodes.get(k, []):
				if is_instance_valid(old):
					old.queue_free()
			_chunk_nodes[k] = fresh.get(k, [])
	_busy = false
	if not _pending.is_empty():
		var more := _pending.keys()
		_pending.clear()
		_rebuild_chunks(more)


static func _bake(csg: CSGShape3D, mat: Material, shadows: bool) -> MeshInstance3D:
	var mesh := csg.bake_static_mesh()
	if mesh == null:
		return null
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _chunk_keys(r: Rect2) -> Array:
	var out := []
	var last := Vector2i(floori((level.size.x - 0.01) / CHUNK), floori((level.size.y - 0.01) / CHUNK))
	for y in range(maxi(0, floori(r.position.y / CHUNK)), mini(last.y, floori(r.end.y / CHUNK)) + 1):
		for x in range(maxi(0, floori(r.position.x / CHUNK)), mini(last.x, floori(r.end.x / CHUNK)) + 1):
			out.append(Vector2i(x, y))
	return out


func _trim_width() -> float:
	return float(App.style().get("trim", {}).get("width", 0.0))


func _chunk_jobs(key: Vector2i) -> Array:
	## the rock slab of one chunk (solids clipped to it) and its edge trim drawn from the solids' open
	## edges (sides facing air, not seams between solids), so a fresh crater gets a fresh trim
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	var rp := _rect_poly(rect)
	var rock: Dictionary = App.style().get("rock", {})
	var front := float(rock.get("front", 1.0))
	var back := float(rock.get("back", -1.0))
	var jobs := []
	var slab := CSGCombiner3D.new()
	for s in _query(rect):
		if solids[s].is_empty() or not _boxes[s].intersects(rect):
			continue
		for piece in Geometry2D.intersect_polygons(solids[s], rp):
			slab.add_child(_extrude(Look.plane_poly(piece), front, maxf(0.01, front - back)))
	if slab.get_child_count() == 0:
		slab.free()
		return jobs
	jobs.append([slab, Look.material("rock"), true, key])
	var trim: Dictionary = App.style().get("trim", {})
	var w := float(trim.get("width", 0.0))
	if w <= 0.0:
		return jobs
	var bands: Array[PackedVector2Array] = []
	for s in _query(rect.grow(w)):
		if solids[s].is_empty() or not _boxes[s].intersects(rect.grow(w)):
			continue
		for run in _open_runs(s):
			for b in Geometry2D.offset_polyline(run, w / 2.0, Geometry2D.JOIN_ROUND, Geometry2D.END_ROUND):
				if not Geometry2D.is_polygon_clockwise(b):      # outlines only; tiny holes just fill
					bands.append_array(Geometry2D.intersect_polygons(b, rp))
	if bands.is_empty():
		return jobs
	var depth := float(trim.get("depth", 0.03))
	for tz in trim.get("z", [front]):
		var c := CSGCombiner3D.new()
		for b in bands:
			c.add_child(_extrude(Look.plane_poly(b), float(tz) + depth, depth * 2.0))
		jobs.append([c, Look.material("trim"), false, key])
	return jobs


func _open_runs(s: int) -> Array[PackedVector2Array]:
	## polylines along the parts of a solid's outline that face open air inside the map
	var poly := solids[s]
	var n := poly.size()
	var pts: Array[Vector2] = []
	var open: Array[bool] = []
	var map_r := Rect2(Vector2.ZERO, level.size).grow(-0.5)
	for i in n:
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var k := maxi(1, ceili(a.distance_to(b) / SUB))
		var nrm := (b - a).orthogonal().normalized() * 2.0
		for j in k:
			var p0 := a.lerp(b, float(j) / k)
			var m := a.lerp(b, (j + 0.5) / k)
			var q := m + nrm
			if Geometry2D.is_point_in_polygon(q, poly):
				q = m - nrm
			pts.append(p0)
			open.append(map_r.has_point(q) and not Geometry2D.is_point_in_polygon(q, poly) and not _solid_at(q, s))
	var runs: Array[PackedVector2Array] = []
	var total := pts.size()
	var start := open.find(false)
	if start < 0:
		# all open (an island): two halves, so neither path closes on itself
		var half := total / 2
		runs.append(_path(pts, 0, half))
		runs.append(_path(pts, half, total - half))
		return runs
	var i := 0
	while i < total:
		var idx := (start + i) % total
		if open[idx]:
			var len := 0
			while i + len < total and open[(start + i + len) % total]:
				len += 1
			runs.append(_path(pts, idx, len))
			i += len
		else:
			i += 1
	return runs


static func _path(pts: Array[Vector2], from: int, count: int) -> PackedVector2Array:
	## `count` sub-segments starting at pts[from] (wrapping), as count+1 points
	var out := PackedVector2Array()
	for j in count + 1:
		out.append(pts[(from + j) % pts.size()])
	return out


static func _extrude(p: PackedVector2Array, z_front: float, depth: float) -> CSGPolygon3D:
	var s := CSGPolygon3D.new()
	s.polygon = p
	s.depth = depth
	s.position.z = z_front     # CSGPolygon3D extrudes from its origin toward -z
	return s


# ------------------------------------------------------------------ small geometry helpers

static func _q(p: Vector2) -> Vector2:
	return Vector2(roundf(p.x * QUANT) / QUANT, roundf(p.y * QUANT) / QUANT)


static func _rect_poly(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])


static func _box(p: PackedVector2Array) -> Rect2:
	if p.is_empty():
		return Rect2()
	var r := Rect2(p[0], Vector2.ZERO)
	for v in p:
		r = r.expand(v)
	return r


static func _area(p: PackedVector2Array) -> float:
	var a := 0.0
	var n := p.size()
	for i in n:
		a += p[i].cross(p[(i + 1) % n])
	return a * 0.5
