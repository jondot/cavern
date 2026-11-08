extends Node
## Headless special-weapon / mystery-crate / hull test:  ./run.sh test   (or --test=res://tests/weapons_test.gd)
## Runs on low-g-arena (gravity 60). Scenarios:
##   spread — one use fires a fan of 5 bullets, recoils the ship and hurts a pilot in front
##   mines  — dropped behind; a pilot next to it is safe until it arms (1 s), then it goes off and hurts;
##            the owner can hover by its own fresh mine
##   laser  — hits a pilot through open air after the charge; a rock wall in between stops it
##   bomb   — bounces off the rock, then the 3 s fuse sets off a big blast
##   mystery — each silly effect (reverse, heavy, floaty, sputter) does its thing and wears off;
##            a good roll gives a power-up; rolls give both kinds
##   hulls  — Dart / Classic / Tank have their own stats, and each can climb in the highest map gravity
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

const ArsenalScript := preload("res://scripts/arsenal.gd")

var game: Node
var ok := true
var a: Node      # shooter
var b: Node      # target


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.set_physics_process(false)          # we drive ship inputs ourselves
	game.match_state = "play"
	a = game.get_ship("Ship_1_0")
	b = game.get_ship("Ship_1_1")
	for r in [await _spread(), await _mines(), await _laser(), await _bomb(), await _mystery(), await _hulls()]:
		print("RESULT ", r)
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _use(s: Node) -> void:
	s.input_bits = s.BIT_POWER
	await _frames(2)
	s.input_bits = 0
	await _frames(1)


func _reset(s: Node, pos: Vector2, rot := 0.0) -> void:
	## fresh, weightless ship parked at pos facing rot
	if not s.alive:
		await _frames(2)                     # a death's deferred freeze must land before the respawn
	s.respawn()
	await _frames(2)
	s.place(pos)
	s.gravity_scale = 0.0
	await _frames(2)                         # the teleport lands in _integrate_forces (rotation 0)
	s.rotation = rot
	s.angular_velocity = 0.0
	await _frames(1)


func _give(s: Node, kind: String) -> void:
	s.power = kind
	s.power_uses = ArsenalScript.SPECIALS[kind]


func _spread() -> String:
	await _reset(a, Vector2(800, 600), PI / 2)    # facing +x
	await _reset(b, Vector2(1100, 600))
	_give(a, "spread")
	var n0: int = game.arsenal.bodies(["bullet"]).size()
	await _use(a)
	var fired: int = game.arsenal.bodies(["bullet"]).size() - n0
	var recoil: bool = a.linear_velocity.x < -1.0
	await _frames(40)
	var hurt: bool = b.health < 100.0
	return _check(fired == 5 and recoil and hurt and a.power_uses == 2,
		"spread: %d bullets, recoil=%s, target hurt=%s (hp %d), uses left %d" % [fired, recoil, hurt, b.health, a.power_uses])


func _mines() -> String:
	await _reset(a, Vector2(1400, 760))
	await _reset(b, Vector2(600, 900))
	_give(a, "mines")
	await _use(a)
	var mines: Array = game.arsenal.bodies(["mine"])
	var dropped: bool = mines.size() == 1 and mines[0].position.y > a.position.y   # out of the tail
	if not dropped:
		return _check(false, "mines: none dropped")
	var m: Node = mines[0]
	a.place(Vector2(1100, 600))
	await _frames(20)
	b.place(m.position + Vector2(28, 0))      # right next to it while it is still arming
	await _frames(25)
	var safe_unarmed: bool = is_instance_valid(m) and not m.armed() and b.health == 100.0
	await _frames(30)
	var went_off: bool = not is_instance_valid(m) and b.health < 100.0
	# owner grace: hover by your own new mine
	await _reset(a, Vector2(1400, 760))
	_give(a, "mines")
	await _use(a)
	var m2: Node = game.arsenal.bodies(["mine"])[0]
	await _frames(20)
	a.place(m2.position + Vector2(0, -30))
	await _frames(70)
	var owner_safe: bool = is_instance_valid(m2) and m2.armed() and a.alive and a.health == 100.0
	return _check(dropped and safe_unarmed and went_off and owner_safe,
		"mines: dropped=%s safe while arming=%s goes off when armed=%s (target hp %d) owner grace=%s" % [dropped, safe_unarmed, went_off, b.health, owner_safe])


