extends Node2D
## Builds a playable level from map JSON (format cavern-map/1).
## Physics (2D, unchanged gameplay): StaticBody2D + CollisionPolygon2D.
## Visuals (2.5D): the hole-free solids are extruded into a slab of rock with the engine's
## CSG (Manifold) and baked to one mesh; style-defined parallax layers are the same solids
## grown with Geometry2D.offset_polygon (Clipper2) and pushed back in depth; edge trims are
## Geometry2D.offset_polyline bands around the cave outlines.

const LAYER_TERRAIN := 1

var data: Dictionary
var size := Vector2(2000, 1500)
var pads: Array[Dictionary] = []   # {pos: Vector2, width: float, home: int}

var _polys: Array[PackedVector2Array] = []   # solids in px
var _vis: Node3D
var _building := false
var _dirty := false


func build(map: Dictionary) -> void:
	data = map
	size = Vector2(map["size"][0], map["size"][1])

	var body := StaticBody2D.new()
	body.name = "Terrain"
	body.collision_layer = LAYER_TERRAIN
	body.collision_mask = 0
	body.physics_material_override = PhysicsMaterial.new()
	body.physics_material_override.bounce = 0.25
	body.physics_material_override.friction = 0.6
	add_child(body)

	for flat in map["solids"]:
		var pts := _to_points(flat)
		if pts.size() < 3:
			continue
		var cp := CollisionPolygon2D.new()
		cp.polygon = pts
		cp.build_mode = CollisionPolygon2D.BUILD_SOLIDS
		body.add_child(cp)
		_polys.append(pts)

	for p in map["pads"]:
		pads.append({"pos": Vector2(p["pos"][0], p["pos"][1]), "width": float(p.get("width", 110)), "home": int(p.get("home", -1))})

	App.style_changed.connect(_rebuild_visuals)
	_rebuild_visuals()


# ------------------------------------------------------------------ 2.5D visuals

func _rebuild_visuals() -> void:
	# geometry depends on the style (depths, layers, trims), so rebuild it; coalesce bursts
	if _building:
		_dirty = true
		return
	_building = true
	var root := Node3D.new()
	root.name = "Visual"
	add_child(root)

	var rock: Dictionary = App.style().get("rock", {})
	var front := float(rock.get("front", 1.0))
	var back := float(rock.get("back", -1.0))
	var jobs: Array = []   # [csg_root, material, cast_shadows]
	jobs.append([_slab(_plane_polys(_polys), front, back), Look.material("rock"), true])

	var layers: Array = App.style().get("layers", [])
	for i in layers.size():
		var L: Dictionary = layers[i]
		var grown := _grow(_polys, float(L.get("grow", 0.0)))
		var z := float(L.get("z", -2.0))
		jobs.append([_slab(_plane_polys(grown), z, z - float(L.get("depth", 0.5))), Look.material("layer%d" % i), L.get("shadows", false)])

	var trim: Dictionary = App.style().get("trim", {})
	if float(trim.get("width", 0.0)) > 0.0:
		for tz in trim.get("z", [front]):
			jobs.append([_trim(float(trim["width"]), float(tz), float(trim.get("depth", 0.03))), Look.material("trim"), false])

	for j in jobs:
		root.add_child(j[0])
	# CSG evaluates on the next frame; then bake each to a static mesh and drop the CSG tree
	await get_tree().process_frame
	if not is_instance_valid(root):
		return
	for j in jobs:
		var csg: CSGShape3D = j[0]
		var mesh := csg.bake_static_mesh()
		csg.queue_free()
		if mesh == null:
			continue   # headless (no renderer): nothing to show anyway
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = j[1]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if j[2] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mi)

	_build_pads(root, front, back)

	if _vis:
		_vis.queue_free()
	_vis = root
	_building = false
	if _dirty:
		_dirty = false
		_rebuild_visuals()


func _slab(polys: Array, z_front: float, z_back: float) -> CSGCombiner3D:
	var c := CSGCombiner3D.new()
	for p in polys:
		var s := CSGPolygon3D.new()
		s.polygon = p
		s.depth = maxf(0.01, z_front - z_back)
		s.position.z = z_front     # CSGPolygon3D extrudes from its origin toward -z
		c.add_child(s)
	return c


