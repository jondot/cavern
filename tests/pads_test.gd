extends Node
## Headless controller test:  ./run.sh test   (or --test=res://tests/pads_test.gd)
##   seats  — giving a pad to a pilot moves that pilot's InputMap joypad events to it; giving it to
##            another pilot swaps; "keys only" leaves no joypad events
##   lost   — a pilot's pad going off pauses the local match and keeps the seat; it comes back to the same pilot
##   bars   — every ship in view gets a health bar; the "just lost" part eases down after a hit
## Fake device numbers stand in for real pads (headless has none). Prints RESULT lines and TEST OK / TEST FAIL.

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.match_state = "play"
	for r in [_seats(), await _lost(), await _bars()]:
		print("RESULT ", r)
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _pad_devices(act: String) -> Array:
	var out := []
	for e in InputMap.action_get_events(act):
		if (e is InputEventJoypadButton or e is InputEventJoypadMotion) and not out.has(e.device):
			out.append(e.device)
	return out


func _seats() -> String:
	var pads: Pads = App.pads
	pads.assign(0, 5)
	pads.assign(1, 6)
	var a := _pad_devices("p0_fire") == [5] and _pad_devices("p1_fire") == [6]
	pads.assign(1, 5)   # pilot 2 takes pilot 1's pad: they swap
	var b := pads.device[1] == 5 and pads.device[0] == 6 and _pad_devices("p0_thrust") == [6]
	pads.assign(0, -1)
	var c := _pad_devices("p0_left").is_empty() and InputMap.action_get_events("p0_left").size() > 0
	return _check(a and b and c, "seats: pad events follow the pilot (%s %s %s)" % [a, b, c])


func _lost() -> String:
	var pads: Pads = App.pads
	pads.assign(0, 7)
	pads.guid[0] = "test-pad"   # a fake device has no GUID; a real one always does
	pads._on_joy(7, false)
	await get_tree().process_frame
	var paused: bool = game.pause_ui.visible and get_tree().paused
	var waiting := pads.device[0] == -1 and pads.guid[0] == "test-pad" and _pad_devices("p0_fire").is_empty()
	pads._on_joy(9, true)   # the pad comes back (Bluetooth often gives it a new number)
	var back := pads.device[0] == 9 and _pad_devices("p0_fire") == [9]
	game.set_paused(false)
	pads.rumble(0, 0.5, 0.5, 0.1)   # must be harmless on a pad that isn't there
	return _check(paused and waiting and back, "lost: pause, seat kept, same pilot again (%s %s %s)" % [paused, waiting, back])


func _bars() -> String:
	var hud: Control = game.huds[0]
	var ship: Node = game.get_ship(hud.ship_name)
	for _f in 3:
		await get_tree().process_frame
	var seen: bool = hud._shown_hp.has(str(ship.name))
	ship.health = 60.0
	await get_tree().process_frame
	await get_tree().process_frame
	var trail: float = hud._shown_hp.get(str(ship.name), 0.0)
	await get_tree().create_timer(1.0).timeout
	var later: float = hud._shown_hp.get(str(ship.name), 0.0)
	return _check(seen and trail > 0.9 and later < trail and later >= 0.6,
		"bars: drawn, lost part eases %.2f -> %.2f" % [trail, later])
