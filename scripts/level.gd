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
var _bobbers: Array = []             # [node, base_y, phase]: pad badges
var _beacons: Array = []             # pulsing beacon bulbs

## Pickups lying in the cave: fly through one to take it (the host decides, see Game).
const CRATE_KINDS := ["parachute", "shield", "ammo", "missiles", "mines", "spread", "laser", "bomb", "mystery"]   # = App.CRATE_KINDS
const CRATE_SIZE := 30.0             # px
var crates: Array[Dictionary] = []   # {idx, pos (bottom centre), kind, respawn, present, t}
var _crate_nodes := {}               # idx -> Node3D
var _crate_areas := {}               # idx -> Area2D

var hazards: Node2D                  # environment: zones, turrets, gates (hazards.gd)

var _polys: Array[PackedVector2Array] = []   # solids in px
var foreground := true               # false: skip style layers in front of the play plane (menu preview:
                                     # a free-roaming camera sees them as big black blocks)
var _vis: Node3D
var _building := false
var _dirty := false

## destructible rock (scripts/breakable.gd): carving, its collision and 3D chunks; see Game.carve
const BreakableScript := preload("res://scripts/breakable.gd")
var breakable: Node
var terrain_rev := 0                 # bumps on every carve (the minimap redraws on change)
var _cps: Array = []                 # CollisionPolygon2D per solid, same order as _polys
var props: Props                     # cave set dressing of the current style, or null (scripts/props.gd)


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
		_cps.append(cp)
	breakable = BreakableScript.new()
	breakable.name = "Breakable"
	add_child(breakable)
	breakable.setup(self, body, _polys, _cps, map)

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

	for c in map.get("crates", []):
		add_crate(c)

	# water / wind / lava zones, turrets and gates (optional map fields): see hazards.gd
	hazards = preload("res://scripts/hazards.gd").new()
	hazards.name = "Hazards"
	add_child(hazards)
	hazards.build(map, self)

	App.style_changed.connect(_rebuild_visuals)
	_rebuild_visuals()


func add_crate(c: Dictionary) -> int:
	## a pickup resting on the rock at pos (bottom centre); an Area2D finds ships touching it
	var idx := crates.size()
	var pos := Vector2(c["pos"][0], c["pos"][1])
	crates.append({"idx": idx, "pos": pos, "kind": str(c.get("kind", "shield")),
		"respawn": float(c.get("respawn", 20.0)), "present": true, "t": 0.0})
	var area := Area2D.new()
	area.collision_layer = 0
	area.collision_mask = 2          # ships (Ship.LAYER_SHIP)
	area.monitorable = false
	area.position = pos - Vector2(0, CRATE_SIZE / 2.0)
	var cs := CollisionShape2D.new()
	var circ := CircleShape2D.new()
	circ.radius = CRATE_SIZE * 0.8   # generous: a kid's fly-by should count
	cs.shape = circ
	area.add_child(cs)
	add_child(area)
	_crate_areas[idx] = area
	if _vis:
		_build_crate(_vis, crates[idx])
	return idx


func _build_crate(root: Node3D, c: Dictionary) -> void:
	var holder := Node3D.new()
	holder.position = Look.to3(c["pos"])
	root.add_child(holder)
	var cr := Look.crate(c["kind"], CRATE_SIZE * Look.K)
	holder.add_child(cr)
	var gl := OmniLight3D.new()
	gl.light_color = Look.kind_color(c["kind"])
	gl.light_energy = maxf(0.4, App.num("pad.light", 0.0))
	gl.omni_range = 0.7
	gl.shadow_enabled = false
	gl.position = Vector3(0, 0.2, 0.3)
	cr.add_child(gl)
	_crate_nodes[c["idx"]] = cr


func crate_touching(idx: int) -> Array:
	## host: live ships overlapping a crate
	var a: Area2D = _crate_areas.get(idx)
	return a.get_overlapping_bodies() if a else []


func set_crate(idx: int, present: bool) -> void:
	## host and peers: show / hide a crate; sounds follow the change, so peers need no audio RPCs
	if idx < 0 or idx >= crates.size() or crates[idx]["present"] == present:
		return
	var c := crates[idx]
	c["present"] = present
	c["t"] = c["respawn"]
	Sound.play("pickup" if not present else "crate_back", c["pos"] - Vector2(0, 15), self)


