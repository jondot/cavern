extends Node
## Screenshot driver for ./run.sh shots: SHOT=menu:<page> | huge:<page> | access | pause | results | powerups | weapons | tutorial | countdown
func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	var what := OS.get_environment("SHOT")
	var cur = get_node("/root/Main").current
	if what.begins_with("huge:"):   # huge:<page> — a menu page with Huge words (not saved)
		App.settings["text_size"] = 2
		Ui.restyle()
		cur.show_page(what.trim_prefix("huge:"))
	elif what.begins_with("menu:"):
		cur.show_page(what.trim_prefix("menu:"))
	elif what == "access":
		# easy-to-tell-apart pilot colours + pilot 1's aim line, Big words (not saved)
		App.settings["pilot_colors"] = "safe"
		App.settings["text_size"] = 1
		App.settings["help_aim"] = [true, true, false, false]
		Look.refresh()
		App.style_changed.emit()
		await get_tree().create_timer(2.5).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		for s in [a, b]:
			s.gravity_scale = 0.0
		a.place(Vector2(900, 620))
		b.place(Vector2(1250, 560))
		await get_tree().create_timer(0.2).timeout
		a.rotation = 1.05
		b.rotation = -0.9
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
	elif what.begins_with("at:"):   # at:x,y — pilot 1 hovers there (environment shots: water, lava, turrets)
		await get_tree().create_timer(2.0).timeout
		var xy := what.trim_prefix("at:").split(",")
		var a = cur.get_ship("Ship_1_0")
		a.gravity_scale = 0.0
		a.place(Vector2(float(xy[0]), float(xy[1])))
	elif what == "tutorial":
		# --mission=flight-school as two pilots: pilot 1 is on step 2 (thrust), pilot 2 on step 1
		App.settings["mission_pilots"] = 2
		App.mission = Missions.find("flight-school")
		get_node("/root/Main").start_game("local")
		await get_tree().create_timer(3.6).timeout
		cur = get_node("/root/Main").current
		var a = cur.get_ship("Ship_1_0")
		cur.mission._advance(a, cur.mission.tut[a.name])   # pilot 1 has turned both ways
	elif what == "countdown":
		await get_tree().create_timer(0.6).timeout
	elif what == "race":
		# --mode=race: pilot 1 heads from the start ring towards the next (highlighted) one
		await get_tree().create_timer(3.0).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		var cps: Array = cur.modes.checkpoints
		a.gravity_scale = 0.0
		a.place(cps[0]["pos"].lerp(cps[1]["pos"], 0.6))
		a.rotation = (cps[1]["pos"] - cps[0]["pos"]).angle() + PI / 2.0
		b.gravity_scale = 0.0
		b.place(cps[cps.size() - 1]["pos"] + Vector2(60, -40))
	elif what == "cargo":
		# --mode=cargo: pilot 1 has hooked the pod; pilot 2 comes to knock it loose
		await get_tree().create_timer(3.0).timeout
		var a = cur.get_ship("Ship_1_0"); var b = cur.get_ship("Ship_1_1")
		var pod: Node2D = cur.modes.pod
		a.gravity_scale = 0.0
		a.place(pod.position + Vector2(0, -50))
		b.gravity_scale = 0.0
		b.place(pod.position + Vector2(260, -120))
		b.rotation = -1.2
