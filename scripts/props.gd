class_name Props
extends Node3D
## Cave set dressing: purely cosmetic 3D props along the cave outlines (glowing mushrooms, grass,
## crystals, hanging vines...) and soft light shafts behind the play plane. Built by Level from the
## style's optional `props` block; a style without one gets nothing. No collision, no effect on the sim.
##
## Prior art (what we took):
##  - Ori and the Blind Forest / Will of the Wisps (Moon Studios): layered depth, dark foreground,
##    luminous mid and back layers, glowing flora everywhere that sways and reacts. The reviews also
##    note how easily the hero gets lost among glowing things, so props stay small, sit mostly
##    BEHIND the play plane and keep their glow to accents.
##  - Scatter / foliage tools (Godot's MultiMeshInstance3D "Populate surface", ProtonScatter): one
##    MultiMesh per prop kind, per-instance custom data for phase and tint, wind sway in the vertex
##    shader (shaders/prop.gdshader), meshes generated once with SurfaceTool.
##
## Placement is deterministic (RandomNumberGenerator seeded from the map and style ids), so every
## peer and every run dress the cave the same way. Spots come from the map's `edges`; the air side is
## found with Breakable.is_rock, so props never sit where rock has been carved. Props skip pads,
## crates, turrets, gates, the cargo pod and hazard zones. Game.carve -> Breakable._after_carve ->
## Level.props_carved hides the props in (and hanging off) a fresh crater.
##
## Style data (all optional; see styles/luminara.json):
##   "props": { "spacing": px between candidate spots, "low": share kept on quality low,
##              "max_lights": cap on prop lights (quality high only), "sway": wind amount,
##              "kinds": [ { "shape": grass|mushroom|crystal|lantern|vine|strand|moss,
##                           "on": ["floor", "wall", "ceiling"], "chance": 0..1, "size": [min, max] m,
##                           "z": [min, max] m (play plane is 0, camera at +z), "upright": 0..1,
##                           "cluster": n, "spread": px, "body": col, "tip": col, "glow": col,
##                           "emission": e, "tip_glow": e, "sway": f, "light": energy,
##                           "light_every": n, "light_range": m } ],
##              "shafts": { "count": per million px² of map, "color": col, "alpha": a,
##                          "width": [min, max] px, "length": px, "z": m, "angle": deg } }

const PROP_SHADER := preload("res://shaders/prop.gdshader")
const SHAFT_SHADER := preload("res://shaders/shaft.gdshader")

const KEEP_PAD := 34.0       # px clear past each end of a pad
const KEEP_THING := 56.0     # px clear around crates, turrets, gate switches, the pod

var level: Node2D
## per kind: {mm: MultiMesh, anchors: PackedVector2Array (rock-side point), normals, lights: {i: light}}
var _sets: Array = []
var hidden := 0              # props removed by carves (tests)
static var _mesh_cache := {}


