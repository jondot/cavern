extends Node
## Screenshot driver for ./run.sh shots: SHOT=menu:<page> | pause | results | countdown
func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	var what := OS.get_environment("SHOT")
	var cur = get_node("/root/Main").current
	if what.begins_with("menu:"):
		cur.show_page(what.trim_prefix("menu:"))
	elif what == "pause":
		await get_tree().create_timer(3.0).timeout
		cur.set_paused(true)
	elif what == "results":
		await get_tree().create_timer(3.5).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		a.kills = 4; b.kills = 2; b.deaths = 4; a.deaths = 1
		cur.score_limit = 5
		b.damage(999.0, a.slot)
	elif what == "powerups":
		# pilot 1 hovers by a crate under a shield; pilot 2 floats down to its pad on a parachute
		await get_tree().create_timer(3.0).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		a.gravity_scale = 0.0
		a.place(Vector2(1300, 930))
		a.rotation = 0.3
		a.shield_t = 5.0
		b.place(Vector2(2500, 1120))
		b.power = "parachute"
		b.use_power()
	elif what.begins_with("at:"):   # at:x,y — pilot 1 hovers there (environment shots: water, lava, turrets)
		await get_tree().create_timer(2.0).timeout
		var xy := what.trim_prefix("at:").split(",")
		var a = cur.get_ship("Ship_1_0")
		a.gravity_scale = 0.0
		a.place(Vector2(float(xy[0]), float(xy[1])))
	elif what == "countdown":
		await get_tree().create_timer(0.6).timeout
