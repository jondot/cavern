extends Node
## Headless accessibility / helpers test:  ./run.sh test   (or --test=res://tests/access_test.gd)
## Scenarios:
##   palette — "easy to tell apart" pilot colours switch App.ship_color, the shared ship material and
##             the pilot number badge; back to normal restores the style's colours
##   text    — Huge words scale the shared theme and font size overrides; Normal puts them back
##   assists — endless fuel keeps the tank full, soft landings shrink crash damage, stay level rights
##             the ship, tap to thrust latches, the aim line falls with gravity and stops at rock
##   online  — a slower game speed works locally, online forces 100 % and drops the flying helpers
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL". Settings are restored at the end.

var game: Node
var ok := true
var _saved := {}


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.set_physics_process(false)          # we drive ship inputs ourselves
	game.match_state = "play"
	for k in ["pilot_colors", "text_size", "game_speed", "help_tap", "help_fuel", "help_level", "calm_fx"]:
		_saved[k] = App.settings[k]
	for r in [_palette(), _text(), await _assists(), _online()]:
		print("RESULT ", r)
	for k in _saved:
		App.settings[k] = _saved[k]
	App.save()
	Access.reset_speed()
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _palette() -> String:
	var style0 := App.ship_color(0)
	Access.set_pilot_colors("safe")
	var safe0 := App.ship_color(0)
	var safe1 := App.ship_color(1)
	var mat := Look.material("ship0") as StandardMaterial3D
	var mat_ok := mat.albedo_color.is_equal_approx(Color("#E69F00"))
	App.team_colors = true
	var team1 := App.ship_color(1)
	App.team_colors = false
	var num: Label3D = game.get_ship("Ship_1_1")._num
	var num_ok := num.text == "2" and num.modulate.is_equal_approx(safe1)
	Access.set_pilot_colors("normal")
	var back := App.ship_color(0).is_equal_approx(style0)
	return _check(safe0.is_equal_approx(Color("#E69F00")) and safe1.is_equal_approx(Color("#56B4E9")) and mat_ok
		and team1.is_equal_approx(Color("#56B4E9")) and num_ok and back,
		"palette: safe P1 %s P2 %s, material %s, team B %s, number '%s', normal again %s" % [
			safe0.to_html(false), safe1.to_html(false), mat_ok, team1.to_html(false), num.text, back])


func _text() -> String:
	var root := VBoxContainer.new()
	add_child(root)
	var l := Ui.label("hello", 20)
	root.add_child(l)
	var big := Ui.big_button("GO", "hint", func(): pass)
	root.add_child(big)
	Access.set_text_size(2, root)
	var th := Ui.theme().default_font_size
	var fs := l.get_theme_font_size("font_size")
	var bh := big.custom_minimum_size.y
	Access.scale_text(root)                  # running again must not compound
	var fs2 := l.get_theme_font_size("font_size")
	Access.set_text_size(0, root)
	var fs0 := l.get_theme_font_size("font_size")
	var th0 := Ui.theme().default_font_size
	root.queue_free()
	return _check(th == 25 and fs == 28 and fs2 == 28 and bh > 62.0 and fs0 == 20 and th0 == 18,   # theme base 18 (ui.gd)
		"text: huge theme %d label %d (again %d) big button h %.0f; normal theme %d label %d" % [th, fs, fs2, bh, th0, fs0])


func _assists() -> String:
	var a = game.get_ship("Ship_1_0")
	a.respawn()
	await _frames(2)
	a.gravity_scale = 0.0
	a.place(Vector2(1000, 500))
	await _frames(2)
	# endless fuel: the spawn data path, then thrusting keeps the tank full
	Access.set_helper(0, "help_fuel", true)
	var spawn: Dictionary = Access.spawn_helpers(0)
	a.assist = spawn.duplicate()
	a.fuel = 100.0
	var acc: float = a.thrust_acc
	a.thrust_acc = 0.0                       # burn fuel without flying off into the rock
	a.input_bits = 4
	await _frames(30)
	var fuel_inf: float = a.fuel
	a.assist = {}
	await _frames(30)
	var fuel_norm: float = a.fuel
	a.input_bits = 0
	a.thrust_acc = acc
	Access.set_helper(0, "help_fuel", false)
	# soft landings: the same 300 px/s bump
	var rock := Node2D.new()
	add_child(rock)
	var hurt := []
	for soft in [false, true]:
		a.assist = {"soft": true} if soft else {}
		a.health = 100.0
		a._prev_vel = Vector2(0, 300)
		a.linear_velocity = Vector2.ZERO
		a._on_body_entered(rock)
		hurt.append(100.0 - a.health)
	rock.queue_free()
	# stay level
	var tilts := []
	for lvl in [false, true]:
		a.assist = {"level": true} if lvl else {}
		a.place(Vector2(1000, 500))
		await _frames(2)
		a.rotation = 0.8
		await _frames(60)
		tilts.append(absf(wrapf(a.rotation, -PI, PI)))
	a.assist = {}
	# tap to thrust
	Access.set_helper(0, "help_tap", true)
	Access.reset_taps()
	var t1 := Access.filter_input(0, 4)
	var t2 := Access.filter_input(0, 0)
	var t3 := Access.filter_input(0, 4)
	var t4 := Access.filter_input(0, 0)
	Access.set_helper(0, "help_tap", false)
	# aim line: fired sideways it drops under gravity
	a.place(Vector2(1000, 500))
	await _frames(3)
	a.rotation = PI / 2.0
	var pts: PackedVector2Array = Access.trajectory(game, a, game.BULLET_SPEED)
	var drops := pts.size() > 3 and pts[pts.size() - 1].y > pts[1].y + 5.0 and pts[pts.size() - 1].x > pts[0].x
	a.gravity_scale = 1.0
	return _check(fuel_inf >= 99.9 and fuel_norm < 99.0 and spawn.has("fuel") and hurt[1] < hurt[0] * 0.2 and hurt[0] > 20.0
		and tilts[1] < 0.3 and tilts[0] > 0.6 and t1 == 4 and t2 == 4 and t3 == 0 and t4 == 0 and drops,
		"assists: fuel endless %.1f vs %.1f; bump hurts %.1f vs soft %.1f; tilt after 1 s %.2f vs level %.2f; tap %d%d%d%d; aim %d dots, drops %s" % [
			fuel_inf, fuel_norm, hurt[0], hurt[1], tilts[0], tilts[1], t1, t2, t3, t4, pts.size(), drops])


func _online() -> String:
	App.settings["game_speed"] = 0.5
	Access.set_helper(1, "help_level", true)
	Access.apply_speed()
	var local_ts := Engine.time_scale
	var local_help := Access.spawn_helpers(1)
	App.mode = "host"
	Access.apply_speed()
	var host_ts := Engine.time_scale
	var host_help := Access.spawn_helpers(1)
	App.mode = "client"
	Access.apply_speed()
	var client_ts := Engine.time_scale
	App.mode = "local"
	Access.reset_speed()
	Access.set_helper(1, "help_level", false)
	return _check(is_equal_approx(local_ts, 0.5) and host_ts == 1.0 and client_ts == 1.0 and local_help.has("level") and host_help.is_empty(),
		"online: local speed %.2f helpers %s; host speed %.2f helpers %s; client speed %.2f" % [local_ts, local_help.keys(), host_ts, host_help.keys(), client_ts])