func build(lv: Node2D, cfg: Dictionary) -> void:
	level = lv
	name = "Props"
	var kinds: Array = cfg.get("kinds", [])
	var hq := Look.high_quality()
	var keep_low := float(cfg.get("low", 0.5))
	var spacing := maxf(6.0, float(cfg.get("spacing", 24.0)))
	var max_lights := int(cfg.get("max_lights", 12)) if hq else 0
	var rock: Dictionary = App.style().get("rock", {})
	var front := float(rock.get("front", 1.0))
	var back := float(rock.get("back", -1.0))

	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%s|%s" % [level.data.get("id", ""), App.style().get("id", "")])
	var spots := _spots(spacing, rng)
	var per_kind: Array = []          # kind index -> Array of [Transform3D, Color, anchor, normal]
	for k in kinds:
		per_kind.append([])
	for s in spots:
		var p: Vector2 = s[0]
		var n: Vector2 = s[1]
		var side := "floor" if -n.y > 0.55 else ("ceiling" if -n.y < -0.55 else "wall")
		for ki in kinds.size():
			var K: Dictionary = kinds[ki]
			var roll := rng.randf()
			var keep_roll := rng.randf()
			if not (side in K.get("on", ["floor"])) or roll >= float(K.get("chance", 0.2)):
				continue
			if not hq and keep_roll >= keep_low:
				continue
			var cluster := maxi(1, int(K.get("cluster", 1)))
			var spread := float(K.get("spread", 14.0))
			var sz: Array = K.get("size", [0.1, 0.2])
			var zr: Array = K.get("z", [back, front])
			var z0 := clampf(float(zr[0]), back, front)
			var z1 := clampf(float(zr[1]), back, front)
			var z := rng.randf_range(z0, z1)
			var tangent := Vector2(-n.y, n.x)
			for c in cluster:
				var off := 0.0 if c == 0 else rng.randf_range(-spread, spread)
				var a := p + tangent * off
				var size := rng.randf_range(float(sz[0]), float(sz[1])) * (1.0 if c == 0 else rng.randf_range(0.5, 0.85))
				var zc := clampf(z + (0.0 if c == 0 else rng.randf_range(-0.12, 0.12)), z0, z1)
				var xf := _xform(K, a, n, side, zc, size, rng)
				var custom := Color(rng.randf(), rng.randf(), 0.0, 0.0)
				per_kind[ki].append([xf, custom, a, n])

	var lights := 0
	for ki in kinds.size():
		var K: Dictionary = kinds[ki]
		var items: Array = per_kind[ki]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh(str(K.get("shape", "grass")))
		mm.instance_count = items.size()
		var anchors := PackedVector2Array()
		var normals := PackedVector2Array()
		for i in items.size():
			mm.set_instance_transform(i, items[i][0])
			mm.set_instance_custom_data(i, items[i][1])
			anchors.append(items[i][2])
			normals.append(items[i][3])
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Props_%s_%d" % [K.get("shape", "grass"), ki]
		mmi.multimesh = mm
		mmi.material_override = _material(K, cfg)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
		var set := {"mm": mm, "anchors": anchors, "normals": normals, "lights": {}}
		var le := float(K.get("light", 0.0))
		var every := maxi(1, int(K.get("light_every", 6)))
		if le > 0.0:
			for i in range(0, items.size(), every):
				if lights >= max_lights:
					break
				var ol := OmniLight3D.new()
				ol.light_color = _c(K.get("glow", "#ffffff"), Color.WHITE)
				ol.light_energy = le
				ol.omni_range = float(K.get("light_range", 0.8))
				ol.shadow_enabled = false
				ol.light_volumetric_fog_energy = 0.0
				var xf: Transform3D = items[i][0]
				ol.position = xf.origin + xf.basis.y * 0.6 + Vector3(0, 0, 0.15)
				add_child(ol)
				set["lights"][i] = ol
				lights += 1
		_sets.append(set)

	_build_shafts(cfg.get("shafts", {}), rng, hq)


func count() -> int:
	var n := 0
	for s in _sets:
		n += s["anchors"].size()
	return n


func carved(pos: Vector2, radius: float) -> void:
	## a fresh crater (Breakable._after_carve): hide props whose rock is gone, or that hung in the blast
	var r := radius + 24.0
	for s in _sets:
		var mm: MultiMesh = s["mm"]
		var anchors: PackedVector2Array = s["anchors"]
		var normals: PackedVector2Array = s["normals"]
		for i in anchors.size():
			var a := anchors[i]
			if a.x == INF or a.distance_to(pos) > r:
				continue
			if a.distance_to(pos) < radius * 0.8 or not _on_rock(a, normals[i]):
				var xf := mm.get_instance_transform(i)
				mm.set_instance_transform(i, Transform3D(Basis().scaled(Vector3.ZERO), xf.origin))
				anchors[i] = Vector2(INF, INF)
				hidden += 1
				var l: Node = s["lights"].get(i)
				if l and is_instance_valid(l):
					l.queue_free()
		s["anchors"] = anchors


# ------------------------------------------------------------------ placement

