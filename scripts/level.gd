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
var pads: Array[Dictionary] = []   # {pos, width, home, kind, services, stock, stock_max}

## What landing on each kind of pad does. Maps pick a kind per pad; see App.validate_map.
const PAD_SERVICES := {
	"home": ["fuel", "repair"],       # a pilot's base (respawn point)
	"fuel": ["fuel", "repair"],       # neutral service pad
	"ammo": ["ammo"],                 # ammo crates: cannon rounds
	"missiles": ["missiles"],         # missile depot: limited stock that regrows
}
const PAD_KINDS := ["home", "fuel", "ammo", "missiles"]
const DEPOT_REGROW := 9.0           # seconds per missile restocked at a depot

var _racks := {}                     # pad index -> Array[Node3D] (one per missile in stock)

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
		var home := int(p.get("home", -1))
		var kind := str(p.get("kind", "home" if home >= 0 else "fuel"))
		var stock_max := int(p.get("stock", 3)) if kind == "missiles" else -1
		pads.append({"idx": pads.size(), "pos": Vector2(p["pos"][0], p["pos"][1]), "width": float(p.get("width", 110)), "home": home,
			"kind": kind, "services": PAD_SERVICES[kind].duplicate(), "stock": stock_max, "stock_max": stock_max, "regrow": 0.0})
	# older maps without supply pads: bases hand out ammo / missiles themselves (unlimited)
	for svc in ["ammo", "missiles"]:
		if not pads.any(func(p): return p["kind"] == svc):
			for p in pads:
				if p["kind"] in ["home", "fuel"]:
					p["services"].append(svc)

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
	_racks.clear()
	for idx in pads.size():
		var pad: Dictionary = pads[idx]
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
		var lm_key := _light_key(pad)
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
			ol.light_color = _pad_color(pad)
			ol.light_energy = energy
			ol.omni_range = 1.6
			ol.position = Vector3(0, 0.35, 0.4)
			n.add_child(ol)
		# supplies sit at the back of the pad, behind the play plane, so ships land in front of them
		var zb := back * 0.5 if back < -0.4 else -0.3
		if pad["kind"] == "ammo":
			for c in [Vector3(-0.32, 0.06, 0), Vector3(-0.32, 0.18, 0.02), Vector3(-0.15, 0.06, 0.05), Vector3(0.3, 0.06, -0.03)]:
				var crate := MeshInstance3D.new()
				crate.mesh = Look.mesh("crate")
				crate.material_override = Look.material("crate_ammo")
				crate.position = Vector3(c.x * w / 110.0, c.y, zb + c.z)
				crate.rotation.y = c.x * 0.6
				n.add_child(crate)
		elif pad["kind"] == "missiles":
			var rack: Array = []
			for i in pad["stock_max"]:
				var m := Node3D.new()
				m.position = Vector3((i - (pad["stock_max"] - 1) / 2.0) * 0.12, 0.13, zb)
				var body := MeshInstance3D.new()
				body.mesh = Look.mesh("missile")
				body.scale = Vector3(1.4, 1.4, 1.4)
				m.add_child(body)
				var fin := MeshInstance3D.new()
				fin.mesh = Look.mesh("missile_fin")
				fin.position.y = -0.1
				m.add_child(fin)
				n.add_child(m)
				rack.append(m)
			_racks[idx] = rack
			_show_stock(idx)
		if pad["kind"] != "home":
			var tag := Label3D.new()
			tag.text = {"fuel": "FUEL", "ammo": "AMMO", "missiles": "MISSILES"}[pad["kind"]]
			tag.font_size = 40
			tag.pixel_size = 0.0035
			tag.outline_size = 8
			tag.modulate = _pad_color(pad)
			tag.outline_modulate = Color(0, 0, 0, 0.6)
			tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			tag.position = Vector3(0, 0.55, zb)
			tag.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			n.add_child(tag)


func _light_key(pad: Dictionary) -> String:
	match pad["kind"]:
		"home": return "pad_home%d" % pad["home"] if pad["home"] >= 0 else "pad_neutral"
		"ammo", "missiles": return "pad_" + pad["kind"]
	return "pad_neutral"


func _pad_color(pad: Dictionary) -> Color:
	match pad["kind"]:
		"home": return App.ship_color(pad["home"]) if pad["home"] >= 0 else App.col("pad.neutral", Color.YELLOW)
		"ammo", "missiles": return App.col("pad." + pad["kind"], Color.ORANGE)
	return App.col("pad.neutral", Color.YELLOW)


func _show_stock(idx: int) -> void:
	var rack: Array = _racks.get(idx, [])
	for i in rack.size():
		if is_instance_valid(rack[i]):
			rack[i].visible = i < pads[idx]["stock"]


# ------------------------------------------------------------------ missile depots (host decides, peers mirror)

func set_stock(idx: int, n: int) -> void:
	if idx < 0 or idx >= pads.size():
		return
	pads[idx]["stock"] = n
	_show_stock(idx)


func take_missile(pad: Dictionary) -> bool:
	## host: hand one missile out of a depot; unlimited where stock is -1
	if pad["stock"] < 0:
		return true
	if pad["stock"] == 0:
		return false
	set_stock(pad["idx"], pad["stock"] - 1)
	return true


func regrow_depots(delta: float) -> Array:
	## host: restock depots over time; returns indices whose stock changed
	var changed := []
	for i in pads.size():
		var p: Dictionary = pads[i]
		if p["stock_max"] < 0 or p["stock"] >= p["stock_max"]:
			p["regrow"] = 0.0
			continue
		p["regrow"] += delta
		if p["regrow"] >= DEPOT_REGROW:
			p["regrow"] = 0.0
			set_stock(i, p["stock"] + 1)
			changed.append(i)
	return changed


func reset_depots() -> Array:
	## new match: every depot back to full; returns indices whose stock changed
	var changed := []
	for i in pads.size():
		var p: Dictionary = pads[i]
		p["regrow"] = 0.0
		if p["stock_max"] >= 0 and p["stock"] != p["stock_max"]:
			set_stock(i, p["stock_max"])
			changed.append(i)
	return changed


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

func solid_polys() -> Array[PackedVector2Array]:
	## the cave's rock in map px (minimap)
	return _polys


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
