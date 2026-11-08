extends Node2D
## The level's environment: water with currents, wind, lava, gun turrets and switch-operated gates.
## Built by Level from the optional map fields `zones`, `turrets` and `gates` (see validate()).
##
## Prior art (what was taken from it):
## - Luola (https://sources.debian.org/src/luola/1.3.2-15/README,
##   https://cgit-dev.freebsd.org/ports/tree/games/luola/pkg-descr): water currents as a terrain
##   type and automatic turrets that "fire at everybody". Taken: currents that push ships and
##   turrets that belong to nobody, so turret deaths count as the environment's, not a pilot's.
## - Sub Terrania / Gravity Force 2 / Turboraketti / V-Wing: underwater sections where the ship is
##   heavy-but-floaty, and doors opened by shooting a switch. Taken: buoyancy (reduced gravity +
##   strong drag) instead of a separate "swim" mode, and a target switch that holds a gate open
##   for a few seconds, so a door becomes a timing puzzle you can also slam on a chaser.
## - Godot Area2D space overrides (https://docs.godotengine.org/en/stable/classes/class_area2d.html):
##   water and lava REPLACE gravity and linear damp inside their polygon, wind COMBINEs (adds) a
##   gravity vector on top of the map's. No hand-written force code: the physics engine applies it
##   to ships and bullets alike, so ballistics stay real and cosmetic client bullets curve the same.
## - Ballistic lead ("Solving Ballistic Trajectories", Forrest Smith, via
##   https://gist.github.com/dropmeaword/1ee56ec337f634884b7745e59baee49f and the StackOverflow
##   "3d target leading formula for a ballistic trajectory"): fixed-point iteration on the time of
##   flight t, aim = target + v*t - muzzle - g*t^2/2, t = |aim| / speed. Turrets aim with it.
## - Godot spatial shader water (vertex/fragment waves on TIME, blend_mix): the water and lava
##   volumes are a translucent front face with an animated surface line and caustics.
##
## Authority: the host decides lava damage, turret targeting/firing/hp and gate state; it mirrors
## turret and gate changes with Game._net_turret / _net_gate (and sync_to() for late joiners).
## Peers aim turret barrels and slide gates themselves (cosmetic), and derive the splash sound
## from ships entering water, so audio needs no RPCs.

const LAYER_TERRAIN := 1
const MASK_AFFECTED := 2 | 4 | 16    # ships, authoritative projectiles, cosmetic bullets

const WATER_DAMP := 2.6              # linear damp in water: top thrust speed ~ 440 / 2.6 px/s
const WATER_BUOYANCY := 0.7          # fraction of gravity the water cancels
const LAVA_DAMP := 4.5
const LAVA_DPS := 38.0               # hull per second while touching lava (host)

const TURRET_RADIUS := 16.0
const TURRET_SPEED := 520.0          # px/s muzzle speed (slower than a ship's cannon: dodgeable)
const TURRET_CD := 0.8               # s between shots
const TURRET_ARC := 1.4              # rad either side of the mount normal it can aim
const TURRET_SLEW := 2.6             # rad/s barrel turn rate
const TURRET_MUZZLE := 24.0          # px from the pivot to the barrel tip

const GATE_THICK := 26.0             # px
const GATE_SPEED := 1.4              # fraction of the bar per second (opening; closing is slower)
const SWITCH_RADIUS := 13.0

var game: Node                       # set by Game; null in the menu preview (visuals only)
var level: Node2D
var gravity := 150.0
var zones: Array[Dictionary] = []    # {kind, poly, flow, damp, area, top}
var turrets: Array[Dictionary] = []  # {idx, pos, normal, range, hp, hp_max, respawn, alive, t, aim, cd, body, vis}
var gates: Array[Dictionary] = []    # {idx, a, b, switch, open_time, open, t, slide, body, shape, sw_body}
var _vis: Node3D
var _in_water := {}                  # ship name -> was in water last frame (splash edges)


class TurretBody extends StaticBody2D:
	## a turret is part of the rock (layer 1), so bullets and missiles hit it like terrain
	var hz: Node
	var idx := 0
	func damage(amount: float, from_slot: int) -> void:
		hz.hit_turret(idx, amount, from_slot)


class SwitchBody extends StaticBody2D:
	var hz: Node
	var idx := 0
	func damage(_amount: float, from_slot: int) -> void:
		hz.hit_switch(idx, from_slot)


func build(map: Dictionary, lv: Node2D) -> void:
	level = lv
	gravity = float(map.get("physics", {}).get("gravity", 150.0))
	for z in map.get("zones", []):
		add_zone(z)
	for t in map.get("turrets", []):
		add_turret(t)
	for g in map.get("gates", []):
		add_gate(g)
	App.style_changed.connect(_rebuild_visuals)
	_rebuild_visuals()


func is_host() -> bool:
	return game != null and game.multiplayer.is_server()


# ------------------------------------------------------------------ zones