func _spots(spacing: float, rng: RandomNumberGenerator) -> Array:
	## [point on the outline, unit normal toward air] every ~spacing px along every map edge
	var out := []
	for e in level.data.get("edges", []):
		var flat: Array = e.get("points", [])
		var pts := PackedVector2Array()
		for i in range(0, flat.size() - 1, 2):
			pts.append(Vector2(flat[i], flat[i + 1]))
		if pts.size() < 2:
			continue
		if e.get("closed", true):
			pts.append(pts[0])
		var carry := rng.randf() * spacing
		for i in pts.size() - 1:
			var a := pts[i]
			var b := pts[i + 1]
			var L := a.distance_to(b)
			if L < 0.5:
				continue
			var t := (b - a) / L
			var d := carry
			while d < L:
				var p := a + t * d
				var n := t.orthogonal()
				var air_plus := not _rock(p + n * 6.0)
				var air_minus := not _rock(p - n * 6.0)
				if air_plus != air_minus:
					if air_minus:
						n = -n
					if not _excluded(p, n):
						out.append([p, n])
				d += spacing * rng.randf_range(0.6, 1.4)
			carry = d - L
	return out


func _rock(p: Vector2) -> bool:
	if not Rect2(Vector2.ZERO, level.size).has_point(p):
		return true
	return level.breakable.is_rock(p)


func _on_rock(a: Vector2, n: Vector2) -> bool:
	return _rock(a - n * 5.0) and not _rock(a + n * 5.0)


func _excluded(p: Vector2, n: Vector2) -> bool:
	for pad in level.pads:
		var pp: Vector2 = pad["pos"]
		var hw: float = pad["width"] / 2.0 + KEEP_PAD
		if absf(p.x - pp.x) < hw and p.y > pp.y - 140.0 and p.y < pp.y + 60.0:
			return true
	for c in level.crates:
		if p.distance_to(c["pos"]) < KEEP_THING:
			return true
	var hz: Node = level.hazards
	if hz:
		for t in hz.turrets:
			if p.distance_to(t["pos"]) < KEEP_THING * 1.5:
				return true
		for g in hz.gates:
			if p.distance_to(g["switch"]) < KEEP_THING:
				return true
			if Geometry2D.get_closest_point_to_segment(p, g["a"], g["b"]).distance_to(p) < KEEP_THING:
				return true
		var q := p + n * 10.0
		for z in hz.zones:
			if Geometry2D.is_point_in_polygon(q, z["poly"]) or Geometry2D.is_point_in_polygon(p, z["poly"]):
				return true
	var pod = level.data.get("pod")
	if pod is Dictionary and App._num_pair(pod.get("pos")):
		if p.distance_to(Vector2(pod["pos"][0], pod["pos"][1])) < KEEP_THING * 1.5:
			return true
	return false


func _xform(K: Dictionary, a: Vector2, n: Vector2, side: String, z: float, size: float, rng: RandomNumberGenerator) -> Transform3D:
	var n3 := Vector3(n.x, -n.y, 0.0)
	var hang := str(K.get("shape", "")) in ["vine", "strand"]
	var up: Vector3
	var origin := Look.to3(a, z)
	if hang:
		up = Vector3.UP                        # hanging meshes run down -y from their root
		origin = Look.to3(a - n * 3.0, z)      # root a little inside the rock
	else:
		up = n3.lerp(Vector3.UP, float(K.get("upright", 0.5)) if side != "ceiling" else 0.0).normalized()
		origin = Look.to3(a - n * 1.5, z)      # sink the base a hair so it doesn't float
	var fwd := Vector3.BACK - up * up.dot(Vector3.BACK)
	if fwd.length() < 0.01:
		fwd = Vector3.RIGHT
	fwd = fwd.normalized()
	var right := up.cross(fwd).normalized()
	var basis := Basis(right, up, fwd).rotated(up, rng.randf_range(-PI, PI)) if not hang \
		else Basis().rotated(Vector3.UP, rng.randf_range(-PI, PI))
	return Transform3D(basis.scaled(Vector3.ONE * size), origin)


# ------------------------------------------------------------------ light shafts

