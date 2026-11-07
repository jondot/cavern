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
	elif what == "countdown":
		await get_tree().create_timer(0.6).timeout
