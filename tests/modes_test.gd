extends Node
## Headless game-mode test:  ./run.sh test   (or --test=res://tests/modes_test.gd on low-g-arena)
## Scenarios:
##   race   — passing a ring out of order doesn't count; going through them in order makes laps;
##            the first finisher waits for the others, then the match ends with the fastest as
##            winner and a best lap / best race lands in records.cfg ("New record!")
##   teams  — with team hits off a team mate's shot does nothing while an enemy's hurts; enemy
##            kills add up to the team score and the team that reaches it wins
##   cargo  — a ship that hovers by the pod picks it up; the rod holds while flying; setting it
##            down on the home pad scores and puts the pod back; a hit and a death drop it
##   rules  — the gravity rule scales the physics space's gravity; cannon off strips the fire bit
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var modes: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	modes = game.modes
	game.demo = false
	game.set_physics_process(false)          # we drive ships ourselves (modes keeps ticking)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Records.PATH))   # start with an empty book
	for r in [await _race(), await _teams(), await _cargo(), await _rules()]:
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


func _start(c: Dictionary, limit := 0) -> void:
	## switch mode the way a host does, then skip the countdown
	modes.configure(c)
	game.score_limit = limit
	game.rematch()
	await _frames(2)
	game._set_state("play", "")
	for s in game.all_ships():
		s.gravity_scale = 0.0               # hold still wherever we put them
		s.input_bits = 0


func _visit(s: Node, i: int) -> void:
	s.place(modes.checkpoints[i]["pos"])
	await _frames(12)                        # ~0.2 s per ring so lap times are > 0


func _race() -> String:
	await _start({"mode": "race", "laps": 2})
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	var n: int = modes.checkpoints.size()
	await _visit(a, 2)                       # ring 2 before ring 1: doesn't count
	var skipped: bool = modes.race_of(a.name)["next"] == 1
	for lap in 2:
		for i in range(1, n) + [0]:
			await _visit(a, i)
	var ra: Dictionary = modes.race_of(a.name)
	var a_done: bool = ra["finish"] > 0.0 and ra["lap"] == 2 and ra["laps"].size() == 2 and ra["laps"][1] > 0.0
	var waits: bool = game.match_state == "play"          # b still racing
	for lap in 2:
		for i in range(1, n) + [0]:
			await _visit(b, i)
	await _frames(2)
	var over: bool = game.match_state == "over" and game.winner == "%s WINS" % str(a.pilot).to_upper()
	var best: Dictionary = Records.race_best(str(game.level.data["id"]), 2)
	var saved: bool = best["race"] > 0.0 and best["race_by"] == a.pilot and best["lap"] > 0.0
	var news: bool = modes.news.size() >= 1
	return " ".join([_check(skipped, "race out-of-order-ignored"), _check(a_done, "laps(%d, %.2fs)" % [ra["lap"], ra["finish"]]),
		_check(waits, "waits-for-others"), _check(over, "finish-ends(%s)" % game.winner),
		_check(saved, "record-saved(%.2f by %s)" % [best["race"], best["race_by"]]), _check(news, "new-record-shown")])


func _teams() -> String:
	if game.get_ship("Ship_1_2") == null:
		game._host_add_player(1, 2, "P3")     # slot 2: on slot 0's team
		await _frames(3)
	await _start({"mode": "teams", "ff": false}, 2)
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	var c = game.get_ship("Ship_1_2")
	var colours: bool = App.team_colors and App.ship_color(0) != App.ship_color(1) and modes.team(c.slot) == modes.team(a.slot)
	c.damage(30.0, a.slot)                  # team mate: no harm
	b.damage(30.0, a.slot)                  # enemy: hurts
	var ff_off: bool = c.health == 100.0 and b.health == 70.0
	var hp := "c%d b%d" % [c.health, b.health]
	c.damage(200.0, b.slot)                 # enemies can kill c
	await _frames(3)
	b.damage(200.0, a.slot)
	await _frames(3)
	var mid: bool = modes.team_score(0) == 1 and modes.team_score(1) == 1 and game.match_state == "play"
	var mid_s := "%d:%d" % [modes.team_score(0), modes.team_score(1)]
	b.respawn()
	await _frames(2)
	b.gravity_scale = 0.0
	b.damage(200.0, c.slot)                 # second red kill: red reaches 2
	await _frames(3)
	var won: bool = game.match_state == "over" and game.winner == "RED TEAM WINS"
	return " ".join([_check(colours, "team-colours"), _check(ff_off, "friendly-fire-off(%s)" % hp),
		_check(mid, "team-score(%s, then %d:%d)" % [mid_s, modes.team_score(0), modes.team_score(1)]), _check(won, "team-wins(%s)" % game.winner)])


