extends Node
## Headless missile behaviour test:  ./run.sh test   (or --test=res://tests/missile_test.gd)
## Low-G Arena, two ships. Scenarios:
##   hit    — target hovers; a missile launched off-axis must home in and hurt it
##   cruise — same crossing target, flying straight: it gets hit
##   evade  — target breaks into a hard turn as the missile closes; it should survive
##   rock   — target hides behind an island; the missile must lose its lock
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var ok := true
var _at_min := ""


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.set_physics_process(false)          # we drive ship inputs ourselves
	for r in [await _run("hit"), await _run("cruise"), await _run("evade"), await _run("rock")]:
		print("RESULT ", r)
	print("TEST OK" if ok else "TEST FAIL")
	get_tree().quit(0 if ok else 1)


func _run(mode: String) -> String:
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	for s in [a, b]:
		s.respawn()
		s.gravity_scale = 0.0
	await get_tree().physics_frame
	a.place(Vector2(1050, 650))
	b.place({"hit": Vector2(1700, 700), "cruise": Vector2(1750, 480), "evade": Vector2(1750, 480), "rock": Vector2(1950, 650)}[mode])
	await get_tree().physics_frame
	await get_tree().physics_frame
	if mode == "evade" or mode == "cruise":
		b.linear_velocity = Vector2(0, 280)    # crossing the missile's path
	a.rotation = deg_to_rad(90 - 25)      # nose 25 deg off the target
	b.rotation = 0.0
	var hp0: float = b.health
	game.server_fire(a, "missile")
	var m = null
	for p in game._projectiles.values():
		m = p
	var locked_at_launch: bool = m.target_name == b.name
	var min_d := INF
	_at_min = ""
	var lost := false
	var t := 0.0
	while t < 7.0:
		await get_tree().physics_frame
		t += 1.0 / 60.0
		if not is_instance_valid(m) or m.is_queued_for_deletion():
			break
		var d: float = m.position.distance_to(b.position)
		if d < min_d:
			min_d = d
			_at_min = "speed=%d fuel=%.2f" % [m.linear_velocity.length(), m.motor]
		if m.target_name == "":
			lost = true
		match mode:
			"evade":
				# break hard across the missile's path when it gets close, full thrust
				# a pilot's break: nose perpendicular to the missile's line of sight, full thrust
				var los: Vector2 = (b.position - m.position).normalized()
				var perp := los.orthogonal()
				if perp.dot(b.linear_velocity) < 0.0:
					perp = -perp
				var want := perp.angle() + PI / 2       # ship nose is Vector2.UP.rotated(rotation)
				var err := angle_difference(b.rotation, want)
				b.input_bits = (2 if err > 0.1 else (1 if err < -0.1 else 0)) | (4 if d < 450.0 else 0)
			"rock":
				b.input_bits = 0
				if t > 0.4 and t < 0.42:
					b.place(Vector2(1950, 920))     # duck behind the island
			_:
				b.input_bits = 0
	b.input_bits = 0
	var dmg: float = hp0 - b.health
	var hit: bool = b._last_hitter == a.slot
	var res := "%s lock=%s min_dist=%d dmg=%d missile_hit=%s lost_lock=%s t=%.1f (%s)" % [mode, locked_at_launch, min_d, dmg, hit, lost, t, _at_min]
	match mode:
		"hit": ok = ok and locked_at_launch and hit and dmg > 30.0
		"cruise": ok = ok and hit
		"evade": ok = ok and locked_at_launch and not hit
		"rock": ok = ok and lost
	return res
