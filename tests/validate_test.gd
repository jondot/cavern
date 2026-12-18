extends Node
## Headless map-safety + release test:  ./run.sh test   (or --test=res://tests/validate_test.gd)
## Maps come from untrusted web servers and hosts, so App.validate_map (with MapLimits) must reject
## oversize and malformed maps before they reach physics / CSG, and the network / download paths
## must refuse oversize text before parsing it. Also checks the credits page and version string.
## Prints RESULT lines and "TEST OK" / "TEST FAIL".

var ok := true


func _check(cond: bool, what: String) -> void:
	print("RESULT %s %s" % ["pass" if cond else "FAIL", what])
	ok = ok and cond


func _ready() -> void:
	await get_tree().create_timer(0.3).timeout
	var idx = JSON.parse_string(FileAccess.get_file_as_string("res://maps/index.json"))
	var n_builtin := 0
	for m in App.maps:
		if m["source"] == "built-in":
			n_builtin += 1
	_check(n_builtin == idx["maps"].size(), "every built-in map passes the limits (%d/%d)" % [n_builtin, idx["maps"].size()])
	var no_pic := []
	for m in App.maps:
		if m["source"] == "built-in":
			var md: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(m["path"]))
			if not ResourceLoader.exists(MapThumb.THUMBS % [md["id"], int(md.get("version", 1))]):
				no_pic.append(md["id"])
	_check(no_pic.is_empty(), "every built-in map has its picture (./run.sh thumbs), missing: %s" % [no_pic])

	var base: Dictionary = JSON.parse_string(App.map_text("low-g-arena"))
	_check(App.validate_map(base), "a normal map is accepted")
	_reject(base, func(d): d["size"] = [1e7, 3000], "huge map size")
	_reject(base, func(d): d["size"] = [50, 50], "tiny map size")
	_reject(base, func(d): d["solids"] = _many(MapLimits.MAX_SOLIDS + 1, [0, 0, 10, 0, 10, 10]), "too many solids")
	_reject(base, func(d): d["solids"] = [_poly(MapLimits.MAX_POLY_POINTS + 1)], "too many points in one polygon")
	_reject(base, func(d): d["solids"] = _many(40, _poly(MapLimits.MAX_TOTAL_POINTS / 39)), "too many points in total")
	_reject(base, func(d): d["solids"][0][0] = 1e9, "solid point far outside the map")
	_reject(base, func(d): d["solids"][0][1] = "12", "solid point that is text")
	_reject(base, func(d): d["edges"] = [{"points": [0, 0, 1]}], "odd edge point list")
	_reject(base, func(d): d["edges"] = [{"points": _poly(MapLimits.MAX_POLY_POINTS + 1)}], "too many edge points")
	_reject(base, func(d): d["edges"] = ["nope"], "edge that isn't an object")
	_reject(base, func(d): d["pads"] = _many(MapLimits.MAX_PADS + 1, {"pos": [100, 100]}), "too many pads")
	_reject(base, func(d): d["pads"][0]["width"] = 1e6, "giant pad")
	_reject(base, func(d): d["pads"][0]["stock"] = -5, "negative depot stock")
	_reject(base, func(d): d["crates"] = _many(MapLimits.MAX_CRATES + 1, {"pos": [100, 100], "kind": "ammo"}), "too many crates")
	_reject(base, func(d): d["crates"] = [{"pos": [100, 100], "kind": "ammo", "respawn": -1}], "negative crate respawn")
	_reject(base, func(d): d["name"] = "x".repeat(MapLimits.MAX_NAME + 1), "very long name")
	_reject(base, func(d): d["description"] = "x".repeat(MapLimits.MAX_TEXT + 1), "very long description")
	_reject(base, func(d): d["id"] = 42, "id that isn't text")
	_reject(base, func(d): d["id"] = "", "empty id")
	_reject(base, func(d): d["players"] = [1, 1000], "silly player count")
	_reject(base, func(d): d["physics"] = {"gravity": 1e9}, "silly gravity")
	_reject(base, func(d): d["physics"] = "heavy", "physics that isn't an object")
	_reject(base, func(d): d["version"] = -1, "negative version")

	# infinity can sneak in through JSON text ("1e999" parses to inf)
	var re := RegEx.create_from_string("\"gravity\":[0-9.]+")
	var inf_text := re.sub(JSON.stringify(base), "\"gravity\":1e999")
	_check(inf_text.contains("1e999"), "test map text has the inf gravity")
	_check(not App.validate_map(JSON.parse_string(inf_text)), "rejects infinite numbers (1e999)")

	# size gates before parsing: downloads and the host's map stream
	var big := JSON.stringify(base) + " ".repeat(MapLimits.MAX_BYTES)
	_check(App.save_downloaded_map(big) == "", "a download over %d bytes isn't saved" % MapLimits.MAX_BYTES)
	var before := App.maps.size()
	var game: Node = get_node_or_null("/root/Main/Game")
	var level_before: Node = game.level if game else null
	if game:
		game._net_map(big)
		_check(game.level == level_before and App.maps.size() == before, "a huge map from the host is refused")
	var menu: Control = load("res://scripts/menu.gd").new()
	_check(menu.http == null, "menu builds its HTTPRequest in _ready")
	add_child(menu)
	await get_tree().process_frame
	_check(menu.http.body_size_limit == MapLimits.MAX_BYTES, "map downloads are capped (%d)" % menu.http.body_size_limit)

	_check_sharing(base)

	# release bits
	_check(Release.version() == str(ProjectSettings.get_setting("application/config/version")) and Release.version() != "",
		"version string %s" % Release.version())
	_check(Release.online_available() != OS.has_feature("web"), "online play available off the web only")
	_check(menu.pages.has("credits"), "menu has a credits page")
	menu.show_page("credits")
	var t: RichTextLabel = menu.pages["credits"].find_child("CreditsText", true, false)
	var text := t.get_parsed_text() if t else ""
	_check(text.contains("Cinzel") and text.contains("Heebo") and text.contains("Frank Ruhl") and text.contains("Kenney")
		and text.contains("Midnight Drive") and text.contains("Fairy Adventure"), "credits list the fonts, sounds and both music sets")
	_check(text.contains(Engine.get_license_text().substr(0, 40)) and text.contains("FreeType"),
		"credits carry the Godot licence and third-party notices")
	var secs := Credits.audio_sections()
	_check(secs.size() == 2 and secs[0]["lines"].size() == 16, "audio/CREDITS.md parsed: %d sections, %d tracks" % [secs.size(), secs[0]["lines"].size() if secs.size() else 0])
	menu.queue_free()
	await get_tree().create_timer(0.5).timeout   # let the menu's UI sounds finish

	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check_sharing(base: Dictionary) -> void:
	## community pack levels, and levels people paste or drop into the game
	var cidx = JSON.parse_string(FileAccess.get_file_as_string("res://community/index.json"))
	_check(cidx is Dictionary and cidx.get("maps") is Array, "community/index.json is a level list")
	var bad := []
	for e in cidx.get("maps", []):
		var t := FileAccess.get_file_as_string("res://community/" + str(e.get("file", "")).get_file())
		if not (MapLimits.text_ok(t) and App.validate_map(JSON.parse_string(t))):
			bad.append(e.get("file", "?"))
	_check(bad.is_empty(), "every community level passes the limits, bad: %s" % [bad])

	var keep_pick: String = App.settings["map_id"]
	var d := base.duplicate(true)
	d["id"] = "share-test-level"
	d["name"] = "Share Test"
	d["version"] = 1
	var pasted := "here's my level!\n```json\n%s\n```\nhave fun" % JSON.stringify(d)
	var r := App.add_level_text(pasted)
	_check(r["ok"] and App.settings["map_id"] == "share-test-level", "a pasted level (with chat text around it) is added and picked")
	_check(App.add_level_text(pasted).get("already", false), "pasting the same level again just picks it")
	_check(not App.add_level_text("hello there")["ok"], "random text isn't taken as a level")
	_check(not App.add_level_text("{\"format\":\"cavern-map/1\",\"id\":\"x\"}")["ok"], "a broken level is refused")
	d["version"] = 2
	d["name"] = "Share Test 2"
	_check(App.add_level_text(JSON.stringify(d)).get("name", "") == "Share Test 2", "a newer version replaces the old one")
	d["version"] = 1
	d["name"] = "Old"
	App.add_level_text(JSON.stringify(d))
	var now := ""
	for m in App.maps:
		if m["id"] == "share-test-level":
			now = str(m["name"])
	_check(now == "Share Test 2", "an older copy never overwrites the level you have (%s)" % now)
	DirAccess.remove_absolute(App.USER_MAPS + "/share-test-level.json")
	App.refresh_maps()
	App.settings["map_id"] = keep_pick


func _reject(base: Dictionary, mutate: Callable, what: String) -> void:
	var d := base.duplicate(true)
	mutate.call(d)
	var why := MapLimits.check(d)
	_check(not App.validate_map(d), "rejects %s%s" % [what, " (%s)" % why if why != "" else ""])


func _many(n: int, item: Variant) -> Array:
	var a := []
	for i in n:
		a.append(item.duplicate(true) if item is Array or item is Dictionary else item)
	return a


func _poly(points: int) -> Array:
	## a valid-looking ring of `points` points inside a 3000 px map
	var a := []
	for i in points:
		var t := TAU * i / points
		a.append(1500.0 + cos(t) * 1000.0)
		a.append(1500.0 + sin(t) * 1000.0)
	return a