func add_zone(z: Dictionary) -> int:
	## an Area2D whose space overrides do the physics: the engine applies them to every body
	var kind := str(z.get("kind", "water"))
	var poly := _pts(z["polygon"])
	var flow := _vec(z.get("flow", [0, 0]))
	var a := Area2D.new()
	a.name = "Zone%d" % zones.size()
	a.collision_layer = 0
	a.collision_mask = MASK_AFFECTED
	a.monitorable = false
	var cp := CollisionPolygon2D.new()
	cp.polygon = poly
	a.add_child(cp)
	var damp := float(z.get("damp", WATER_DAMP if kind == "water" else (LAVA_DAMP if kind == "lava" else 0.0)))
	if kind == "wind":
		a.priority = 1
		a.gravity_space_override = Area2D.SPACE_OVERRIDE_COMBINE     # map gravity + the wind
		a.gravity_direction = flow.normalized() if flow.length() > 0.01 else Vector2.RIGHT
		a.gravity = flow.length()
		if damp > 0.0:
			a.linear_damp_space_override = Area2D.SPACE_OVERRIDE_COMBINE
			a.linear_damp = damp
	else:
		# water and lava replace gravity with buoyancy-reduced gravity plus the current
		a.priority = 2 if kind == "lava" else 3
		var buoy := float(z.get("buoyancy", WATER_BUOYANCY if kind == "water" else 0.5))
		var g := Vector2(0.0, gravity * (1.0 - buoy)) + flow
		a.gravity_space_override = Area2D.SPACE_OVERRIDE_REPLACE
		a.gravity_direction = g.normalized() if g.length() > 0.01 else Vector2.DOWN
		a.gravity = g.length()
		a.linear_damp_space_override = Area2D.SPACE_OVERRIDE_REPLACE
		a.linear_damp = damp
		a.angular_damp_space_override = Area2D.SPACE_OVERRIDE_COMBINE
		a.angular_damp = 2.0
	add_child(a)
	var top := INF
	for p in poly:
		top = minf(top, p.y)
	zones.append({"kind": kind, "poly": poly, "flow": flow, "damp": damp, "area": a, "top": top})
	if _vis:
		_build_zone(_vis, zones[-1])
	return zones.size() - 1


func in_zone(kind: String, p: Vector2) -> bool:
	for z in zones:
		if z["kind"] == kind and Geometry2D.is_point_in_polygon(p, z["poly"]):
			return true
	return false


# ------------------------------------------------------------------ turrets

func add_turret(t: Dictionary) -> int:
	var idx := turrets.size()
	var pos := _vec(t["pos"])
	var normal := Vector2.from_angle(deg_to_rad(float(t.get("angle", -90.0))))
	var b := TurretBody.new()
	b.hz = self
	b.idx = idx
	b.name = "Turret%d" % idx
	b.collision_layer = LAYER_TERRAIN
	b.collision_mask = 0
	b.position = pos
	var cs := CollisionShape2D.new()
	var c := CircleShape2D.new()
	c.radius = TURRET_RADIUS
	cs.shape = c
	b.add_child(cs)
	add_child(b)
	var hp := float(t.get("hp", 40.0))
	turrets.append({"idx": idx, "pos": pos, "normal": normal, "range": float(t.get("range", 700.0)),
		"hp": hp, "hp_max": hp, "respawn": float(t.get("respawn", 20.0)), "alive": true, "t": 0.0,
		"aim": normal.angle(), "cd": 1.0, "body": b, "vis": null, "shots": 0})
	if _vis:
		_build_turret(_vis, turrets[idx])
	return idx


func hit_turret(idx: int, amount: float, from_slot: int) -> void:
	## host: pilots' shots and blasts wear a turret down (turrets don't hurt each other)
	if not is_host() or from_slot < 0 or idx >= turrets.size():
		return
	var t := turrets[idx]
	if not t["alive"]:
		return
	t["hp"] -= amount
	if t["hp"] <= 0.0:
		set_turret(idx, false)
		game._net_turret.rpc(idx, false)
		game._fx(t["pos"], true)
		game._net_fx.rpc(t["pos"], true)


func set_turret(idx: int, alive: bool) -> void:
	## host and peers
	if idx < 0 or idx >= turrets.size():
		return
	var t := turrets[idx]
	t["alive"] = alive
	t["t"] = t["respawn"]
	t["hp"] = t["hp_max"]
	t["cd"] = 1.5
	# a wreck stays solid rock-wise (it's still a lump on the wall), it just stops shooting
	if alive:
		Sound.play("turret_back", t["pos"], self)


func _turret_target(t: Dictionary) -> Node:
	## nearest live ship in range, inside the mount's arc and in line of sight of the muzzle
	if game == null:
		return null
	var best: Node = null
	var best_d := INF
	var muzzle: Vector2 = t["pos"] + t["normal"] * TURRET_MUZZLE
	var space := get_world_2d().direct_space_state
	for s in game.all_ships():
		if not s.alive:
			continue
		var to: Vector2 = s.position - t["pos"]
		var d := to.length()
		if d > t["range"] or d >= best_d or absf(angle_difference(t["normal"].angle(), to.angle())) > TURRET_ARC:
			continue
		var q := PhysicsRayQueryParameters2D.create(muzzle, s.position, LAYER_TERRAIN, [t["body"].get_rid()])
		if space.intersect_ray(q).is_empty():
			best = s
			best_d = d
	return best