func _hover_at_pod(s: Node) -> void:
	s.place(modes.pod.position + Vector2(0, -48))
	await _frames(6)


func _cargo() -> String:
	await _start({"mode": "cargo"}, 3)
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	var pod: RigidBody2D = modes.pod
	var spawn: Vector2 = modes.pod_spawn
	await _frames(30)                         # the pod settles on its rock
	await _hover_at_pod(a)
	var grabbed: bool = modes.carrier == a.name
	# fly: thrust up for a second with gravity on, the pod hanging below
	a.gravity_scale = 1.0
	var rod: float = a.position.distance_to(pod.position)
	a.input_bits = 4
	await _frames(60)
	a.input_bits = 0
	var rod2: float = a.position.distance_to(pod.position)
	var lift: float = spawn.y - pod.position.y
	var holds: bool = modes.carrier == a.name and absf(rod2 - rod) < 8.0 and lift > 30.0
	# set it down on the home pad: move ship and pod together (the rod keeps its length)
	a.gravity_scale = 0.0
	var pad: Vector2 = game.level.home_pad(a.slot)["pos"]
	var off: Vector2 = pod.position - a.position
	a.place(pad + Vector2(0, -40) - off)
	PhysicsServer2D.body_set_state(pod.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, Transform2D(0.0, pad + Vector2(0, -40)))
	PhysicsServer2D.body_set_state(pod.get_rid(), PhysicsServer2D.BODY_STATE_LINEAR_VELOCITY, Vector2.ZERO)
	await _frames(4)
	var scored: bool = int(modes.cargo.get(a.name, 0)) == 1 and modes.carrier == "" and pod.position.distance_to(spawn) < 30.0
	# a hit from another pilot knocks it loose
	await _frames(70)                         # regrab cooldown
	await _hover_at_pod(a)
	var regrab: bool = modes.carrier == a.name
	a.damage(10.0, b.slot)
	await _frames(3)
	var hit_drop: bool = modes.carrier == ""
	# and so does dying
	await _frames(70)
	await _hover_at_pod(a)
	var held: bool = modes.carrier == a.name
	a.damage(999.0, -1)
	await _frames(3)
	var death_drop: bool = modes.carrier == "" and not a.alive
	return " ".join([_check(grabbed, "grab"), _check(holds, "rod-holds(%.0f->%.0f px, pod up %.0f)" % [rod, rod2, lift]),
		_check(scored, "delivery-scores"), _check(regrab and hit_drop, "hit-drops"), _check(held and death_drop, "death-drops")])


func _rules() -> String:
	var space: RID = game.world.get_world_2d().space
	await _start({"mode": "dogfight", "gravity": 2, "cannon": false})
	var g_high: float = PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY)
	var high: bool = is_equal_approx(g_high, modes.base_gravity * 1.5) and is_equal_approx(game.gravity, g_high)
	var no_gun: bool = modes.filter_bits(game.get_ship("Ship_1_0"), 8 | 16 | 4) == 16 | 4
	await _start({"mode": "dogfight", "gravity": 0})
	var g_low: float = PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY)
	var low: bool = is_equal_approx(g_low, modes.base_gravity * 0.5)
	return " ".join([_check(high, "rules gravity-high(%.0f)" % g_high), _check(low, "gravity-low(%.0f)" % g_low),
		_check(no_gun, "cannon-off")])