func _build_shafts(cfg: Dictionary, rng: RandomNumberGenerator, hq: bool) -> void:
	if cfg.is_empty():
		return
	var area: float = level.size.x * level.size.y / 1.0e6
	var n := roundi(float(cfg.get("count", 1.0)) * area * (1.0 if hq else 0.5))
	var wr: Array = cfg.get("width", [80, 180])
	var length := float(cfg.get("length", 1400.0))
	var z := float(cfg.get("z", -1.3))
	var ang := deg_to_rad(float(cfg.get("angle", 15.0)))
	var mat := ShaderMaterial.new()
	mat.shader = SHAFT_SHADER
	mat.set_shader_parameter("color", _c(cfg.get("color", "#ffffff"), Color.WHITE))
	mat.set_shader_parameter("alpha", float(cfg.get("alpha", 0.1)))
	var tries := 0
	while n > 0 and tries < 200:
		tries += 1
		var p := Vector2(rng.randf() * level.size.x, rng.randf() * level.size.y)
		var w := rng.randf_range(float(wr[0]), float(wr[1]))
		var a := ang + rng.randf_range(-0.08, 0.08)
		var ph := rng.randf()
		if _rock(p):
			continue
		n -= 1
		var q := MeshInstance3D.new()
		var qm := QuadMesh.new()
		qm.size = Vector2(w, length * rng.randf_range(0.7, 1.2)) * Look.K
		q.mesh = qm
		q.material_override = mat
		q.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		q.position = Look.to3(p, z)
		q.rotation.z = a
		q.set_instance_shader_parameter("phase", ph)
		q.name = "Shaft"
		add_child(q)


# ------------------------------------------------------------------ materials

static func _c(v, fb: Color) -> Color:
	return Color.from_string(str(v), fb)


func _material(K: Dictionary, cfg: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = PROP_SHADER
	var body := _c(K.get("body", "#406040"), Color.GRAY)
	m.set_shader_parameter("body", body)
	m.set_shader_parameter("tip", _c(K.get("tip", K.get("body", "#406040")), body))
	m.set_shader_parameter("glow", _c(K.get("glow", "#ffffff"), Color.WHITE))
	m.set_shader_parameter("emission", float(K.get("emission", 0.0)))
	m.set_shader_parameter("tip_glow", float(K.get("tip_glow", 0.0)))
	m.set_shader_parameter("sway", float(K.get("sway", 1.0)) * float(cfg.get("sway", 0.05)))
	m.set_shader_parameter("rough", float(K.get("roughness", 0.7)))
	return m


# ------------------------------------------------------------------ meshes (unit height, built once)
# Vertex colour: r = height along the prop (0 base .. 1 tip, for the body->tip gradient),
# g = glow mask (0..1). Upright props grow along +y from the origin, hanging ones along -y.

static func mesh(shape: String) -> Mesh:
	if _mesh_cache.has(shape):
		return _mesh_cache[shape]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var r := RandomNumberGenerator.new()
	r.seed = hash(shape)
	match shape:
		"grass":
			for i in 7:
				var ang := TAU * i / 7.0 + r.randf_range(-0.3, 0.3)
				var lean := Vector3(cos(ang), 0, sin(ang)) * r.randf_range(0.15, 0.45)
				_blade(st, Vector3(cos(ang), 0, sin(ang)) * 0.06, lean, r.randf_range(0.6, 1.0), 0.07)
		"mushroom":
			_tube(st, Vector3.ZERO, Vector3(0.04, 0.62, 0), 0.07, 0.05, 6, 0.0, 0.5, 0.0, 0.0)
			_dome(st, Vector3(0.04, 0.58, 0), 0.34, 0.22, 10, 0.7, 1.0)
			# a smaller companion on the same stalk base
			_tube(st, Vector3(0.12, 0, 0.05), Vector3(0.2, 0.34, 0.08), 0.04, 0.03, 6, 0.0, 0.4, 0.0, 0.0)
			_dome(st, Vector3(0.2, 0.32, 0.08), 0.17, 0.11, 8, 0.7, 1.0)
		"crystal":
			_shard(st, Vector3.ZERO, Vector3(0, 1, 0), 0.13)
			_shard(st, Vector3(0.08, 0, 0.03), Vector3(0.35, 0.62, 0.1).normalized() * 0.65, 0.08)
			_shard(st, Vector3(-0.07, 0, -0.02), Vector3(-0.3, 0.55, -0.15).normalized() * 0.5, 0.07)
		"lantern":
			var prev := Vector3.ZERO
			for i in 6:
				var t := (i + 1) / 6.0
				var pt := Vector3(sin(t * 1.4) * 0.18, t * 0.9, 0)
				_tube(st, prev, pt, 0.025 * (1.0 - t * 0.5), 0.025 * (1.0 - (t + 1.0 / 6.0) * 0.5), 5, t - 1.0 / 6.0, t, 0.0, 0.0)
				prev = pt
			_ball(st, prev + Vector3(0, 0.02, 0), 0.1, 8, 1.0, 1.0)
			_blade(st, Vector3.ZERO, Vector3(0.3, 0, 0.1), 0.3, 0.09)
			_blade(st, Vector3.ZERO, Vector3(-0.3, 0, -0.1), 0.25, 0.09)
		"vine", "strand":
			var leaves := shape == "vine"
			var prev := Vector3.ZERO
			for i in 10:
				var t := (i + 1) / 10.0
				var pt := Vector3(sin(t * 7.0) * 0.03, -t, cos(t * 5.0) * 0.02)
				_tube(st, prev, pt, 0.018 if leaves else 0.008, 0.014 if leaves else 0.008, 4, t - 0.1, t, 0.0, 0.0)
				if leaves and i % 2 == 1:
					var side := 1.0 if i % 4 == 1 else -1.0
					_leaf(st, pt, Vector3(side * 0.12, 0.05, 0.02), t)
				prev = pt
			_ball(st, prev - Vector3(0, 0.03, 0), 0.05 if leaves else 0.04, 6, 1.0, 1.0)
		"moss":
			for i in 5:
				var c := Vector3(r.randf_range(-0.35, 0.35), 0, r.randf_range(-0.3, 0.3))
				_dome(st, c, r.randf_range(0.18, 0.3), r.randf_range(0.08, 0.16), 7, 0.6, 0.35)
		_:
			_shard(st, Vector3.ZERO, Vector3.UP, 0.1)
	st.generate_normals()
	var m := st.commit()
	_mesh_cache[shape] = m
	return m


static func _v(st: SurfaceTool, p: Vector3, h: float, g: float) -> void:
	st.set_color(Color(h, g, 0.0, 1.0))
	st.add_vertex(p)


static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, ha: float, hb: float, hc: float, g: float) -> void:
	_v(st, a, ha, g); _v(st, b, hb, g); _v(st, c, hc, g)