static func lead(from: Vector2, speed: float, target: Vector2, tvel: Vector2, g: Vector2) -> Vector2:
	## launch velocity (|v| = speed) that hits a target moving at tvel under gravity g, or ZERO
	## if none converges. Fixed-point iteration on the flight time.
	var t := from.distance_to(target) / speed
	for i in 10:
		var aim := target + tvel * t - from - 0.5 * g * t * t
		var nt := aim.length() / speed
		if absf(nt - t) < 0.0005:
			t = nt
			break
		t = nt
	if t <= 0.0 or t > 4.0:
		return Vector2.ZERO
	var aim2 := target + tvel * t - from - 0.5 * g * t * t
	return aim2.normalized() * speed


func _tick_turret(t: Dictionary, delta: float) -> void:
	if not t["alive"]:
		if is_host():
			t["t"] -= delta
			if t["t"] <= 0.0:
				set_turret(t["idx"], true)
				game._net_turret.rpc(t["idx"], true)
		return
	var want: float = t["normal"].angle()
	var shot := Vector2.ZERO
	var target := _turret_target(t)
	if target:
		var muzzle: Vector2 = t["pos"] + Vector2.from_angle(t["aim"]) * TURRET_MUZZLE
		var tv: Vector2 = target.linear_velocity if target.authority else Vector2.ZERO
		shot = lead(muzzle, TURRET_SPEED, target.position, tv, Vector2(0, gravity))
		if shot != Vector2.ZERO:
			want = shot.angle()
	elif game == null:
		want += sin(Time.get_ticks_msec() / 900.0 + t["idx"]) * 0.8   # menu preview: idle sweep
	# keep the barrel inside the mount's arc, then slew toward the wanted angle
	var rel := clampf(angle_difference(t["normal"].angle(), want), -TURRET_ARC, TURRET_ARC)
	want = t["normal"].angle() + rel
	var diff := angle_difference(t["aim"], want)
	t["aim"] += clampf(diff, -TURRET_SLEW * delta, TURRET_SLEW * delta)
	t["cd"] -= delta
	if is_host() and shot != Vector2.ZERO and absf(diff) < 0.06 and t["cd"] <= 0.0 and game.match_state == "play":
		t["cd"] = TURRET_CD
		t["shots"] += 1
		var dir := Vector2.from_angle(t["aim"])
		game.server_env_bullet(t["pos"] + dir * TURRET_MUZZLE, dir * TURRET_SPEED, t["body"])


# ------------------------------------------------------------------ gates

func add_gate(g: Dictionary) -> int:
	## a bar from a to b that telescopes back into its socket at a while open; shooting the
	## switch target opens it for open_time seconds
	var idx := gates.size()
	var a := _vec(g["a"])
	var b := _vec(g["b"])
	var body := AnimatableBody2D.new()
	body.name = "Gate%d" % idx
	body.collision_layer = LAYER_TERRAIN
	body.collision_mask = 0
	var cs := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	cs.shape = rect
	body.add_child(cs)
	add_child(body)
	var sw := SwitchBody.new()
	sw.hz = self
	sw.idx = idx
	sw.name = "Switch%d" % idx
	sw.collision_layer = LAYER_TERRAIN
	sw.collision_mask = 0
	sw.position = _vec(g["switch"])
	var scs := CollisionShape2D.new()
	var sc := CircleShape2D.new()
	sc.radius = SWITCH_RADIUS
	scs.shape = sc
	sw.add_child(scs)
	add_child(sw)
	gates.append({"idx": idx, "a": a, "b": b, "switch": sw.position, "open_time": float(g.get("open_time", 6.0)),
		"open": false, "t": 0.0, "slide": 0.0, "body": body, "shape": rect, "sw_body": sw, "vis": null})
	_place_gate(gates[idx])
	if _vis:
		_build_gate(_vis, gates[idx])
	return idx


func _place_gate(g: Dictionary) -> void:
	var a: Vector2 = g["a"]
	var full: Vector2 = g["b"] - a
	var length := maxf(4.0, full.length() * (1.0 - g["slide"]))
	g["shape"].size = Vector2(length, GATE_THICK)
	g["body"].rotation = full.angle()
	g["body"].position = a + full.normalized() * length * 0.5


func hit_switch(idx: int, from_slot: int) -> void:
	## host: a pilot's shot (or blast) on the target opens the gate, or keeps it open longer
	if not is_host() or from_slot < 0 or idx >= gates.size():
		return
	var g := gates[idx]
	set_gate(idx, true, g["open_time"])
	game._net_gate.rpc(idx, true, g["open_time"])


