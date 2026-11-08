extends Node
## Headless breakable-walls test:  ./run.sh test   (or --test=res://tests/terrain_test.gd)
## Scenarios:
##   wall    — a missile blast next to a wall removes rock: a point inside the rock is open air after,
##             and a ray that hit the wall now passes; the minimap's terrain_rev moved
##   plinth  — a blast right on a pad leaves the rock under the pad
##   frame   — a blast at the map's edge leaves the outer frame
##   falls   — a body resting on rock falls once the rock under it is carved
##   peers   — two separate Level instances given the same carve sequence end up with identical solids
##             (polygon hash), every piece hole-free and with a collision polygon
##   timing  — ms per carve on the biggest maps (target < 4 ms)
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

const LevelScript := preload("res://scripts/level.gd")

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.match_state = "play"
	game.level.breakable.enabled = true
	for s in game.all_ships():
		s.place(Vector2(-500, -500))       # out of the way (and out of the blasts)
		s.freeze = true
	for r in [await _wall(), await _plinth(), await _frame(), await _falls(), await _peers(), await _timing()]:
		print("RESULT ", r)
	var bad := _bad(game.level)
	print("RESULT ", _check(bad.is_empty(), "match level: every carved piece triangulates %s" % [bad]))
	print("TEST OK" if ok else "TEST FAIL")
	await get_tree().create_timer(1.0).timeout   # let the blasts' sounds and freed test levels settle, or audio leaks at exit
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _ray(a: Vector2, b: Vector2) -> Dictionary:
	var q := PhysicsRayQueryParameters2D.create(a, b, 1)
	return game.world.get_world_2d().direct_space_state.intersect_ray(q)


func _protected(lv: Node, p: Vector2) -> bool:
	var br: Node = lv.breakable
	if not Rect2(Vector2.ONE * br.FRAME, lv.size - Vector2.ONE * 2.0 * br.FRAME).grow(-60.0).has_point(p):
		return true
	for i in br._protect.size():
		if br._protect_boxes[i].grow(70.0).has_point(p):
			return true
	return false


func _wall() -> String:
	## scan from open air in eight directions for a wall well away from pads, crates and the frame
	var lv: Node = game.level
	var br: Node = lv.breakable
	var found := {}
	for y in range(200, int(lv.size.y) - 200, 97):
		for x in range(200, int(lv.size.x) - 200, 131):
			var a := Vector2(x, y)
			if br.is_rock(a) or not found.is_empty():
				continue
			for k in 8:
				var h := _ray(a, a + Vector2.from_angle(k * TAU / 8.0) * 400.0)
				if h.is_empty():
					continue
				var hp: Vector2 = h["position"]
				var n: Vector2 = h["normal"]
				var inside := hp - n * 18.0
				if a.distance_to(hp) > 60.0 and br.is_rock(inside) and not _protected(lv, hp):
					found = {"air": hp + n * 40.0, "hit": hp, "n": n, "inside": inside}
					break
	if found.is_empty():
		return _check(false, "wall: no breakable wall found to test on")
	var rev0: int = lv.terrain_rev
	var rock_before: bool = br.is_rock(found["inside"])
	var ray_before := not _ray(found["air"], found["inside"] - found["n"] * 4.0).is_empty()
	game._explode(found["hit"] + found["n"] * 6.0, -1)       # the missile blast, host side
	await _frames(3)
	var rock_after: bool = br.is_rock(found["inside"])
	var ray_after := not _ray(found["air"], found["inside"] - found["n"] * 4.0).is_empty()
	return _check(rock_before and ray_before and not rock_after and not ray_after and lv.terrain_rev > rev0 and game._carves.size() == 1,
		"wall at %s: rock %s->%s, ray blocked %s->%s, rev %d->%d, %.2f ms" % [found["hit"].round(), rock_before, rock_after, ray_before, ray_after, rev0, lv.terrain_rev, br.last_ms])


func _plinth() -> String:
	var lv: Node = game.level
	var br: Node = lv.breakable
	var pad: Dictionary = lv.pads[0]
	var under: Vector2 = pad["pos"] + Vector2(pad["width"] * 0.3, 12.0)
	var before: bool = br.is_rock(under)
	for i in 3:
		game._explode(pad["pos"] + Vector2(pad["width"] * 0.3, -4.0), -1)
		await _frames(2)
	var after: bool = br.is_rock(under)
	var hit := _ray(pad["pos"] + Vector2(0, -40), pad["pos"] + Vector2(0, 40))
	var deck_y: float = hit["position"].y if not hit.is_empty() else INF
	return _check(before and after and absf(deck_y - pad["pos"].y) < 3.0,
		"plinth: rock under pad %d before=%s after 3 blasts=%s, deck still at y=%d" % [pad["idx"], before, after, deck_y])