func _trim(width_px: float, z: float, depth: float) -> CSGCombiner3D:
	## a band of the given width centred on every cave outline, as solid geometry
	var c := CSGCombiner3D.new()
	var holes: Array[PackedVector2Array] = []
	for e in data.get("edges", []):
		var pts := _to_points(e["points"])
		if pts.size() < 2:
			continue
		if e.get("closed", true):
			pts.append(pts[0])
		var bands := Geometry2D.offset_polyline(pts, width_px / 2.0, Geometry2D.JOIN_ROUND, Geometry2D.END_JOINED if e.get("closed", true) else Geometry2D.END_ROUND)
		for b in bands:
			if _inside_any(b, bands):
				holes.append(b)
			else:
				c.add_child(_extrude(Look.plane_poly(b), z + depth, depth * 2.0, CSGShape3D.OPERATION_UNION))
	for h in holes:
		c.add_child(_extrude(Look.plane_poly(h), z + depth + 0.01, depth * 2.0 + 0.02, CSGShape3D.OPERATION_SUBTRACTION))
	return c


func _extrude(p: PackedVector2Array, z_front: float, depth: float, op: int) -> CSGPolygon3D:
	var s := CSGPolygon3D.new()
	s.polygon = p
	s.depth = depth
	s.position.z = z_front
	s.operation = op
	return s


func _build_pads(root: Node3D, front: float, back: float) -> void:
	for pad in pads:
		var w: float = pad["width"]
		var n := Node3D.new()
		n.position = Look.to3(pad["pos"])
		root.add_child(n)
		var top := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(w * Look.K, 0.07, front - back + 0.1)
		top.mesh = bm
		top.material_override = Look.material("pad")
		top.position = Vector3(0, -0.035, (front + back) / 2.0)
		n.add_child(top)
		var lights := 5
		var lm_key := "pad_home%d" % pad["home"] if pad["home"] >= 0 else "pad_neutral"
		for i in lights:
			var li := MeshInstance3D.new()
			var lb := BoxMesh.new()
			lb.size = Vector3(w * Look.K / lights * 0.55, 0.025, 0.06)
			li.mesh = lb
			li.material_override = Look.material(lm_key)
			li.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			li.position = Vector3((-w / 2 + (i + 0.5) * w / lights) * Look.K, -0.02, front + 0.07)
			n.add_child(li)
		var energy := App.num("pad.light", 0.0)
		if energy > 0.0:
			var ol := OmniLight3D.new()
			ol.light_color = App.ship_color(pad["home"]) if pad["home"] >= 0 else App.col("pad.neutral", Color.YELLOW)
			ol.light_energy = energy
			ol.omni_range = 1.6
			ol.position = Vector3(0, 0.35, 0.4)
			n.add_child(ol)


static func _grow(polys: Array[PackedVector2Array], delta_px: float) -> Array[PackedVector2Array]:
	if delta_px == 0.0:
		return polys
	var out: Array[PackedVector2Array] = []
	for p in polys:
		for q in Geometry2D.offset_polygon(p, delta_px, Geometry2D.JOIN_ROUND):
			if not Geometry2D.is_polygon_clockwise(q) == Geometry2D.is_polygon_clockwise(p):
				continue   # a hole produced by the offset: rock pieces are hole-free, skip
			out.append(q)
	return out


static func _plane_polys(polys: Array[PackedVector2Array]) -> Array:
	var out := []
	for p in polys:
		out.append(Look.plane_poly(p))
	return out


static func _inside_any(p: PackedVector2Array, others: Array) -> bool:
	for o in others:
		if o != p and Geometry2D.is_point_in_polygon(p[0], o):
			return true
	return false


# ------------------------------------------------------------------ queries

func home_pad(slot: int) -> Dictionary:
	for p in pads:
		if p["home"] == slot:
			return p
	var homes := pads.filter(func(p): return p["home"] >= 0)
	if homes.is_empty():
		homes = pads
	return homes[slot % homes.size()]


func pad_under(pos: Vector2, half_width: float) -> Dictionary:
	for p in pads:
		var pp: Vector2 = p["pos"]
		if absf(pos.x - pp.x) < p["width"] / 2 - half_width * 0.5 and pos.y < pp.y and pp.y - pos.y < 24:
			return p
	return {}


static func _to_points(flat: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(0, flat.size() - 1, 2):
		out.append(Vector2(flat[i], flat[i + 1]))
	return out