func set_gate(idx: int, open: bool, t: float) -> void:
	## host and peers
	if idx < 0 or idx >= gates.size():
		return
	var g := gates[idx]
	if open != g["open"]:
		Sound.play("gate_open" if open else "gate_close", (g["a"] + g["b"]) / 2.0, self)
	if open:
		Sound.play("switch", g["switch"], self)
	g["open"] = open
	g["t"] = t


func _tick_gate(g: Dictionary, delta: float) -> void:
	if g["open"]:
		g["t"] = maxf(0.0, g["t"] - delta)
		if is_host() and g["t"] <= 0.0:
			set_gate(g["idx"], false, 0.0)
			game._net_gate.rpc(g["idx"], false, 0.0)
	var goal := 1.0 if g["open"] else 0.0
	var s := move_toward(g["slide"], goal, delta * (GATE_SPEED if g["open"] else GATE_SPEED * 0.6))
	if s != g["slide"]:
		g["slide"] = s
		_place_gate(g)


func gate_closed(idx: int) -> bool:
	return gates[idx]["slide"] < 0.5


# ------------------------------------------------------------------ host hooks (Game)

func blast(pos: Vector2, radius: float, dmg: float, slot: int) -> void:
	## a missile explosion also hits turrets and switch targets
	for t in turrets:
		var d := pos.distance_to(t["pos"])
		if t["alive"] and d < radius + TURRET_RADIUS:
			hit_turret(t["idx"], dmg * clampf(1.0 - d / (radius + TURRET_RADIUS), 0.3, 1.0), slot)
	for g in gates:
		if pos.distance_to(g["switch"]) < radius + SWITCH_RADIUS:
			hit_switch(g["idx"], slot)


func sync_to(peer: int) -> void:
	## host: a late joiner gets the turrets that are down and the gates that are open
	for t in turrets:
		if not t["alive"]:
			game._net_turret.rpc_id(peer, t["idx"], false)
	for g in gates:
		if g["open"]:
			game._net_gate.rpc_id(peer, g["idx"], true, g["t"])


func reset() -> void:
	## host: rematch puts every turret back and closes every gate
	for t in turrets:
		if not t["alive"]:
			set_turret(t["idx"], true)
			game._net_turret.rpc(t["idx"], true)
		t["hp"] = t["hp_max"]
	for g in gates:
		if g["open"]:
			set_gate(g["idx"], false, 0.0)
			game._net_gate.rpc(g["idx"], false, 0.0)


func _physics_process(delta: float) -> void:
	for t in turrets:
		_tick_turret(t, delta)
	for g in gates:
		_tick_gate(g, delta)
	if is_host() and game.match_state == "play":
		for z in zones:
			if z["kind"] != "lava":
				continue
			for b in z["area"].get_overlapping_bodies():
				if b.has_method("damage") and b.get("alive"):
					b.damage(LAVA_DPS * delta, -1)     # the lava's, not a pilot's: no kill credit


func _process(_d: float) -> void:
	_update_visuals()
	if game == null:
		return
	for s in game.all_ships():
		var wet: bool = s.alive and in_zone("water", s.position)
		if wet and not _in_water.get(s.name, true):
			Sound.play("splash", s.position, self)
			_splash(s.position, s.linear_velocity if s.authority else Vector2.ZERO)
		_in_water[s.name] = wet


# ------------------------------------------------------------------ validation (App.validate_map)

static func validate(d: Dictionary) -> bool:
	## strict checks for the optional environment fields: maps come from untrusted servers
	var sz: Array = d["size"]
	var lim := Rect2(-1000.0, -1000.0, float(sz[0]) + 2000.0, float(sz[1]) + 2000.0)
	if d.has("zones"):
		if not (d["zones"] is Array) or d["zones"].size() > 32:
			return false
		for z in d["zones"]:
			if not (z is Dictionary) or not (str(z.get("kind", "")) in ["water", "wind", "lava"]):
				return false
			var p: Variant = z.get("polygon")
			if not (p is Array) or p.size() < 6 or p.size() > 512 or p.size() % 2:
				return false
			for k in range(0, p.size(), 2):
				if not _pair_in([p[k], p[k + 1]], lim):
					return false
			if z.has("flow") and not _pair_in(z["flow"], Rect2(-2000, -2000, 4000, 4000)):
				return false
			if z.has("damp") and not _num_in(z["damp"], 0.0, 20.0):
				return false
			if z.has("buoyancy") and not _num_in(z["buoyancy"], -1.0, 2.0):
				return false
			var pts := _pts(p)
			if Geometry2D.triangulate_polygon(pts).is_empty():
				return false              # self-intersecting / degenerate: no area to simulate
	if d.has("turrets"):
		if not (d["turrets"] is Array) or d["turrets"].size() > 32:
			return false
		for t in d["turrets"]:
			if not (t is Dictionary) or not _pair_in(t.get("pos"), lim):
				return false
			if t.has("angle") and not _num_in(t["angle"], -720.0, 720.0):
				return false
			if t.has("range") and not _num_in(t["range"], 50.0, 4000.0):
				return false
			if t.has("hp") and not _num_in(t["hp"], 1.0, 1000.0):
				return false
			if t.has("respawn") and not _num_in(t["respawn"], 0.0, 600.0):
				return false
	if d.has("gates"):
		if not (d["gates"] is Array) or d["gates"].size() > 16:
			return false
		for g in d["gates"]:
			if not (g is Dictionary):
				return false
			for k in ["a", "b", "switch"]:
				if not _pair_in(g.get(k), lim):
					return false
			var length := _vec(g["a"]).distance_to(_vec(g["b"]))
			if length < 10.0 or length > 1500.0:
				return false
			if g.has("open_time") and not _num_in(g["open_time"], 0.5, 120.0):
				return false
	return true


