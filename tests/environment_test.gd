extends Node
## Headless level-environment test:  ./run.sh test   (or --test=res://tests/environment_test.gd)
## Local scenarios (run on low-g-arena; zones, a turret and a gate are added at runtime):
##   validate — App.validate_map takes the built-in hazard maps and refuses broken zone/turret/gate data
##   water    — a ship sinks much slower in water than in air, and the current pushes it along
##   wind     — a wind zone pushes a ship sideways
##   lava     — sitting in lava hurts
##   turret   — the lead solution hits a moving target; a turret leaves a ship hidden behind rock
##              alone and hits one in line of sight
##   gate     — shooting the switch opens the gate, and it closes again after open_time
## Loopback mode (run.sh starts a host and a client with --map=turret-fortress):
##   host     — opens gate 1 before the client joins (late-join sync), then gate 0 once it has joined
##   client   — sees gate 1 open on joining, then gate 0 open (RPC) and close again (RPC)
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	var args: Dictionary = get_node("/root/Main").args
	if args.has("host"):
		await _net_host()
		return
	if args.has("join"):
		await _net_client()
		return
	game.demo = false
	game.set_physics_process(false)          # we drive the ships ourselves
	game.match_state = "play"
	for r in [_validate(), await _water(), await _wind(), await _lava(), await _turret(), await _gate()]:
		print("RESULT ", r)
	_finish()


func _finish() -> void:
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _ship(name: String, at: Vector2, gscale := 1.0) -> Node:
	var s = game.get_ship(name)
	await _frames(2)                     # a death's deferred freeze must land before we respawn
	s.respawn()                          # full health, alive, unfrozen
	await _frames(2)
	s.gravity_scale = gscale
	s.place(at)
	s.linear_velocity = Vector2.ZERO
	s.angular_velocity = 0.0
	await _frames(2)                     # the teleport lands, and the old spot's zones let go
	return s


func _hz() -> Node:
	return game.level.hazards


func _validate() -> String:
	var good := true
	for id in ["flooded-grotto", "wind-tunnel", "lava-lake", "turret-fortress", "castle-clash"]:
		var d: Variant = JSON.parse_string(App.map_text(id))
		good = good and d is Dictionary and App.validate_map(d)
	var base: Dictionary = JSON.parse_string(App.map_text("low-g-arena"))
	var bad := [
		{"zones": [{"kind": "acid", "polygon": [0, 0, 100, 0, 100, 100]}]},
		{"zones": [{"kind": "water", "polygon": [0, 0, 100, 0, 100]}]},
		{"zones": [{"kind": "wind", "polygon": [0, 0, 100, 0, 100, 100], "flow": [1e9, 0]}]},
		{"turrets": [{"pos": [100, 100], "angle": 0, "hp": -5}]},
		{"turrets": [{"pos": ["x", 100]}]},
		{"gates": [{"a": [100, 100], "b": [100, 100], "switch": [50, 50]}]},
		{"gates": [{"a": [100, 100], "b": [300, 100]}]},
		{"zones": "lots"},
	]
	var refused := 0
	for extra in bad:
		var d := base.duplicate(true)
		d.merge(extra, true)
		if not App.validate_map(d):
			refused += 1
	return _check(good and refused == bad.size(), "validate: hazard maps accepted=%s, broken data refused %d/%d" % [good, refused, bad.size()])


func _water() -> String:
	_hz().add_zone({"kind": "water", "polygon": [2000, 600, 2400, 600, 2400, 1000, 2000, 1000], "flow": [120, 0]})
	await _frames(2)
	var a = await _ship("Ship_1_0", Vector2(1250, 560))
	await _frames(60)
	var air: Vector2 = a.linear_velocity
	a = await _ship("Ship_1_0", Vector2(2150, 660))
	await _frames(60)
	var water: Vector2 = a.linear_velocity
	var wet: bool = _hz().in_zone("water", a.position)
	return _check(wet and water.y < air.y * 0.4 and water.x > 25.0,
		"water: sink %.1f px/s vs %.1f in air, current push %.1f px/s, in water=%s" % [water.y, air.y, water.x, wet])


func _wind() -> String:
	_hz().add_zone({"kind": "wind", "polygon": [1100, 500, 1400, 500, 1400, 760, 1100, 760], "flow": [150, 0]})
	await _frames(2)
	var a = await _ship("Ship_1_0", Vector2(1150, 600))
	await _frames(40)
	var v: Vector2 = a.linear_velocity
	return _check(v.x > 50.0, "wind: pushed sideways at %.1f px/s (falling %.1f)" % [v.x, v.y])


func _lava() -> String:
	_hz().add_zone({"kind": "lava", "polygon": [1500, 600, 1750, 600, 1750, 800, 1500, 800]})
	await _frames(2)
	var a = await _ship("Ship_1_0", Vector2(1620, 650))
	var hp0: float = a.health
	await _frames(60)
	var lost: float = hp0 - a.health
	a = await _ship("Ship_1_0", Vector2(700, 1000))   # out of the lava again
	return _check(lost > 20.0, "lava: lost %.0f hp in 1 s" % lost)