func tick_crates(delta: float) -> Array:
	## host: count down taken crates; returns indices that came back
	var back := []
	for c in crates:
		if not c["present"]:
			c["t"] -= delta
			if c["t"] <= 0.0:
				set_crate(c["idx"], true)
				back.append(c["idx"])
	return back


func reset_crates() -> Array:
	var changed := []
	for c in crates:
		if not c["present"]:
			set_crate(c["idx"], true)
			changed.append(c["idx"])
	return changed


# ------------------------------------------------------------------ 2.5D visuals

func _rebuild_visuals() -> void:
	# geometry depends on the style (depths, layers, trims), so rebuild it; coalesce bursts
	if not is_inside_tree():   # an old match being swapped out (next mission) while the new map restyles
		return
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
	var jobs: Array = []   # [csg_root, material, cast_shadows(, breakable chunk key)]
	if breakable.chunked:
		jobs.append_array(breakable.rock_jobs())   # slab + trims per chunk, so carves rebuild locally
	else:
		jobs.append([_slab(_plane_polys(_polys), front, back), Look.material("rock"), true])

	var layers: Array = App.style().get("layers", [])
	for i in layers.size():
		var L: Dictionary = layers[i]
		var grown := _grow(_polys, float(L.get("grow", 0.0)))
		var z := float(L.get("z", -2.0))
		if z > front and not foreground:
			continue
		jobs.append([_slab(_plane_polys(grown), z, z - float(L.get("depth", 0.5))), Look.material("layer%d" % i), L.get("shadows", false)])

	var trim: Dictionary = App.style().get("trim", {})
	if float(trim.get("width", 0.0)) > 0.0 and not breakable.chunked:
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
		if j.size() > 3:
			breakable.own(j[3], mi)

	_build_pads(root, front, back)
	props = null
	var pcfg: Dictionary = App.style().get("props", {})
	if not pcfg.is_empty():
		props = Props.new()          # cosmetic set dressing (scripts/props.gd), style data
		props.build(self, pcfg)
		root.add_child(props)
	_crate_nodes.clear()
	for c in crates:
		_build_crate(root, c)

	if _vis:
		_vis.queue_free()
	_vis = root
	_building = false
	if _dirty:
		_dirty = false
		_rebuild_visuals()


