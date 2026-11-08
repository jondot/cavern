extends Node
## Headless power-up test:  ./run.sh test   (or --test=res://tests/powerup_test.gd)
## Scenarios:
##   pickup — flying into a shield crate gives you the power-up and hides the crate; a full ship
##            leaves an ammo crate alone; the crate comes back after its respawn time
##   shield — using it blocks damage for 5 s, then it runs out and damage counts again
##   chute  — a ship dropped from high up falls slowly under the canopy and lands without damage,
##            where the same drop without one hurts
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.set_physics_process(false)          # we drive ship inputs ourselves
	game.match_state = "play"
	for r in [await _pickup(), await _shield(), await _chute()]:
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
		game._host_crates(1.0 / 60.0)


func _use(s: Node) -> void:
	s.input_bits = s.BIT_POWER
	await _frames(2)
	s.input_bits = 0
	await _frames(1)


func _pickup() -> String:
	var a = game.get_ship("Ship_1_0")
	a.respawn()
	a.gravity_scale = 0.0
	var lv: Node = game.level
	var si: int = lv.add_crate({"pos": [1100, 615], "kind": "shield", "respawn": 1.0})
	var ai: int = lv.add_crate({"pos": [900, 615], "kind": "ammo", "respawn": 1.0})
	await _frames(1)
	a.place(Vector2(900, 600))            # full of ammo: the ammo crate stays put
	await _frames(4)
	var ammo_left: bool = lv.crates[ai]["present"]
	a.place(Vector2(1100, 600))
	await _frames(4)
	var got: bool = a.power == "shield" and not lv.crates[si]["present"]
	a.place(Vector2(700, 600))
	await _frames(75)
	var back: bool = lv.crates[si]["present"]
	return _check(ammo_left and got and back, "pickup: full ship skips ammo=%s, shield taken=%s, crate back=%s" % [ammo_left, got, back])


func _shield() -> String:
	var a = game.get_ship("Ship_1_0")
	a.place(Vector2(700, 600))
	a.power = "shield"
	await _use(a)
	var up: bool = a.shield_t > 4.5 and a.power == ""
	var hp0: float = a.health
	a.damage(40.0, 1)
	var blocked: bool = a.health == hp0
	await _frames(int(a.SHIELD_TIME * 60.0) + 10)
	var gone: bool = a.shield_t <= 0.0
	a.damage(40.0, 1)
	var hurts: bool = a.health < hp0
	a.respawn()
	return _check(up and blocked and gone and hurts, "shield: up=%s blocks=%s expires=%s then hurts=%s" % [up, blocked, gone, hurts])


func _drop(with_chute: bool) -> Array:
	## drop from 350 px above home pad 0 with a heavier gravity; returns [max fall speed, damage]
	var a = game.get_ship("Ship_1_0")
	await _frames(2)                     # a death's deferred freeze must land before we respawn
	a.respawn()
	await _frames(2)
	a.gravity_scale = 2.5
	a.place(Vector2(300, 950))
	a.linear_velocity = Vector2.ZERO
	await _frames(6)                     # off the pad: no longer "landed"
	if with_chute:
		a.power = "parachute"
		await _use(a)
	var hp0: float = a.health
	var vmax := 0.0
	for i in 60 * 12:
		await _frames(1)
		vmax = maxf(vmax, a.linear_velocity.y)
		if i > 10 and (a.landed or not a.alive):
			break
	var dmg: float = hp0 - a.health if a.alive else hp0
	a.gravity_scale = 1.0
	return [vmax, dmg]


func _chute() -> String:
	var plain: Array = await _drop(false)
	var soft: Array = await _drop(true)
	var a = game.get_ship("Ship_1_0")
	await _frames(30)
	var shut: bool = not a.chute     # canopy goes away once down
	a.respawn()
	return _check(soft[0] < 70.0 and soft[1] <= 0.0 and plain[1] > 0.0 and shut,
		"chute: fall %d px/s vs %d, damage %d vs %d, canopy packed away=%s" % [soft[0], plain[0], soft[1], plain[1], shut])
