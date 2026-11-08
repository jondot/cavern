extends Node
## Screenshot driver for ./run.sh shots: SHOT=menu:<page> | pause | results | powerups | weapons | countdown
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
	elif what == "weapons":
		# Dart lasers a Tank that just took a silly "heavy" mystery crate; mines and a bouncy bomb about
		await get_tree().create_timer(2.6).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		for s in [a, b]:
			s.gravity_scale = 0.0
		a.place(Vector2(1180, 640))
		b.place(Vector2(1480, 610))
		await get_tree().create_timer(0.2).timeout
		a.rotation = PI / 2 - 0.1
		b.rotation = -0.4
		for k in ["mines", "mines", "bomb"]:
			b.power = k; b.power_uses = 1; b.use_power()
			await get_tree().create_timer(0.3).timeout
		b.apply_mystery("curse:heavy")
		b.gravity_scale = 0.0
		await get_tree().create_timer(0.4).timeout
		a.power = "laser"; a.power_uses = 3; a.use_power()
		for i in 23:                     # the charge, then the beam fires...
			await get_tree().physics_frame
		get_tree().paused = true         # ...and the frame holds still for the snap (its timer still runs)
	elif what == "countdown":
		await get_tree().create_timer(0.6).timeout