func props_carved(pos: Vector2, radius: float) -> void:
	## Breakable: rock went at pos; props standing on it (or hanging in the blast) go too
	if props and is_instance_valid(props):
		props.carved(pos, radius)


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
	## pads must read from across the cave: a glowing deck with landing lights, blinking beacon
	## posts at both ends, a soft column of light, and a floating badge with the pad's icon
	_racks.clear()
	_bobbers.clear()
	_beacons.clear()
	for idx in pads.size():
		var pad: Dictionary = pads[idx]
		var w: float = pad["width"]
		var col := _pad_color(pad)
		var icon_kind := _pad_icon(pad)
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
		var strip := MeshInstance3D.new()   # a glowing lip along the whole front edge
		var sm := BoxMesh.new()
		sm.size = Vector3(w * Look.K + 0.04, 0.02, 0.03)
		strip.mesh = sm
		strip.material_override = Look.material(lm_key)
		strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		strip.position = Vector3(0, -0.06, front + 0.07)
		n.add_child(strip)
		for i in lights:
			var li := MeshInstance3D.new()
			var lb := BoxMesh.new()
			lb.size = Vector3(w * Look.K / lights * 0.55, 0.03, 0.06)
			li.mesh = lb
			li.material_override = Look.material(lm_key)
			li.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			li.position = Vector3((-w / 2 + (i + 0.5) * w / lights) * Look.K, -0.015, front + 0.07)
			n.add_child(li)
		# beacon posts: thin masts with a light on top that pulses
		for sx in [-1.0, 1.0]:
			var mast := MeshInstance3D.new()
			var mm := BoxMesh.new()
			mm.size = Vector3(0.025, 0.3, 0.025)
			mast.mesh = mm
			mast.material_override = Look.material("pad")
			mast.position = Vector3(sx * (w / 2.0 * Look.K + 0.015), 0.15, front * 0.5)
			n.add_child(mast)
			var bulb := MeshInstance3D.new()
			bulb.mesh = Look.mesh("beacon")
			bulb.material_override = Look.material(lm_key)
			bulb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			bulb.position = mast.position + Vector3(0, 0.17, 0)
			n.add_child(bulb)
			_beacons.append(bulb)
		# a soft column of light rising off the deck, behind the play plane
		var beam := MeshInstance3D.new()
		var qm := QuadMesh.new()
		qm.size = Vector2(w * Look.K * 0.9, 1.1)
		beam.mesh = qm
		beam.material_override = Look.material("beam_" + _beam_key(pad))
		beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		beam.position = Vector3(0, 0.55, minf(back * 0.5, -0.2))
		n.add_child(beam)
		var energy := App.num("pad.light", 0.0)
		if energy > 0.0:
			var ol := OmniLight3D.new()
			ol.light_color = col
			ol.light_energy = energy
			ol.omni_range = 1.6
			ol.position = Vector3(0, 0.35, 0.4)
			n.add_child(ol)
		# supplies sit at the back of the pad, behind the play plane, so ships land in front of them
		var zb := back * 0.5 if back < -0.4 else -0.3
		if pad["kind"] == "ammo":
			for c in [Vector3(-0.3, 0.0, 0), Vector3(-0.3, 0.2, 0.02), Vector3(0.28, 0.0, -0.03)]:
				var cr := Look.crate("ammo", 0.2)
				cr.position = Vector3(c.x * w / 110.0, c.y, zb + c.z)
				cr.rotation.y = c.x * 0.5
				n.add_child(cr)
		elif pad["kind"] == "fuel":
			for c in [Vector3(-0.3, 0.0, 0), Vector3(0.3, 0.0, 0.02)]:
				var cr := Look.crate("fuel", 0.2)
				cr.position = Vector3(c.x * w / 110.0, c.y, zb + c.z)
				cr.rotation.y = c.x * 0.4
				n.add_child(cr)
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
		# floating badge: the pad's icon on a dark disc, bobbing gently
		var badge := Node3D.new()
		badge.position = Vector3(0, 0.62, zb * 0.5)
		var disc := Look.icon_sprite("badge", 0.3, true)
		disc.modulate = Color(0, 0, 0, 0.55)
		disc.render_priority = 0
		badge.add_child(disc)
		var ring := Look.icon_sprite("ring", 0.3, true)
		ring.modulate = Color(col * 1.6, 1.0)
		ring.render_priority = 1
		badge.add_child(ring)
		var ic := Look.icon_sprite(icon_kind, 0.19, true)
		ic.modulate = Color(col * 1.6, 1.0)
		ic.render_priority = 2
		badge.add_child(ic)
		n.add_child(badge)
		_bobbers.append([badge, badge.position.y, idx * 0.9])


func _pad_icon(pad: Dictionary) -> String:
	return pad["kind"]   # home / fuel / ammo / missiles each have an icon


func _beam_key(pad: Dictionary) -> String:
	if pad["kind"] == "home" and pad["home"] >= 0:
		return "home%d" % pad["home"]
	return pad["kind"]


func _process(_d: float) -> void:
	var t := Time.get_ticks_msec() / 1000.0
	for b in _bobbers:
		if is_instance_valid(b[0]):
			b[0].position.y = b[1] + sin(t * 2.0 + b[2]) * 0.03
	var pulse := 0.75 + 0.45 * absf(sin(t * 2.6))
	for bl in _beacons:
		if is_instance_valid(bl):
			bl.scale = Vector3.ONE * pulse
	for c in crates:
		var node: Node3D = _crate_nodes.get(c["idx"])
		if node and is_instance_valid(node):
			# present crates hover and turn a little so they catch the eye; taken ones pop back in
			node.visible = c["present"]
			node.scale = node.scale.lerp(Vector3.ONE if c["present"] else Vector3.ONE * 0.2, 0.2)
			node.rotation.y = sin(t * 1.3 + c["idx"]) * 0.35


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
	if slot >= homes.size():   # more pilots than home pads (computer pilots): free fuel pads first
		var spare := pads.filter(func(p): return p["home"] < 0 and "fuel" in p["services"])
		if not spare.is_empty():
			return spare[(slot - homes.size()) % spare.size()]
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