static func _blade(st: SurfaceTool, base: Vector3, lean: Vector3, h: float, w: float) -> void:
	## a tapered, bending blade (3 segments), its flat side toward the camera-ish
	var side := Vector3(-lean.z, 0, lean.x).normalized() if lean.length() > 0.001 else Vector3.RIGHT
	side = (side + Vector3(1, 0, 0) * 0.6).normalized()
	var pts: Array[Vector3] = []
	var ws: Array[float] = []
	for i in 4:
		var t := i / 3.0
		pts.append(base + lean * t * t + Vector3(0, h * t, 0))
		ws.append(w * (1.0 - t * 0.95) * 0.5)
	for i in 3:
		var t0 := i / 3.0
		var t1 := (i + 1) / 3.0
		var a0 := pts[i] - side * ws[i]
		var b0 := pts[i] + side * ws[i]
		var a1 := pts[i + 1] - side * ws[i + 1]
		var b1 := pts[i + 1] + side * ws[i + 1]
		var g0 := t0 * t0 * t0
		var g1 := t1 * t1 * t1
		_v(st, a0, t0, g0); _v(st, b0, t0, g0); _v(st, a1, t1, g1)
		_v(st, b0, t0, g0); _v(st, b1, t1, g1); _v(st, a1, t1, g1)


static func _leaf(st: SurfaceTool, at: Vector3, dir: Vector3, h: float) -> void:
	var mid := at + dir * 0.5
	var w := Vector3(0, 0.035, 0.0)
	_tri(st, at, mid + w, at + dir, h, h, h, 0.0)
	_tri(st, at, at + dir, mid - w, h, h, h, 0.0)