func _laser() -> String:
	# open air: (800,600) -> (1300,600)
	await _reset(a, Vector2(800, 600), PI / 2)
	await _reset(b, Vector2(1300, 600))
	_give(a, "laser")
	await _use(a)
	var charging: bool = b.health == 100.0                      # nothing yet: still charging
	await _frames(int(ArsenalScript.LASER_CHARGE * 60.0) + 4)
	var hit_open: bool = b.health < 100.0
	var kick: bool = a.linear_velocity.x < -1.0
	# behind the rock pillar at x 786..1009 on y = 800
	await _reset(a, Vector2(600, 800), PI / 2)
	await _reset(b, Vector2(1150, 800))
	var ray: Dictionary = game.arsenal.laser_ray(a.position, Vector2.RIGHT, a)
	var stops_at_rock: bool = not ray.is_empty() and not ray["collider"].has_method("damage") and ray["position"].x < 1010.0
	await _use(a)
	await _frames(int(ArsenalScript.LASER_CHARGE * 60.0) + 4)
	var blocked: bool = b.health == 100.0
	return _check(charging and hit_open and kick and stops_at_rock and blocked and a.power == "",
		"laser: charges first=%s hits in open air=%s recoil=%s rock stops it=%s (at x %d) target behind rock unhurt=%s" % [charging, hit_open, kick, stops_at_rock, ray.get("position", Vector2.ZERO).x, blocked])


func _bomb() -> String:
	await _reset(a, Vector2(1400, 760), PI)     # facing down at the rock below
	await _reset(b, Vector2(600, 900))
	a.gravity_scale = 0.0
	_give(a, "bomb")
	await _use(a)
	var bombs: Array = game.arsenal.bodies(["bomb"])
	if bombs.size() != 1:
		return _check(false, "bomb: none thrown")
	var bm: Node = bombs[0]
	a.place(Vector2(1100, 600))
	var bounces := 0
	var vy_prev: float = bm.linear_velocity.y
	var last_pos: Vector2 = bm.position
	var t := 0
	while is_instance_valid(bm) and t < 60 * 5:
		var vy: float = bm.linear_velocity.y
		if vy_prev > 40.0 and vy < -20.0:
			bounces += 1
		vy_prev = vy
		last_pos = bm.position
		if t == int(60 * 2.7):
			b.place(bm.position + Vector2(0, -55))   # stand next to it just before the fuse runs out
		t += 1
		await _frames(1)
	var fuse: float = t / 60.0
	var boom: bool = not is_instance_valid(bm) and fuse > 2.6 and fuse < 3.4
	var hurt: bool = b.health < 100.0
	return _check(bounces >= 1 and boom and hurt,
		"bomb: %d bounce(s), went off after %.1fs near (%d,%d), next pilot hurt=%s (hp %d)" % [bounces, fuse, last_pos.x, last_pos.y, hurt, b.health])


