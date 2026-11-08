class_name ModeMenu
## Menu parts for game modes, match rules and records (used by menu.gd, kept apart to keep its diff small):
##   mode_row()     picture pills Dogfight / Teams / Race / Cargo + a one-line explanation
##   laps_row()     Laps 1 / 3 / 5 (shown instead of "Wins needed" in a race)
##   rules page     gravity, air, cannon, missiles, crates, friendly fire, guns in races
##   records page   best lap / best race per cave and lifetime pilot totals (Records, user://records.cfg)
##   sync()         re-select pills, rename the score row, grey out caves that can't host the mode
## Widgets are found again through node groups, so the menu needs no new member variables.

const ModesScript := preload("res://scripts/modes.gd")
const LAPS := [1, 3, 5]
const NAMES := {"dogfight": "Dogfight", "teams": "Teams", "race": "Race", "cargo": "Cargo"}  # i18n
const HINTS := {  # i18n
	"dogfight": "Everyone for themselves. Shoot the others to score!",
	"teams": "Red against blue. Shoot the other team, not your friends!",
	"race": "Fly through the rings in order. Fastest pilot wins!",
	"cargo": "Grab the glowing pod and carry it to your home pad!",
}
const SCORE_LABEL := {"dogfight": "Wins needed", "teams": "Team score", "cargo": "Pods to win"}  # i18n
const RULES := [  # i18n
	# [label, settings key, choices, values]
	["Gravity", "rule_gravity", ["Low", "Normal", "High"], [0, 1, 2]],
	["Air", "rule_drag", ["Thin", "Normal", "Thick"], [0, 1, 2]],
	["Cannon", "rule_cannon", ["Off", "On"], [false, true]],
	["Missiles", "rule_missiles", ["Off", "On"], [false, true]],
	["Crates", "rule_crates", ["Off", "On"], [false, true]],
	["Team hits", "friendly_fire", ["Safe", "Hurt"], [false, true]],
	["Guns in races", "race_guns", ["Off", "On"], [false, true]],
]


static func mode_row(menu: Control) -> Control:
	## picture pills for the four modes, with a hint line underneath
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	h.add_to_group("mode_pills")
	var g := ButtonGroup.new()
	for m in ModesScript.MODES:
		var b := Button.new()
		b.text = NAMES[m]
		b.icon = Look.icon("mode_" + m)
		b.expand_icon = false
		b.add_theme_constant_override("icon_max_width", 26)
		b.toggle_mode = true
		b.button_group = g
		b.custom_minimum_size = Vector2(104, 44)
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.set_meta("mode", m)
		b.pressed.connect(func(): _pick_mode(menu, m))
		h.add_child(b)
	v.add_child(Ui.row("Game", h, 150))
	var hint := Ui.label("", 13, 0.75)
	hint.add_to_group("mode_hints")
	hint.clip_text = true
	v.add_child(hint)
	return v


static func laps_row(_menu: Control) -> Control:
	var i := LAPS.find(int(App.settings.get("race_laps", 3)))
	var lp := Ui.pills(["1", "3", "5"], i if i >= 0 else 1, func(k): App.set_setting("race_laps", LAPS[k]), 56.0)
	var r := Ui.row("Laps", lp, 150)
	r.add_to_group("laps_rows")
	return r


static func rules_button(menu: Control, back_to: String) -> Button:
	var b := Ui.button("⚙  RULES", func():
		menu._back["rules"] = back_to
		menu.show_page("rules"))
	b.custom_minimum_size = Vector2(130, 54)
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	return b


static func build_pages(menu: Control, stack: Node) -> void:
	## the Rules and Records pages
	var p: VBoxContainer = menu._new_page(stack, "rules")
	p.add_child(Ui.heading("Rules", 24))
	p.add_child(Ui.label("Change how the game plays. These work in every mode.", 14, 0.75))
	for r in RULES:
		var key: String = r[1]
		var vals: Array = r[3]
		var pp := Ui.pills(r[2], maxi(0, vals.find(App.settings.get(key, vals[1]))), func(i): App.set_setting(key, vals[i]), 90.0)
		pp.set_meta("rule_key", key)
		pp.set_meta("rule_vals", vals)
		pp.add_to_group("rule_pills")
		p.add_child(Ui.row(r[0], pp, 170))
	var back := Ui.button("‹  BACK", func(): menu.show_page(menu._back["rules"]))
	back.custom_minimum_size = Vector2(150, 54)
	back.alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.add_child(back)
	menu._back["rules"] = "local"

	var rp: VBoxContainer = menu._new_page(stack, "records")
	rp.add_child(Ui.heading("Records", 24))
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 380)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 6)
	box.add_to_group("records_box")
	scroll.add_child(box)
	rp.add_child(scroll)
	var rb := Ui.button("‹  BACK", func(): menu.show_page("title"))
	rb.custom_minimum_size = Vector2(150, 54)
	rb.alignment = HORIZONTAL_ALIGNMENT_CENTER
	rp.add_child(rb)
	menu._back["records"] = "title"