static func _tube(st: SurfaceTool, a: Vector3, b: Vector3, ra: float, rb: float, sides: int, ha: float, hb: float, ga: float, gb: float) -> void:
	var ax := (b - a).normalized()
	var u := ax.cross(Vector3.BACK if absf(ax.z) < 0.9 else Vector3.RIGHT).normalized()
	var v := ax.cross(u)
	for i in sides:
		var a0 := TAU * i / sides
		var a1 := TAU * (i + 1) / sides
		var d0 := u * cos(a0) + v * sin(a0)
		var d1 := u * cos(a1) + v * sin(a1)
		_v(st, a + d0 * ra, ha, ga); _v(st, b + d0 * rb, hb, gb); _v(st, a + d1 * ra, ha, ga)
		_v(st, a + d1 * ra, ha, ga); _v(st, b + d0 * rb, hb, gb); _v(st, b + d1 * rb, hb, gb)


static func _dome(st: SurfaceTool, c: Vector3, rad: float, h: float, sides: int, hgt: float, g: float) -> void:
	## a mushroom cap: a squashed half ellipsoid plus its underside (the gills glow brightest)
	var rings := 3
	for j in rings:
		var p0 := PI / 2.0 * j / rings
		var p1 := PI / 2.0 * (j + 1) / rings
		for i in sides:
			var a0 := TAU * i / sides
			var a1 := TAU * (i + 1) / sides
			var q := func(p: float, a: float) -> Vector3: return c + Vector3(cos(a) * cos(p) * rad, sin(p) * h, sin(a) * cos(p) * rad)
			var x00: Vector3 = q.call(p0, a0)
			var x01: Vector3 = q.call(p0, a1)
			var x10: Vector3 = q.call(p1, a0)
			var x11: Vector3 = q.call(p1, a1)
			_tri(st, x00, x10, x01, hgt, 1.0, hgt, g * 0.8)
			_tri(st, x01, x10, x11, hgt, 1.0, 1.0, g * 0.8)
	for i in sides:
		var a0 := TAU * i / sides
		var a1 := TAU * (i + 1) / sides
		_tri(st, c - Vector3(0, h * 0.15, 0), c + Vector3(cos(a1) * rad, 0, sin(a1) * rad), c + Vector3(cos(a0) * rad, 0, sin(a0) * rad), hgt, hgt, hgt, g)


static func _ball(st: SurfaceTool, c: Vector3, rad: float, sides: int, hgt: float, g: float) -> void:
	var rings := 4
	for j in rings:
		var p0 := -PI / 2.0 + PI * j / rings
		var p1 := -PI / 2.0 + PI * (j + 1) / rings
		for i in sides:
			var a0 := TAU * i / sides
			var a1 := TAU * (i + 1) / sides
			var q := func(p: float, a: float) -> Vector3: return c + Vector3(cos(a) * cos(p), sin(p), sin(a) * cos(p)) * rad
			_tri(st, q.call(p0, a0), q.call(p1, a0), q.call(p0, a1), hgt, hgt, hgt, g)
			_tri(st, q.call(p0, a1), q.call(p1, a0), q.call(p1, a1), hgt, hgt, hgt, g)


static func _shard(st: SurfaceTool, base: Vector3, axis: Vector3, rad: float) -> void:
	## hexagonal crystal: a prism, then a point; glows more toward the tip
	var h := axis.length()
	var ax := axis / h
	var u := ax.cross(Vector3.BACK if absf(ax.z) < 0.9 else Vector3.RIGHT).normalized()
	var v := ax.cross(u)
	var top := base + axis * 0.72
	var tip := base + axis
	for i in 6:
		var a0 := TAU * i / 6.0
		var a1 := TAU * (i + 1) / 6.0
		var d0 := u * cos(a0) + v * sin(a0)
		var d1 := u * cos(a1) + v * sin(a1)
		var hb := h * 0.0
		var ht := h * 0.72
		_v(st, base + d0 * rad, hb, 0.35); _v(st, top + d0 * rad * 0.9, ht, 0.8); _v(st, base + d1 * rad, hb, 0.35)
		_v(st, base + d1 * rad, hb, 0.35); _v(st, top + d0 * rad * 0.9, ht, 0.8); _v(st, top + d1 * rad * 0.9, ht, 0.8)
		_v(st, top + d0 * rad * 0.9, ht, 0.8); _v(st, tip, h, 1.0); _v(st, top + d1 * rad * 0.9, ht, 0.8)
