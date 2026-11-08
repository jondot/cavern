extends Node
## Host side of the modes loopback check in `./run.sh check` (host: --host --mode=race --map=low-g-arena).
## Once a client has joined: the host's ship flies one race lap by teleporting through the rings,
## then the host switches to Cargo and picks the pod up. The client's --trace must then show
## "race=Ship_1_0:L1" and later "pod=Ship_1_0" (mirrored through modes.gd's RPCs).

func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	var game: Node = get_node("/root/Main/Game")
	var modes: Node = game.modes
	for i in 60:                                 # wait up to 6 s for a client's ship
		if game.all_ships().any(func(s): return not str(s.name).begins_with("Ship_1_")):
			break
		await get_tree().create_timer(0.1).timeout
	await get_tree().create_timer(1.0).timeout
	var me: Node = game.get_ship("Ship_1_0")
	game.demo = false
	me.gravity_scale = 0.0
	var n: int = modes.checkpoints.size()
	for i in range(1, n) + [0]:
		me.place(modes.checkpoints[i]["pos"])
		await get_tree().create_timer(0.25).timeout
	print("host race ", modes.trace_text())
	await get_tree().create_timer(2.0).timeout
	modes.configure({"mode": "cargo"})
	await get_tree().create_timer(0.5).timeout
	me.place(modes.pod.position + Vector2(0, -48))
	await get_tree().create_timer(0.5).timeout
	print("host cargo ", modes.trace_text())