static func _num_in(v: Variant, lo: float, hi: float) -> bool:
	return (v is float or v is int) and is_finite(float(v)) and float(v) >= lo and float(v) <= hi


static func _pair_in(v: Variant, r: Rect2) -> bool:
	return v is Array and v.size() == 2 and _num_in(v[0], r.position.x, r.end.x) and _num_in(v[1], r.position.y, r.end.y)


static func _vec(v: Array) -> Vector2:
	return Vector2(float(v[0]), float(v[1]))


static func _pts(flat: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for k in range(0, flat.size() - 1, 2):
		out.append(Vector2(float(flat[k]), float(flat[k + 1])))
	return out


# ------------------------------------------------------------------ 2D drawing (minimap, level tiles)

static func zone_color(kind: String, col: Callable) -> Color:
	## col: (path, fallback) -> Color, so the same code serves the live style and a map's own style
	match kind:
		"water": return Color(col.call("zone.water", Color(0.2, 0.5, 0.9)), 0.75)
		"lava": return Color(col.call("zone.lava", Color(1.0, 0.4, 0.1)), 0.95)
		_: return Color(col.call("zone.wind", Color(0.8, 0.9, 1.0)), 0.3)


static func draw_zones(ci: CanvasItem, map: Dictionary, col: Callable) -> void:
	for z in map.get("zones", []):
		var pts := _pts(z.get("polygon", []))
		if pts.size() >= 3 and not Geometry2D.triangulate_polygon(pts).is_empty():
			ci.draw_colored_polygon(pts, zone_color(str(z.get("kind", "")), col))


static func draw_static(ci: CanvasItem, map: Dictionary, col: Callable, px: float) -> void:
	## turrets and closed gates for a level tile (px = one screen pixel in map units)
	for g in map.get("gates", []):
		ci.draw_line(_vec(g["a"]), _vec(g["b"]), col.call("gate.bar", Color(0.9, 0.8, 0.3)), maxf(GATE_THICK * 0.6, 3.0 * px))
		ci.draw_circle(_vec(g["switch"]), maxf(SWITCH_RADIUS, 3.0 * px), col.call("gate.switch_off", Color(1, 0.3, 0.2)))
	for t in map.get("turrets", []):
		ci.draw_circle(_vec(t["pos"]), maxf(TURRET_RADIUS, 3.5 * px), col.call("turret.eye", Color(1, 0.2, 0.2)))


func draw_live(ci: CanvasItem, to: Callable) -> void:
	## minimap blips: closed gates, switches and live turrets at their current state
	for g in gates:
		if g["slide"] < 0.95:
			var a: Vector2 = g["a"]
			var b: Vector2 = a + (g["b"] - a) * (1.0 - g["slide"])
			ci.draw_line(to.call(a), to.call(b), App.col("gate.bar", Color(0.9, 0.8, 0.3)), 3.0)
		ci.draw_circle(to.call(g["switch"]), 2.5, App.col("gate.switch_on" if g["open"] else "gate.switch_off", Color.RED))
	for t in turrets:
		if t["alive"]:
			var p: Vector2 = to.call(t["pos"])
			ci.draw_circle(p, 3.5, Color(0, 0, 0, 0.7))
			ci.draw_circle(p, 2.5, App.col("turret.eye", Color(1, 0.2, 0.2)))


# ------------------------------------------------------------------ 2.5D visuals

const WATER_SHADER := preload("res://shaders/water.gdshader")
const LAVA_SHADER := preload("res://shaders/lava.gdshader")
var _mats := {}
var _streaks: Array = []             # [CPUParticles3D, zone]


func _rebuild_visuals() -> void:
	if _vis:
		_vis.queue_free()
	_mats.clear()
	_streaks.clear()
	_vis = Node3D.new()
	_vis.name = "HazardVisual"
	add_child(_vis)
	for z in zones:
		_build_zone(_vis, z)
	for t in turrets:
		_build_turret(_vis, t)
	for g in gates:
		_build_gate(_vis, g)


func _mat(key: String) -> StandardMaterial3D:
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	match key:
		"turret_body":
			m.albedo_color = App.col("turret.body", Color(0.25, 0.27, 0.3))
			m.metallic = 0.35
			m.roughness = 0.5
			m.rim_enabled = true                 # reads against dark rock even out of the key light
			m.rim = 0.6
			m.emission_enabled = true
			m.emission = App.col("turret.eye", Color.RED)
			m.emission_energy_multiplier = 0.15
		"turret_barrel":
			m.albedo_color = App.col("turret.barrel", Color(0.12, 0.12, 0.14))
			m.metallic = 0.35
			m.roughness = 0.4
		"turret_eye", "switch_off", "switch_on", "gate_glow":
			var c := App.col({"turret_eye": "turret.eye", "switch_off": "gate.switch_off",
				"switch_on": "gate.switch_on", "gate_glow": "gate.bar"}[key], Color.RED)
			var e := maxf(App.num("pad.emission", 2.0), 1.0)
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			m.albedo_color = Color(c.r * e, c.g * e, c.b * e)
		"turret_dead":
			m.albedo_color = App.col("turret.body", Color(0.25, 0.27, 0.3)).darkened(0.7)
			m.roughness = 0.9
		"gate_bar":
			m.albedo_color = App.col("gate.bar", Color(0.9, 0.8, 0.3)).darkened(0.35)
			m.metallic = 0.3
			m.roughness = 0.45
			m.emission_enabled = true
			m.emission = App.col("gate.bar", Color(0.9, 0.8, 0.3))
			m.emission_energy_multiplier = 0.35
		"streak_wind", "streak_water", "drop":
			var c2 := App.col("zone.wind", Color(1, 1, 1, 0.3)) if key == "streak_wind" else App.col("zone.water_surface", Color(0.8, 0.9, 1.0))
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			m.vertex_color_use_as_albedo = true
			m.albedo_color = Color(c2, maxf(c2.a, 0.35))
			if key != "streak_wind":             # streaks are thin solid dashes; the colour ramp fades them
				m.albedo_texture = Look._soft_dot()
			m.disable_receive_shadows = true
			m.cull_mode = BaseMaterial3D.CULL_DISABLED
			if key == "drop":
				m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		"ember":
			var c3 := App.col("zone.lava_glow", Color(1.0, 0.6, 0.2))
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			m.vertex_color_use_as_albedo = true
			m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
			m.albedo_color = Color(c3.r * 3.0, c3.g * 3.0, c3.b * 3.0)
	_mats[key] = m
	return m


func _zone_mesh(poly: PackedVector2Array, z: float) -> ArrayMesh:
	## the polygon as a flat face facing the camera, triangulated by the engine (Geometry2D)
	var idx := Geometry2D.triangulate_polygon(poly)
	if idx.is_empty():
		return null
	var verts := PackedVector3Array()
	for p in poly:
		verts.append(Look.to3(p, z))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	normals.fill(Vector3.BACK)
	arr[Mesh.ARRAY_NORMAL] = normals
	# y flips between 2D and 3D, so the winding flips too: reverse each triangle to face +z
	var tri := PackedInt32Array()
	for k in range(0, idx.size(), 3):
		tri.append_array([idx[k], idx[k + 2], idx[k + 1]])
	arr[Mesh.ARRAY_INDEX] = tri
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _build_zone(root: Node3D, z: Dictionary) -> void:
	var rock: Dictionary = App.style().get("rock", {})
	var front := float(rock.get("front", 1.0))
	var back := float(rock.get("back", -1.0))
	var kind: String = z["kind"]
	var poly: PackedVector2Array = z["poly"]
	var surface := -float(z["top"]) * Look.K
	if kind == "water" or kind == "lava":
		var lava := kind == "lava"
		for layer in [[front - 0.04, 1.0], [back + 0.04, 2.2]]:   # a glass-front tank: front face + deeper back face
			var mesh := _zone_mesh(poly, layer[0])
			if mesh == null:
				continue
			var sm := ShaderMaterial.new()
			sm.shader = LAVA_SHADER if lava else WATER_SHADER
			sm.set_shader_parameter("surface_y", surface)
			sm.set_shader_parameter("depth_mul", layer[1])
			if lava:
				sm.set_shader_parameter("body_color", App.col("zone.lava", Color(0.9, 0.25, 0.05)))
				sm.set_shader_parameter("glow_color", App.col("zone.lava_glow", Color(1.0, 0.7, 0.2)))
				sm.set_shader_parameter("emission", App.num("zone.lava_emission", 3.0))
			else:
				sm.set_shader_parameter("body_color", App.col("zone.water", Color(0.1, 0.4, 0.7, 0.4)))
				sm.set_shader_parameter("surface_color", App.col("zone.water_surface", Color(0.7, 0.9, 1.0)))
				sm.set_shader_parameter("emission", App.num("zone.water_emission", 0.3))
				var f: Vector2 = z["flow"]
				sm.set_shader_parameter("flow", Vector2(f.x, -f.y).normalized() * 0.12 if f.length() > 1.0 else Vector2.ZERO)
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.material_override = sm
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(mi)
		if lava:
			var bb := _bounds(poly)
			var l := OmniLight3D.new()
			l.light_color = App.col("zone.lava_glow", Color(1.0, 0.6, 0.2))
			l.light_energy = App.num("zone.lava_light", 2.5)
			l.omni_range = clampf(bb.size.length() * Look.K * 0.8, 1.5, 9.0)
			l.shadow_enabled = false
			l.position = Look.to3(Vector2(bb.get_center().x, z["top"] - 10.0), 0.4)
			root.add_child(l)
			_particles(root, z, "ember", Vector3(0, 0.25, 0), 0.6)
	if kind == "wind" or (kind == "water" and z["flow"].length() > 1.0):
		var f2: Vector2 = z["flow"]
		var dir := Vector3(f2.x, -f2.y, 0).normalized()
		_particles(root, z, "streak_wind" if kind == "wind" else "streak_water", dir * clampf(f2.length() * Look.K * 0.9, 0.5, 6.0), 0.0)


func _particles(root: Node3D, z: Dictionary, key: String, vel: Vector3, rise: float) -> void:
	## wind streaks / current bubbles / lava embers, emitted from points inside the zone's open air
	var poly: PackedVector2Array = z["poly"]
	var bb := _bounds(poly)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(poly)
	var pts := PackedVector3Array()
	var want := clampi(int(bb.get_area() / (3000.0 if key == "streak_wind" else 9000.0)), 12, 320)
	var solids: Array = level.solid_polys() if level else []
	for i in want * 4:
		if pts.size() >= want:
			break
		var p := Vector2(rng.randf_range(bb.position.x, bb.end.x), rng.randf_range(bb.position.y, bb.end.y))
		if key == "ember":
			p.y = z["top"] + rng.randf_range(0.0, 20.0)
		if not Geometry2D.is_point_in_polygon(p, poly) or solids.any(func(s): return Geometry2D.is_point_in_polygon(p, s)):
			continue
		pts.append(Look.to3(p, rng.randf_range(-0.4, 0.4)))
	if pts.is_empty():
		return
	var cp := CPUParticles3D.new()
	cp.emission_shape = CPUParticles3D.EMISSION_SHAPE_POINTS
	cp.emission_points = pts
	cp.amount = want if Look.high_quality() else maxi(6, want / 2)
	cp.lifetime = 1.6 if key == "ember" else 1.1
	cp.preprocess = cp.lifetime
	cp.gravity = Vector3(0, rise, 0)
	cp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.25, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 0), Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	cp.color_ramp = g
	if key == "ember":
		cp.direction = Vector3.UP
		cp.spread = 25.0
		cp.initial_velocity_min = 0.1
		cp.initial_velocity_max = 0.4
		var q := QuadMesh.new()
		q.size = Vector2(0.04, 0.04)
		q.material = _mat("ember")
		cp.mesh = q
	else:
		var speed := vel.length()
		cp.direction = vel.normalized()
		cp.spread = 3.0
		cp.flatness = 1.0
		cp.initial_velocity_min = speed * 0.8
		cp.initial_velocity_max = speed * 1.2
		cp.particle_flag_align_y = true          # each streak lies along its velocity
		var q2 := QuadMesh.new()
		q2.size = Vector2(0.018, 0.5) if key == "streak_wind" else Vector2(0.02, 0.06)
		q2.material = _mat(key)
		cp.mesh = q2
	root.add_child(cp)
	cp.emitting = true