func _turret() -> String:
	# the lead solution: fly a bullet along it and it meets the moving target
	var from := Vector2(0, 0)
	var tgt := Vector2(300, -100)
	var tv := Vector2(60, 20)
	var g := Vector2(0, 60)
	var v: Vector2 = _hz().lead(from, 520.0, tgt, tv, g)
	var miss := INF
	for i in 400:
		var t := i / 200.0
		miss = minf(miss, (from + v * t + 0.5 * g * t * t).distance_to(tgt + tv * t))
	# a turret on the floor under the little boulder in the middle of the arena
	var space: PhysicsDirectSpaceState2D = game.level.get_world_2d().direct_space_state
	var hit := space.intersect_ray(PhysicsRayQueryParameters2D.create(Vector2(1400, 1120), Vector2(1400, 1500), 1))
	var floor_y: float = hit["position"].y if hit else 1235.0
	var ti: int = _hz().add_turret({"pos": [1400, floor_y], "angle": -90, "range": 700})
	var t: Dictionary = _hz().turrets[ti]
	# hidden: straight above the boulder
	var a = await _ship("Ship_1_0", Vector2(1400, 940), 0.0)
	var hp0: float = a.health
	for i in 180:
		await _frames(1)
		a.place(Vector2(1400, 940))
	var hidden_shots: int = t["shots"]
	var hidden_ok: bool = a.health == hp0 and hidden_shots == 0
	# in line of sight, off to the side
	a = await _ship("Ship_1_0", Vector2(1200, 1000), 0.0)
	hp0 = a.health
	var frames := 0
	while frames < 300 and a.health >= hp0:
		await _frames(1)
		frames += 1
		a.place(Vector2(1200, 1000))
	var hit_ok: bool = a.health < hp0
	_hz().set_turret(ti, false)              # stand it down so it leaves the next scenarios alone
	_hz().turrets[ti]["t"] = 999.0
	a.gravity_scale = 1.0
	a = await _ship("Ship_1_0", Vector2(300, 1260))
	return _check(miss < 4.0 and hidden_ok and hit_ok,
		"turret: lead miss %.1f px, behind rock shots=%d hp kept=%s, in sight hit after %.1f s (shots %d)"
		% [miss, hidden_shots, hidden_ok, frames / 60.0, t["shots"]])


func _gate() -> String:
	var gi: int = _hz().add_gate({"a": [2300, 880], "b": [2300, 1080], "switch": [2150, 950], "open_time": 1.5})
	await _frames(2)
	var closed0: bool = _hz().gate_closed(gi)
	var a = await _ship("Ship_1_0", Vector2(2150, 1040), 0.0)   # right under the switch, nose up
	game.server_fire(a, "bullet")
	await _frames(45)
	var opened: bool = not _hz().gate_closed(gi)
	await _frames(int(1.5 * 60.0) + 75)
	var closed1: bool = _hz().gate_closed(gi)
	a.gravity_scale = 1.0
	return _check(closed0 and opened and closed1, "gate: closed=%s, opened by a shot=%s, closed again=%s" % [closed0, opened, closed1])


# ------------------------------------------------------------------ loopback (host + client)

func _net_host() -> void:
	while game.level == null:
		await _frames(1)
	_hz().hit_switch(1, 0)                  # opened before anyone joins: late joiners must get it
	_hz().gates[1]["t"] = 30.0               # and keep it open while the client connects
	var waited := 0.0
	while multiplayer.get_peers().is_empty() and waited < 20.0:
		await get_tree().create_timer(0.25).timeout
		waited += 0.25
	await get_tree().create_timer(1.5).timeout
	_hz().hit_switch(0, 0)                  # opened while the client watches: an RPC
	print("RESULT ", _check(not multiplayer.get_peers().is_empty(),
		"host: gate 1 opened before the client joined, gate 0 opened while it watches"))
	while not multiplayer.get_peers().is_empty() and waited < 40.0:
		await get_tree().create_timer(0.25).timeout
		waited += 0.25
	_finish()


func _net_client() -> void:
	var waited := 0.0
	while (game.level == null or _hz().gates.size() < 2) and waited < 15.0:
		await _frames(1)
		waited += 1.0 / 60.0
	if game.level == null or _hz().gates.size() < 2:
		print("RESULT ", _check(false, "client: never got the gated map"))
		_finish()
		return
	await get_tree().create_timer(1.0).timeout
	var synced: bool = _hz().gates[1]["open"]
	var opened := false
	var closed := false
	waited = 0.0
	while waited < 15.0 and not closed:
		await get_tree().create_timer(0.1).timeout
		waited += 0.1
		if _hz().gates[0]["open"]:
			opened = true
		elif opened:
			closed = true
	print("RESULT ", _check(synced and opened and closed,
		"client: late-join gate open=%s, gate opened by RPC=%s, closed by RPC=%s" % [synced, opened, closed]))
	_finish()
