class_name MissionMenu
## The menu's Missions page (kept out of menu.gd, like mode_menu.gd): picture tiles of the
## tutorial and missions (scripts/missions.gd) with locks and stars, 1 / 2 pilot pills, the brief
## of the picked one and GO. Widgets are found again through node groups; the pick is menu meta.

const TILE := Vector2(186, 140)


static func build(menu: Control, stack: Node) -> void:
	var p: VBoxContainer = menu._new_page(stack, "missions")
	p.add_child(Ui.heading("Missions", 24))
	p.add_child(Ui.label("Learn to fly in Flight School, then win up to 3 stars in each mission.\nFinish a mission to open the next one!", 14, 0.8))
	var pp := Ui.pills(["Just me", "Two of us"], Missions.pilots() - 1, func(i): App.set_setting("mission_pilots", i + 1), 130.0)
	pp.add_to_group("mission_pilots")
	p.add_child(Ui.row("Pilots", pp, 150))
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 2 * TILE.y + 14)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	var g := GridContainer.new()
	g.columns = 3
	g.add_theme_constant_override("h_separation", 10)
	g.add_theme_constant_override("v_separation", 10)
	g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g.add_to_group("mission_grid")
	scroll.add_child(g)
	p.add_child(scroll)
	var d := Ui.label("", 15, 0.85, true)
	d.custom_minimum_size = Vector2(560, 42)
	d.add_to_group("mission_brief")
	p.add_child(d)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	var back := Ui.button("‹  BACK", func(): menu.show_page("title"))
	back.custom_minimum_size = Vector2(150, 54)
	back.alignment = HORIZONTAL_ALIGNMENT_CENTER
	h.add_child(back)
	var go := Ui.big_button("GO!  ▶", "", func(): _go(menu))
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(go)
	p.add_child(h)
	menu._back["missions"] = "title"


static func refresh(menu: Control) -> void:
	## menu.show_page("missions"): rebuild the tiles (stars and locks change after every run)
	var list := Missions.all()
	var pick := str(menu.get_meta("mission_pick", ""))
	var first_open := ""
	for i in list.size():   # default pick: the first open mission without a star yet
		if first_open == "" and Missions.unlocked(list, i) and Records.mission_best(str(list[i]["id"]))["stars"] == 0:
			first_open = str(list[i]["id"])
	if pick == "" or not list.any(func(x): return x["id"] == pick):
		pick = first_open if first_open != "" else (str(list[0]["id"]) if list.size() else "")
	for pp in menu.get_tree().get_nodes_in_group("mission_pilots"):
		Ui.set_pill(pp, Missions.pilots() - 1)
	for g in menu.get_tree().get_nodes_in_group("mission_grid"):
		for c in g.get_children():
			g.remove_child(c)
			c.queue_free()
		var group := ButtonGroup.new()
		for i in list.size():
			g.add_child(_tile(menu, list[i], Missions.unlocked(list, i), group))
	_pick(menu, pick)


static func _tile(menu: Control, d: Dictionary, open: bool, group: ButtonGroup) -> Button:
	var b := Button.new()
	b.toggle_mode = true
	b.button_group = group
	b.custom_minimum_size = TILE
	b.disabled = not open
	b.set_meta("mission_id", d["id"])
	b.pressed.connect(func(): _pick(menu, str(d["id"])))
	var v := VBoxContainer.new()
	v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 8)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_theme_constant_override("separation", 2)
	var th := MapThumb.new()
	th.custom_minimum_size = Vector2(0, 76)
	th.size_flags_vertical = Control.SIZE_EXPAND_FILL
	th.setup(Missions.map_for(d))
	th.modulate = Color(1, 1, 1, 1.0 if open else 0.35)
	v.add_child(th)
	if not open:   # a padlock over the picture
		var lock := TextureRect.new()
		lock.texture = Look.icon("lock")
		lock.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		lock.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		lock.set_anchors_preset(Control.PRESET_FULL_RECT)
		lock.offset_top = 14
		lock.offset_bottom = -14
		lock.mouse_filter = Control.MOUSE_FILTER_IGNORE
		th.add_child(lock)
	var l := Ui.label(str(d["name"]), 16)   # translates itself (l10n.gd)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	v.add_child(l)
	var n: int = Records.mission_best(str(d["id"]))["stars"]
	var s := Ui.label("★".repeat(n) + "☆".repeat(3 - n) if open else "LOCKED", 20 if open else 12, 1.0 if open else 0.6)
	s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if open:
		s.add_theme_color_override("font_color", App.col("ui.accent", Color(1, 0.8, 0.2)))
	v.add_child(s)
	for c in v.get_children():
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(v)
	return b


static func _pick(menu: Control, id: String) -> void:
	menu.set_meta("mission_pick", id)
	var d := Missions.find(id)
	for g in menu.get_tree().get_nodes_in_group("mission_grid"):
		for b in g.get_children():
			if b is Button and not b.is_queued_for_deletion():
				b.set_pressed_no_signal(b.get_meta("mission_id") == id)
	for l in menu.get_tree().get_nodes_in_group("mission_brief"):
		var best: Dictionary = Records.mission_best(id)
		var t: String = "" if d.is_empty() else "%s: %s" % [App.tr(d["name"]), App.tr(d.get("brief", ""))]
		if best["time"] > 0.0:
			t += "   " + App.tr("Best time %s.") % Records.time_text(best["time"])
		l.text = t
	if not d.is_empty():
		menu._preview_map(str(d["map"]))


static func _go(menu: Control) -> void:
	var d := Missions.find(str(menu.get_meta("mission_pick", "")))
	if d.is_empty():
		return
	App.mission = d
	menu.start_requested.emit("local")