func _build_turret(root: Node3D, t: Dictionary) -> void:
	var holder := Node3D.new()
	holder.transform = Look.xform(t["pos"], t["normal"].angle() + PI / 2)   # local +y = mount normal
	root.add_child(holder)
	var base := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.17
	cyl.bottom_radius = 0.22
	cyl.height = 0.16
	base.mesh = cyl
	base.position.y = -0.06
	base.material_override = _mat("turret_body")
	holder.add_child(base)
	var dome := MeshInstance3D.new()
	var sph := SphereMesh.new()
	sph.radius = 0.15
	sph.height = 0.3
	sph.is_hemisphere = true
	dome.mesh = sph
	dome.name = "Dome"
	dome.material_override = _mat("turret_body")
	holder.add_child(dome)
	var eye := MeshInstance3D.new()
	var es := SphereMesh.new()
	es.radius = 0.06
	es.height = 0.12
	eye.mesh = es
	eye.name = "Eye"
	eye.position = Vector3(0, 0.09, 0.11)
	eye.material_override = _mat("turret_eye")
	holder.add_child(eye)
	var pivot := Node3D.new()
	pivot.name = "Pivot"
	pivot.position.y = 0.04
	root.add_child(pivot)
	var barrel := MeshInstance3D.new()
	var bc := CylinderMesh.new()
	bc.top_radius = 0.03
	bc.bottom_radius = 0.04
	bc.height = TURRET_MUZZLE * Look.K
	barrel.mesh = bc
	barrel.position.y = TURRET_MUZZLE * Look.K * 0.5
	barrel.material_override = _mat("turret_barrel")
	pivot.add_child(barrel)
	t["vis"] = holder
	t["pivot"] = pivot


