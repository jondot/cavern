extends Node
## Headless level editor test:  ./run.sh test   (or --test=res://tests/editor_test.gd)
## Scenarios:
##   export — a cave dug in code with 2 home pads, a fuel pad and a crate exports to cavern-map/1 that
##            passes App.validate_map; every solid is a simple polygon the engine can triangulate, and
##            together they cover exactly the rock (so no hole was swallowed); re-importing keeps the items
##   check  — that cave is flyable; a sealed pocket with a crate in it is not, and the crate is named
##   save   — saving writes user://maps/<id>.json, it appears in the level list at once, version goes up
##   fly    — Test fly loads it into a match: the ship spawns on its home pad and sits there unhurt;
##            leaving the match comes back to the editor with the level still there
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

var ok := true
var main: Node
var map_id := ""


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	main = get_node("/root/Main")
	map_id = str(App.settings["map_id"])
	var d := _make_cave()
	for r in [_export(d), _check_cave(d), await _save(d), await _fly()]:
		print("RESULT ", r)
	_cleanup()
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _make_cave() -> CaveDoc:
	## two tunnels joined at both ends round a rock pillar (a loop), pads on the lower floor
	var d := CaveDoc.solid(Vector2(2400, 1600))
	d.meta["name"] = "Test Cave"
	d.stroke(Vector2(500, 1000), Vector2(1900, 1000), 170.0, false)
	d.stroke(Vector2(500, 600), Vector2(1900, 600), 120.0, false)
	d.stroke(Vector2(450, 600), Vector2(450, 1000), 120.0, false)
	d.stroke(Vector2(1950, 600), Vector2(1950, 1000), 120.0, false)
	d.add_item("pad", "home", Vector2(650, 1100))
	d.add_item("pad", "home", Vector2(1750, 1100))
	d.add_item("pad", "fuel", Vector2(1200, 1100))
	d.add_item("crate", "shield", Vector2(950, 1150))
	return d


func _export(d: CaveDoc) -> String:
	var m := d.to_map()
	var valid := App.validate_map(m) and App.validate_map(JSON.parse_string(JSON.stringify(m)))
	var bad := 0
	var area := 0.0
	for s in m["solids"]:
		var p := PackedVector2Array()
		for k in range(0, s.size(), 2):
			p.append(Vector2(s[k], s[k + 1]))
		if Geometry2D.triangulate_polygon(p).is_empty() or not _simple(p):
			bad += 1
		area += absf(CaveDoc._area(p))
	var rock_area := 0.0
	var img := d.rock.convert_to_image().get_data()
	for b in img:
		if b != 0:
			rock_area += CaveDoc.CELL * CaveDoc.CELL
	var cover := area / rock_area
	var homes: Array = m["pads"].filter(func(p): return p["kind"] == "home").map(func(p): return int(p["home"]))
	var back := CaveDoc.from_map(m)
	return _check(valid and bad == 0 and absf(cover - 1.0) < 0.03 and homes == [0, 1] and m["crates"].size() == 1
		and back.items.size() == 4 and m["players"] == [2, 2],
		"export: valid=%s solids=%d bad=%d cover=%.3f homes=%s crates=%d edges=%d reimport=%d" % [valid, m["solids"].size(), bad, cover, homes, m["crates"].size(), m["edges"].size(), back.items.size()])


static func _simple(p: PackedVector2Array) -> bool:
	## no two non-neighbouring edges cross
	var n := p.size()
	for i in n:
		for j in range(i + 2, n):
			if i == 0 and j == n - 1:
				continue
			if Geometry2D.segment_intersects_segment(p[i], p[(i + 1) % n], p[j], p[(j + 1) % n]) != null:
				return false
	return true


func _check_cave(d: CaveDoc) -> String:
	var r := d.check()
	var sealed := d.copy()
	sealed.stamp(Vector2(1200, 250), 75.0, false)          # a bubble in the rock above the top tunnel
	sealed.add_item("crate", "parachute", Vector2(1200, 300))
	var r2 := sealed.check()
	var named: bool = r2["problems"].any(func(p): return p.get("item", -1) == sealed.items.size() - 1 and p["level"] == "stop")
	var texts := ", ".join(r2["problems"].map(func(p): return p["text"]))
	return _check(r["ok"] and r["problems"].is_empty() and r["loops"] >= 1 and not r2["ok"] and named,
		"check: open ok=%s problems=%d loops=%d | sealed ok=%s crate flagged=%s (%s)" % [r["ok"], r["problems"].size(), r["loops"], r2["ok"], named, texts])


func _save(d: CaveDoc) -> String:
	main.open_editor()
	await get_tree().process_frame
	var ed: Node = main.current
	ed._set_doc(d, true)
	var saved1: bool = ed.save_level(false)
	var id := str(d.meta["id"])
	var listed := App.maps.filter(func(m): return m["id"] == id)
	var saved2: bool = ed.save_level(false)
	var listed2 := App.maps.filter(func(m): return m["id"] == id)
	var on_disk := FileAccess.file_exists("%s/%s.json" % [App.USER_MAPS, id])
	return _check(saved1 and saved2 and on_disk and listed.size() == 1 and listed[0]["source"] == "made"
		and int(listed[0]["version"]) == 1 and int(listed2[0]["version"]) == 2,
		"save: id=%s file=%s listed=%d source=%s version %s -> %s" % [id, on_disk, listed.size(),
			listed[0]["source"] if listed else "-", listed[0]["version"] if listed else "-", listed2[0]["version"] if listed2 else "-"])


func _fly() -> String:
	var ed: Node = main.current
	var pad: Vector2 = ed.doc.items[0]["pos"]
	ed.test_fly()
	await get_tree().process_frame
	var game: Node = get_node_or_null("/root/Main/Game")
	if game == null:
		return _check(false, "fly: no match started")
	game.demo = false
	await get_tree().create_timer(4.0).timeout
	var ships: Array = game.all_ships()
	var s: Node = ships[0] if ships.size() > 0 else null
	var dist: float = s.position.distance_to(pad) if s else INF
	var fine: bool = s != null and s.alive and s.health >= 99.0
	var hp: float = s.health if s else -1.0
	game.leave()
	await get_tree().process_frame
	var back: bool = main.current != null and main.current.get_script() == main.LevelEditorScript and main.current.doc.items.size() == 4
	return _check(ships.size() == 1 and dist < 40.0 and fine and back,
		"fly: ships=%d on pad (%.0f px) hp=%.0f back in editor=%s" % [ships.size(), dist, hp, back])


func _cleanup() -> void:
	var dir := DirAccess.open(App.USER_MAPS)
	if dir:
		for f in dir.get_files():
			if f.begins_with("my-test-cave-"):
				dir.remove(f)
	App.refresh_maps()
	App.set_setting("map_id", map_id)    # saving selected the test level; put the old pick back