func _mystery() -> String:
	var parts := []
	var all_ok := true
	# reverse: pressing LEFT turns right (positive angular velocity)
	await _reset(a, Vector2(1400, 760))
	a.apply_mystery("curse:reverse")
	a.input_bits = 1
	await _frames(3)
	var rev: bool = a.curse == "reverse" and a.angular_velocity > 0.5
	a.input_bits = 0
	parts.append("reverse=%s" % rev)
	# heavy: double gravity, then it wears off after its full time
	await _reset(a, Vector2(1400, 760))
	a.apply_mystery("curse:heavy")
	var heavy: bool = a.curse == "heavy" and a.gravity_scale == 2.0 and absf(a.curse_t - ArsenalScript.CURSE_TIME) < 0.1
	a.gravity_scale = 2.0
	await _frames(int(ArsenalScript.CURSE_TIME * 60.0) + 5)
	var heavy_gone: bool = a.curse == "" and a.gravity_scale == 1.0
	parts.append("heavy=%s wears off=%s" % [heavy, heavy_gone])
	# floaty: gravity pulls the other way
	await _reset(a, Vector2(1400, 760))
	a.apply_mystery("curse:floaty")
	await _frames(30)
	var floaty: bool = a.curse == "floaty" and a.gravity_scale < 0.0 and a.linear_velocity.y < 0.0
	a.curse_t = 0.05
	await _frames(5)
	var floaty_gone: bool = a.curse == "" and a.gravity_scale == 1.0
	parts.append("floaty=%s off=%s" % [floaty, floaty_gone])
	# sputter: holding thrust, the engine cuts in and out
	await _reset(a, Vector2(1400, 760))
	a.apply_mystery("curse:sputter")
	a.input_bits = 4
	var on := 0
	var off := 0
	for i in 60:
		await _frames(1)
		if a.thrusting: on += 1
		else: off += 1
	a.input_bits = 0
	var sput: bool = on > 5 and off > 5
	a.curse_t = 0.05
	await _frames(5)
	var sput_gone: bool = a.curse == ""
	parts.append("sputter on/off %d/%d off=%s" % [on, off, sput_gone])
	# a good roll fills the empty slot; rolls give both
	await _reset(a, Vector2(1400, 760))
	a.apply_mystery("laser")
	var good: bool = a.power == "laser" and a.power_uses == ArsenalScript.SPECIALS["laser"]
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var n_bad := 0
	for i in 200:
		if ArsenalScript.roll_mystery(rng).begins_with("curse:"):
			n_bad += 1
	var mix: bool = n_bad > 50 and n_bad < 150
	parts.append("good roll=%s silly %d/200" % [good, n_bad])
	all_ok = rev and heavy and heavy_gone and floaty and floaty_gone and sput and sput_gone and good and mix
	a.respawn()
	return _check(all_ok, "mystery: " + " ".join(parts))


func _hulls() -> String:
	var gmax := 0.0
	for m in App.maps:
		var d = JSON.parse_string(App.map_text(m["id"]))
		if d is Dictionary:
			gmax = maxf(gmax, float(d.get("physics", {}).get("gravity", 0.0)))
	var parts := []
	var all_ok := gmax >= 250.0
	var li := 2
	for id in ArsenalScript.HULL_IDS:
		game._host_add_player(1, li, "T%d" % li, id)
		await _frames(2)
		var s: Node = game.get_ship("Ship_1_%d" % li)
		li += 1
		var hd: Dictionary = ArsenalScript.hull(id)
		var stats: bool = s.hull == id and is_equal_approx(s.mass, hd["mass"]) and s.ammo == hd["ammo"] \
			and s.missiles == hd["missiles"] and s.thrust_acc == hd["thrust"] and s.armour == hd["armour"]
		var margin: float = s.thrust_acc / gmax
		# hover: in the heaviest map gravity, full thrust upright must climb
		await _reset(s, Vector2(1400, 800))
		s.gravity_scale = gmax / game.gravity
		s.input_bits = 4
		await _frames(48)
		var vy: float = s.linear_velocity.y
		s.input_bits = 0
		var climbs: bool = vy < -40.0
		s.place(Vector2(600 + li * 60, 900))
		s.gravity_scale = 0.0
		var hp0: float = s.health
		s.damage(30.0, 0)
		var took: float = hp0 - s.health
		all_ok = all_ok and stats and margin > 1.5 and climbs
		parts.append("%s(stats=%s thrust/g=%.2f climb %d px/s hit30->%d)" % [id, stats, margin, -vy, took])
	return _check(all_ok, "hulls @ gravity %d: %s" % [gmax, " ".join(parts)])