func _build_gate(root: Node3D, g: Dictionary) -> void:
	var rock: Dictionary = App.style().get("rock", {})
	var front := float(rock.get("front", 1.0))
	var back := float(rock.get("back", -1.0))
	var bar := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(1.0, GATE_THICK * Look.K, (front - back) * 0.9)
	bar.mesh = box
	bar.material_override = _mat("gate_bar")
	root.add_child(bar)
	var stripe := MeshInstance3D.new()       # a glowing seam along the bar's face
	var sb := BoxMesh.new()
	sb.size = Vector3(1.0, GATE_THICK * Look.K * 0.22, 0.02)
	stripe.mesh = sb
	stripe.material_override = _mat("gate_glow")
	stripe.position.z = (front - back) * 0.45 + 0.011
	bar.add_child(stripe)
	bar.position.z = (front + back) / 2.0
	var target := Node3D.new()
	target.position = Look.to3(g["switch"], 0.0)
	root.add_child(target)
	for ring in [[SWITCH_RADIUS, "gate_bar", 0.0], [SWITCH_RADIUS * 0.62, "switch_off", 0.02]]:
		var disc := MeshInstance3D.new()
		var dc := CylinderMesh.new()
		dc.top_radius = ring[0] * Look.K
		dc.bottom_radius = ring[0] * Look.K
		dc.height = 0.04
		disc.mesh = dc
		disc.rotation.x = PI / 2                # face the camera
		disc.position.z = 0.04 + ring[2]
		disc.material_override = _mat(ring[1])
		if ring[1] == "switch_off":
			disc.name = "Light"
		target.add_child(disc)
	var post := MeshInstance3D.new()             # the switch sits on a stub back into the rock
	var pc := CylinderMesh.new()
	pc.top_radius = 0.035
	pc.bottom_radius = 0.035
	pc.height = absf(back)
	post.mesh = pc
	post.rotation.x = PI / 2
	post.position.z = back / 2.0
	post.material_override = _mat("turret_barrel")
	target.add_child(post)
	g["vis"] = bar
	g["target"] = target