static func _pick_mode(menu: Control, m: String) -> void:
	App.set_setting("game_mode", m)
	sync(menu)


static func sync(menu: Control) -> void:
	## menu._sync_widgets / after the tiles are rebuilt: bring every mode widget up to date
	var tree := menu.get_tree()
	var mode := str(App.settings.get("game_mode", "dogfight"))
	if not (mode in ModesScript.MODES):
		mode = "dogfight"
	var fg := App.col("ui.fg", Color.WHITE)
	for h in tree.get_nodes_in_group("mode_pills"):
		for b in h.get_children():
			b.set_pressed_no_signal(b.get_meta("mode") == mode)
			for k in ["icon_normal_color", "icon_hover_color", "icon_focus_color", "icon_pressed_color", "icon_hover_pressed_color"]:
				b.add_theme_color_override(k, fg)
	for l in tree.get_nodes_in_group("mode_hints"):
		l.text = HINTS[mode]
	for r in tree.get_nodes_in_group("laps_rows"):
		r.visible = mode == "race"
		var i := LAPS.find(int(App.settings.get("race_laps", 3)))
		Ui.set_pill(r.get_child(1), i if i >= 0 else 1)
	for r in tree.get_nodes_in_group("score_rows"):
		r.visible = mode != "race"
		(r.get_child(0) as Label).text = SCORE_LABEL.get(mode, "Wins needed")
	for pp in tree.get_nodes_in_group("rule_pills"):
		var vals: Array = pp.get_meta("rule_vals")
		Ui.set_pill(pp, maxi(0, vals.find(App.settings.get(pp.get_meta("rule_key"), vals[1]))))
	_grey_tiles(menu, mode)
	if menu.page == "records":
		_fill_records(menu)


static func _grey_tiles(menu: Control, mode: String) -> void:
	## caves that can't host this mode fade out and can't be picked; move off one that can't
	var first := -1
	var cur_ok := false
	for i in App.maps.size():
		var ok := ModesScript.map_supports(menu._map_data(App.maps[i]["id"]), mode)
		if ok and first < 0:
			first = i
		if ok and App.maps[i]["id"] == App.settings["map_id"]:
			cur_ok = true
	for g in menu.tile_grids:
		for b in g.get_children():
			if not (b is Button) or b.is_queued_for_deletion():
				continue
			var ok := ModesScript.map_supports(menu._map_data(b.get_meta("map_id")), mode)
			b.disabled = not ok
			b.focus_mode = Control.FOCUS_ALL if ok else Control.FOCUS_NONE
			b.modulate = Color.WHITE if ok else Color(1, 1, 1, 0.3)
			b.tooltip_text = "" if ok else App.tr("This cave has no %s course") % App.tr(NAMES[mode])
	if not cur_ok and first >= 0:
		menu._on_map(first)


static func _fill_records(menu: Control) -> void:
	var data := Records.all()
	for box in menu.get_tree().get_nodes_in_group("records_box"):
		for c in box.get_children():
			c.queue_free()
		box.add_child(Ui.heading("Fastest races", 18))
		if data["races"].is_empty():
			box.add_child(Ui.label("No races yet. Pick Race and fly through the rings!", 14, 0.75))
		else:
			var g := GridContainer.new()
			g.columns = 3
			g.add_theme_constant_override("h_separation", 22)
			for h in ["CAVE", "BEST LAP", "BEST RACE"]:  # i18n
				g.add_child(Ui.label(h, 12, 0.6))
			for r in data["races"]:
				var md: Dictionary = menu._map_data(r["map"])
				g.add_child(Ui.label(App.tr(str(md.get("name", r["map"]))), 15))
				g.add_child(Ui.label("%s  %s" % [Records.time_text(r["lap"]), r["lap_by"]] if r["lap"] > 0.0 else "–", 15))
				var parts := []
				var laps: Array = r["races"].keys()
				laps.sort()
				for n in laps:
					parts.append(App.tr_n("%d lap %s %s", "%d laps %s %s", n) % [n, Records.time_text(r["races"][n][0]), r["races"][n][1]])
				g.add_child(Ui.label("  ·  ".join(parts) if parts.size() else "–", 15))
			box.add_child(g)
		box.add_child(HSeparator.new())
		box.add_child(Ui.heading("Top pilots", 18))
		if data["pilots"].is_empty():
			box.add_child(Ui.label("Play a match and your pilots show up here.", 14, 0.75))
			continue
		var pg := GridContainer.new()
		pg.columns = 6
		pg.add_theme_constant_override("h_separation", 22)
		for h in ["PILOT", "GAMES", "WINS", "KILLS", "CRASHES", "PODS"]:  # i18n
			pg.add_child(Ui.label(h, 12, 0.6))
		for p in data["pilots"].slice(0, 12):
			pg.add_child(Ui.label(str(p["name"]), 15))
			for k in ["matches", "wins", "kills", "deaths", "deliveries"]:
				pg.add_child(Ui.label(str(p[k]), 15))
		box.add_child(pg)
