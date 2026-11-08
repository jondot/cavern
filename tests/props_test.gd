extends Node
## Headless cave-props test:  ./run.sh test   (or --test=res://tests/props_test.gd)
## Scenarios (the match map dressed in Luminara, whose style has a `props` block):
##   built   — the level built props, and light shafts
##   same    — a second build on the same map and style places every prop identically (peers agree)
##   clear   — no prop stands on a pad deck or next to a crate
##   carve   — a blast at a prop's rock hides it (and the props around it)
##   none    — a style without `props` builds none
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var game: Node
var ok := true


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.demo = false
	game.match_state = "play"
	game.level.breakable.enabled = true
	for s in game.all_ships():
		s.place(Vector2(-500, -500))
		s.freeze = true
	var old := App.style_index
	App.set_style(_style("luminara"))
	await _frames(4)
	for r in [_built(), _same(), _clear(), await _carve()]:
		print("RESULT ", r)
	App.set_style(_style("umbra"))
	await _frames(4)
	print("RESULT ", _check(game.level.props == null, "none: umbra has no props block, level.props = %s" % [game.level.props]))
	App.set_style(old)
	await _frames(4)
	print("TEST OK" if ok else "TEST FAIL")
	await get_tree().create_timer(1.0).timeout
	Sound.quit(0 if ok else 1)


func _style(id: String) -> int:
	for i in App.styles.size():
		if App.styles[i]["id"] == id:
			return i
	return 0


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _shafts(p: Node) -> int:
	return p.get_children().filter(func(c): return c.name.begins_with("Shaft")).size()


func _built() -> String:
	var p: Props = game.level.props
	if p == null:
		return _check(false, "built: no props node")
	return _check(p.count() > 30 and _shafts(p) > 0, "built: %d props in %d kinds, %d light shafts" % [p.count(), p._sets.size(), _shafts(p)])


func _same() -> String:
	var a: Props = game.level.props
	var b := Props.new()
	b.build(game.level, App.style()["props"])
	var same := a._sets.size() == b._sets.size()
	for i in mini(a._sets.size(), b._sets.size()):
		var ma: MultiMesh = a._sets[i]["mm"]
		var mb: MultiMesh = b._sets[i]["mm"]
		same = same and ma.instance_count == mb.instance_count
		for j in mini(ma.instance_count, mb.instance_count):
			same = same and ma.get_instance_transform(j).is_equal_approx(mb.get_instance_transform(j))
	var n := b.count()
	b.free()
	return _check(same, "same: a second build placed the same %d props" % n)


func _clear() -> String:
	var p: Props = game.level.props
	var bad := []
	for s in p._sets:
		for a in s["anchors"]:
			for pad in game.level.pads:
				if absf(a.x - pad["pos"].x) < pad["width"] / 2.0 and absf(a.y - pad["pos"].y) < 20.0:
					bad.append(a)
			for c in game.level.crates:
				if a.distance_to(c["pos"]) < 30.0:
					bad.append(a)
	return _check(bad.is_empty(), "clear: props on pads or crates: %s" % [bad])


func _carve() -> String:
	var lv: Node = game.level
	var p: Props = lv.props
	# a prop well away from protected rock
	var target := Vector2.INF
	for s in p._sets:
		for a in s["anchors"]:
			if target == Vector2.INF and a.x > 150 and a.y > 150 and a.x < lv.size.x - 150 and a.y < lv.size.y - 150 \
					and not _near_protected(lv, a):
				target = a
	if target == Vector2.INF:
		return _check(false, "carve: no prop to test on")
	var h0 := p.hidden
	game.carve(target, 60.0)
	await _frames(3)
	var still := false
	for s in p._sets:
		for a in s["anchors"]:
			if a.distance_to(target) < 20.0:
				still = true
	return _check(p.hidden > h0 and not still, "carve at %s: %d props hidden, any left there: %s" % [target.round(), p.hidden - h0, still])


func _near_protected(lv: Node, a: Vector2) -> bool:
	var br: Node = lv.breakable
	for i in br._protect.size():
		if br._protect_boxes[i].grow(90.0).has_point(a):
			return true
	return false
