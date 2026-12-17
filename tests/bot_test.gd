extends Node
## Headless computer-pilot test:  ./run.sh test   (or --players=1 --test=res://tests/bot_test.gd)
## Uses the one (idle) human ship Ship_1_0 as a sitting target and adds bots with game.add_bot().
## Scenarios:
##   navigate — a bot flies from its home pad to the far side of the map (set_goal) without dying
##   refuel   — the same bot, low on fuel, goes to a pad, lands and its fuel rises
##   aim      — a bot told to shoot only the parked human hits it within 25 s
##   melee    — 3 bots + 1 human: at least one kill within 60 s (no SCRIPT ERROR: run.sh greps the log)
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.score_limit = 0                       # a quick win must not end the melee early
	var t := 0.0
	while game.match_state != "play" and t < 10.0:
		await get_tree().physics_frame
		t += 1.0 / 60.0
	var b: RefCounted = game.add_bot("normal")
	await _secs(0.2)
	for r in [await _navigate(b), await _refuel(b), await _aim(b), await _melee(b)]:
		print("RESULT ", r)
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _secs(s: float) -> void:
	for i in int(s * 60.0):
		await get_tree().physics_frame


func _never(_s: Node) -> bool:
	return false


func _navigate(b: RefCounted) -> String:
	var s: Node = game.get_ship(b.ship_name)
	b.is_enemy = _never
	# the pad farthest from where the bot starts (hover above it)
	var goal: Vector2 = s.position
	for pd in game.level.pads:
		var at: Vector2 = pd["pos"] + Vector2(0, -90)
		if at.distance_to(s.position) > goal.distance_to(s.position):
			goal = at
	var d0: float = s.position.distance_to(goal)
	var deaths: int = s.deaths
	b.set_goal(goal)
	var t := 0.0
	while t < 40.0 and s.position.distance_to(goal) > 60.0:
		await _secs(0.25)
		t += 0.25
	var there: bool = s.position.distance_to(goal) <= 60.0
	return _check(there and s.deaths == deaths and d0 > 900.0,
		"navigate: %d px in %.1f s, arrived=%s, deaths=%d" % [d0, t, there, s.deaths - deaths])


func _refuel(b: RefCounted) -> String:
	var s: Node = game.get_ship(b.ship_name)
	b.clear_goal()
	s.fuel = 30.0                              # low for the 700 px to the nearest free pad
	var deaths: int = s.deaths
	var landed := false
	var t := 0.0
	while t < 40.0 and s.fuel < 60.0:
		await _secs(0.25)
		t += 0.25
		landed = landed or s.landed
	return _check(s.fuel >= 60.0 and landed and s.deaths == deaths,
		"refuel: fuel 30 -> %d in %.1f s, landed=%s, state=%s" % [s.fuel, t, landed, b.state])


func _aim(b: RefCounted) -> String:
	var target: Node = game.get_ship("Ship_1_0")
	var s: Node = game.get_ship(b.ship_name)
	s.fuel = 100.0
	b.is_enemy = func(o: Node) -> bool: return o == target
	var hp: float = target.health
	var hits := 0
	var t := 0.0
	while t < 25.0 and hits < 3:
		await get_tree().physics_frame
		t += 1.0 / 60.0
		if target.health < hp - 0.5:
			hits += 1
		hp = target.health
	return _check(hits >= 1, "aim: %d hits on the parked ship in %.1f s" % [hits, t])


func _melee(b: RefCounted) -> String:
	b.is_enemy = Callable()
	game.add_bot("normal")
	game.add_bot("normal")
	var waited := 0
	while waited < 60 and _kills() == 0:   # usually a kill comes within 30 s; a slow machine gets longer
		await _secs(1.0)
		waited += 1
	var parts := []
	for s in game.all_ships():
		parts.append("%s k%d d%d" % [s.name.get_slice("_", 2), s.kills, s.deaths])
	return _check(game.bots.size() == 3 and _kills() >= 1,
		"melee: 3 bots + 1 human, %d s, %d kills (%s)" % [waited, _kills(), ", ".join(parts)])


func _kills() -> int:
	var k := 0
	for s in game.all_ships():
		k += s.kills
	return k
