extends Node
## Headless missions test:  ./run.sh test   (or --test=res://tests/missions_test.gd)
## Scenarios:
##   data     — every built-in mission file loads and validates; broken ones are refused
##   tutorial — 2-pilot co-op Flight School: pilot 1's steps advance one by one from real ship
##              state (keys pressed through the InputMap, fuel, turret down, crate taken...);
##              co-op pilots can't hurt each other; the lesson ends only when both are through
##              (pilot 2 uses SKIP THIS STEP); its stars are saved
##   mission  — Treasure Run (collect every crate) is locked-in-order work: Ring Run is locked,
##              taking all crates completes it, stars + time are saved and Ring Run opens
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var main: Node
var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	main = get_node("/root/Main")
	var c := ConfigFile.new()               # a clean mission book (other records are kept)
	c.load(Records.PATH)
	for s in c.get_sections():
		if s.begins_with("mission:"):
			c.erase_section(s)
	c.save(Records.PATH)
	for r in [_data(), await _tutorial(), await _mission()]:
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


func _hold(li: int, actions: Array) -> void:
	for a in App.ACTIONS:
		if a in actions:
			Input.action_press("p%d_%s" % [li, a])
		else:
			Input.action_release("p%d_%s" % [li, a])


func _start(id: String, pilots: int) -> void:
	## like pressing GO on the Missions page
	App.settings["mission_pilots"] = pilots
	App.mission = Missions.find(id)
	main.start_game("local")
	await _frames(3)
	game = get_node("/root/Main/Game")
	game.demo = false
	game.state_t = 0.0                      # skip the 3-2-1
	await _frames(3)


func _data() -> String:
	var list := Missions.all()
	var idx = JSON.parse_string(FileAccess.get_file_as_string("res://missions/index.json"))
	var good := Missions.find("turret-trouble")
	var bad := []
	for patch in [{"objective": {"type": "dance"}}, {"id": "../evil"}, {"stars": [{"luck": 3}]},
			{"map_patch": {"solids": []}}, {"bots": {"count": 99}}, {"objective": {"type": "survive"}}]:
		var d: Dictionary = good.duplicate(true)
		d.merge(patch, true)
		bad.append(Missions.validate(d))
	var bad_turrets: Dictionary = good.duplicate(true)
	bad_turrets["map_patch"] = {"turrets": [{"pos": [10, 10], "range": 1}]}   # App.validate_map refuses it
	var all_ok: bool = list.size() == idx["missions"].size() and list.size() >= 9 and list[0]["objective"]["type"] == "tutorial"
	return _check(all_ok and not (true in bad) and Missions.map_for(bad_turrets).is_empty(),
		"data: %d missions load, broken ones refused=%s, bad patch refused=%s" % [list.size(), not (true in bad), Missions.map_for(bad_turrets).is_empty()])


func _step(ms: Node, s: Node) -> int:
	return ms.step_of(s.name)