func _frame() -> String:
	var lv: Node = game.level
	var br: Node = lv.breakable
	var y: float = lv.size.y / 2.0
	var edge := Vector2(br.FRAME * 0.5, y)
	var before: bool = br.is_rock(edge)
	br.carve(Vector2(br.FRAME + 20.0, y), 120.0, 7)
	game.carve(Vector2(lv.size.x - 10.0, 10.0), 150.0)
	await _frames(2)
	var corner: bool = br.is_rock(Vector2(lv.size.x - 8.0, 8.0)) and br.is_rock(Vector2(lv.size.x - br.FRAME * 0.5, 120.0))
	var after: bool = br.is_rock(edge)
	return _check(before and after and corner, "frame: left edge rock before=%s after=%s, top-right corner kept=%s" % [before, after, corner])


func _falls() -> String:
	## a ball resting on fresh rock (it was asleep) drops into the crater
	var lv: Node = game.level
	var br: Node = lv.breakable
	var spot := Vector2.ZERO
	for y in range(250, int(lv.size.y) - 300, 61):
		for x in range(250, int(lv.size.x) - 250, 53):
			var a := Vector2(x, y)
			if spot != Vector2.ZERO or br.is_rock(a):
				continue
			var h := _ray(a, a + Vector2(0, 500))
			if not h.is_empty() and h["normal"].y < -0.95 and not _protected(lv, h["position"]) and br.is_rock(h["position"] + Vector2(0, 40)):
				spot = h["position"]
	if spot == Vector2.ZERO:
		return _check(false, "falls: no flat floor found")
	var b := RigidBody2D.new()
	b.collision_layer = 0
	b.collision_mask = 1
	var cs := CollisionShape2D.new()
	cs.shape = CircleShape2D.new()
	cs.shape.radius = 6.0
	b.add_child(cs)
	b.position = spot - Vector2(0, 7)
	game.fx_root.add_child(b)
	await _frames(90)
	var rest_y := b.position.y
	game.carve(spot + Vector2(0, 30), 50.0)
	await _frames(90)
	var drop := b.position.y - rest_y
	b.queue_free()
	return _check(drop > 15.0, "falls: ball on floor at %s sank %.0f px into the crater" % [spot.round(), drop])


func _bad(lv: Node) -> Array:
	var out := []
	for p in lv.breakable.solids:
		if not p.is_empty() and Geometry2D.triangulate_polygon(p).is_empty():
			out.append(p)
	return out


func _make_level(map_id: String) -> Node:
	var vp := SubViewport.new()
	vp.own_world_3d = true                 # keep its visuals out of the match
	add_child(vp)
	var lv: Node = LevelScript.new()
	vp.add_child(lv)
	lv.build(JSON.parse_string(App.map_text(map_id)))
	lv.breakable.enabled = true
	lv.breakable.feedback = false         # offscreen: no rubble or sound
	return lv


func _sequence(lv: Node, n: int, seed: int) -> Array:
	## n carves scattered over the cave, from a seeded generator (same list for every peer)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var ms := []
	for i in n:
		var p := Vector2(rng.randf_range(0, lv.size.x), rng.randf_range(0, lv.size.y))
		lv.breakable.carve(p, rng.randf_range(30.0, 90.0), rng.randi())
		ms.append(lv.breakable.last_ms)
	return ms


func _peers() -> String:
	var a := _make_level("crossroads")
	var b := _make_level("crossroads")
	var h0: int = a.breakable.state_hash()
	_sequence(a, 60, 1234)
	_sequence(b, 60, 1234)
	await _frames(2)
	var ha: int = a.breakable.state_hash()
	var hb: int = b.breakable.state_hash()
	# every live slot: simple enough to triangulate (no holes, no self-crossing) and has collision
	var bad := 0
	var live := 0
	for s in a.breakable.solids.size():
		var p: PackedVector2Array = a.breakable.solids[s]
		if p.is_empty():
			continue
		live += 1
		if Geometry2D.triangulate_polygon(p).is_empty() or a.breakable._cps[s] == null:
			bad += 1
	var shapes := 0
	for c in a.get_node("Terrain").get_children():
		if c is CollisionPolygon2D and not c.is_queued_for_deletion():
			shapes += 1
	a.breakable.reset()
	var back: bool = a.breakable.state_hash() == h0
	await _frames(3)                       # reset rebuilds the visuals; let that finish first
	a.get_parent().queue_free()
	b.get_parent().queue_free()
	return _check(ha == hb and ha != h0 and bad == 0 and shapes == live and back,
		"peers: 60 carves on two levels -> hashes %s (%x vs %x), %d pieces, %d bad, %d collision polys, reset restores=%s" % ["equal" if ha == hb else "DIFFER", ha, hb, live, bad, shapes, back])


func _timing() -> String:
	var parts := []
	var worst := 0.0
	for id in ["slalom", "cheese-cave", "treasure-hunt"]:
		var lv := _make_level(id)
		var ms: Array = _sequence(lv, 40, 99)
		var hit: Array = ms.filter(func(m): return m > 0.0)
		var avg: float = hit.reduce(func(s, m): return s + m, 0.0) / maxf(1.0, hit.size())
		var mx: float = ms.max()
		worst = maxf(worst, mx)
		parts.append("%s avg %.2f max %.2f ms" % [id, avg, mx])
		await _frames(3)                   # let its visual rebuild finish: freeing it mid-await leaks
		lv.get_parent().queue_free()
		await _frames(1)
	return _check(worst < 4.0, "timing: " + ", ".join(parts))
