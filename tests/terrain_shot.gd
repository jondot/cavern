extends Node
## Screenshot driver for breakable walls (docs/game_carve_*.png):
##   SHOT=before|after  --autostart --players=1 --map=ID --test=res://tests/terrain_shot.gd --snap=FILE --warmup=5
## Parks pilot 1 at CARVE_AT (env "x,y", px) and, for "after", blasts a short tunnel into the wall to its right.

func _ready() -> void:
	await get_tree().create_timer(1.0).timeout
	var game = get_node("/root/Main").current
	game.demo = false
	var at := OS.get_environment("CARVE_AT").split(",")
	var p := Vector2(float(at[0]), float(at[1])) if at.size() == 2 else Vector2(1300, 900)
	var dir := Vector2.from_angle(float(OS.get_environment("CARVE_DIR")) if OS.get_environment("CARVE_DIR") != "" else 0.0)
	var s = game.get_ship("Ship_1_0")
	s.gravity_scale = 0.0
	s.place(p)
	if OS.get_environment("SHOT") != "after":
		return
	await get_tree().create_timer(0.8).timeout
	# walk along the ray: blast where it meets rock, then again a bit further in, like a missile salvo
	var space = game.world.get_world_2d().direct_space_state
	var from := p
	for i in 4:
		var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters2D.create(from, from + dir * 900.0, 1))
		if hit.is_empty():
			break
		game._explode(hit["position"] - dir * 4.0, -1, game.MISSILE_RADIUS, 0.0)   # no damage: the pilot stays in frame
		game._fx(hit["position"], true)
		from = hit["position"] - dir * 20.0
		await get_tree().create_timer(0.35).timeout
	s.place(p)