func _tutorial() -> String:
	await _start("flight-school", 2)
	var ms: Node = game.mission
	var a: Node = game.get_ship("Ship_1_0")
	var b: Node = game.get_ship("Ship_1_1")
	var steps := []                         # step index after each action
	var setup_ok: bool = ms != null and game.local_count == 2 and game.match_state == "play" and ms.state == "run"
	# 1 turn: both ways with the real keys
	_hold(0, ["left"]); await _frames(24)
	_hold(0, ["right"]); await _frames(48)
	_hold(0, ["left"]); await _frames(22)
	_hold(0, []); await _frames(2)
	steps.append(_step(ms, a))
	# 2 thrust: climb
	_hold(0, ["thrust"])
	for i in 90:   # until the lesson sees the climb (more would hit the roof)
		if _step(ms, a) > 1: break
		await _frames(1)
	_hold(0, []); await _frames(2)
	steps.append(_step(ms, a))
	# 3 hover: hold the ship still in the air
	a.gravity_scale = 0.0
	a.place(game.level.home_pad(a.slot)["pos"] + Vector2(0, -220))   # open air above the pad
	a.angular_velocity = 0.0
	await _frames(100)
	steps.append(_step(ms, a))
	# 4 land: back on its pad
	a.gravity_scale = 1.0
	a.rotation = 0.0
	a.place(game.level.home_pad(a.slot)["pos"] + Vector2(0, -12))
	await _frames(40)
	steps.append(_step(ms, a))
	# 5 refuel: the step drained the tank; sitting on the pad fills it
	var drained: bool = a.fuel < 50.0
	for i in 300:
		if _step(ms, a) > 4: break
		await _frames(1)
	steps.append(_step(ms, a))
	# 6 shoot: the target turret goes down to pilot 1's fire
	var ti := 0
	for t in game.level.hazards.turrets:
		if t["pos"].distance_to(a.position) < game.level.hazards.turrets[ti]["pos"].distance_to(a.position):
			ti = t["idx"]
	game.level.hazards.hit_turret(ti, 999.0, a.slot)
	await _frames(3)
	steps.append(_step(ms, a))
	# 7 missile: the real button
	_hold(0, ["missile"]); await _frames(4)
	_hold(0, []); await _frames(2)
	steps.append(_step(ms, a))
	# 8 crate: fly into the shield box
	var crate: Dictionary = game.level.crates[0]
	for c in game.level.crates:
		if c["pos"].distance_to(a.position) < crate["pos"].distance_to(a.position):
			crate = c
	a.place(crate["pos"] + Vector2(0, -14))
	await _frames(8)
	steps.append(_step(ms, a))
	# 9 power: switch the shield on
	_hold(0, ["power"]); await _frames(3)
	_hold(0, []); await _frames(2)
	steps.append(_step(ms, a))
	var a_done: bool = steps == [1, 2, 3, 4, 5, 6, 7, 8, 9]
	# co-op: friends can't hurt each other; the lesson waits for pilot 2
	var hp: float = b.health
	b.damage(30.0, a.slot)
	var no_ff: bool = b.health == hp
	var waits: bool = ms.state == "run" and _step(ms, b) == 0
	for i in Missions.STEPS.size():
		ms.skip_step()
	await _frames(3)
	var won: bool = ms.state == "won" and game.match_state == "over"
	var saved: int = Records.mission_best("flight-school")["stars"]
	return _check(setup_ok and a_done and drained and no_ff and waits and won and saved >= 1,
		"tutorial: co-op setup=%s steps=%s refuel drained=%s no friendly fire=%s waits for P2=%s complete=%s stars saved=%d" % [setup_ok, steps, drained, no_ff, waits, won, saved])


func _mission() -> String:
	var list := Missions.all()
	var ri := -1
	for i in list.size():
		if list[i]["id"] == "ring-run":
			ri = i
	var locked_before: bool = not Missions.unlocked(list, ri)
	await _start("treasure-run", 1)
	var ms: Node = game.mission
	var a: Node = game.get_ship("Ship_1_0")
	var single: bool = game.local_count == 1 and ms.goal == game.level.crates.size() and ms.kind == "crates"
	var counts := []
	for c in game.level.crates:
		a.respawn()                          # mystery boxes can be cursed: start each grab clean
		await _frames(1)
		a.gravity_scale = 0.0
		a.place(c["pos"] + Vector2(0, -14))
		for i in 30:
			if not c["present"]: break
			await _frames(1)
		counts.append(ms.done)
		if ms.state != "run": break
	await _frames(3)
	var won: bool = ms.state == "won" and game.match_state == "over"
	var best: Dictionary = Records.mission_best("treasure-run")
	var has_next := false
	for n in game._results_list.find_children("*", "Button", true, false):
		has_next = has_next or n.text.contains("NEXT MISSION")
	var open_after: bool = Missions.unlocked(Missions.all(), ri)
	var turret_still_locked: bool = not Missions.unlocked(Missions.all(), ri + 2)
	return _check(locked_before and single and won and best["stars"] >= 1 and best["time"] > 0.0 and has_next and open_after and turret_still_locked,
		"mission: next locked before=%s solo=%s crates %s complete=%s stars=%d time=%.1f next button=%s unlocked after=%s later still locked=%s" % [
			locked_before, single, counts, won, best["stars"], best["time"], has_next, open_after, turret_still_locked])