func _update_visuals() -> void:
	for t in turrets:
		var pivot: Node3D = t.get("pivot")
		if pivot == null or not is_instance_valid(pivot):
			continue
		pivot.transform = Look.xform(t["pos"], t["aim"] + PI / 2, 0.0)
		pivot.translate_object_local(Vector3(0, 0.02, 0))
		pivot.visible = t["alive"]
		var holder: Node3D = t["vis"]
		holder.get_node("Dome").material_override = _mat("turret_body" if t["alive"] else "turret_dead")
		holder.get_node("Eye").visible = t["alive"] and (t["cd"] > 0.25 or int(Time.get_ticks_msec() / 120) % 2 == 0)
	for g in gates:
		var bar: MeshInstance3D = g.get("vis")
		if bar == null or not is_instance_valid(bar):
			continue
		var a: Vector2 = g["a"]
		var full: Vector2 = g["b"] - a
		var length := maxf(4.0, full.length() * (1.0 - g["slide"]))
		var z := bar.position.z
		bar.transform = Look.xform(a + full.normalized() * length * 0.5, full.angle(), z)
		bar.scale = Vector3(length * Look.K, 1, 1)
		var light: MeshInstance3D = g["target"].get_node("Light")
		# open: green; in the last two seconds it blinks to warn that the gate is closing
		var on: bool = g["open"] and (g["t"] > 2.0 or int(Time.get_ticks_msec() / 150) % 2 == 0)
		light.material_override = _mat("switch_on" if on else "switch_off")


func _splash(pos: Vector2, vel: Vector2) -> void:
	if _vis == null:
		return
	var cp := CPUParticles3D.new()
	cp.one_shot = true
	cp.explosiveness = 0.9
	cp.amount = 24
	cp.lifetime = 0.8
	cp.direction = Vector3.UP
	cp.spread = 40.0
	cp.flatness = 0.6
	cp.initial_velocity_min = 0.6
	cp.initial_velocity_max = 1.6 + vel.length() * Look.K * 0.5
	cp.gravity = Vector3(0, -gravity * Look.K, 0)
	var q := QuadMesh.new()
	q.size = Vector2(0.035, 0.035)
	q.material = _mat("drop")
	cp.mesh = q
	cp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cp.position = Look.to3(pos, 0.05)
	_vis.add_child(cp)
	cp.emitting = true
	get_tree().create_timer(1.2).timeout.connect(cp.queue_free)


static func _bounds(poly: PackedVector2Array) -> Rect2:
	var r := Rect2(poly[0], Vector2.ZERO)
	for p in poly:
		r = r.expand(p)
	return r
