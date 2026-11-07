extends Control
## Main menu: map, players, style, local / host / join, and map downloads.
## Behind it, a live 2.5D preview of the selected map in the selected style
## (its own World3D: Level + Stage + a slowly drifting camera).

signal start_requested(mode: String)

const LevelScript := preload("res://scripts/level.gd")
const StageScript := preload("res://scripts/stage.gd")

var map_opt: OptionButton
var style_opt: OptionButton
var players_spin: SpinBox
var addr_edit: LineEdit
var port_edit: LineEdit
var name_edit: LineEdit
var url_edit: LineEdit
var status: Label
var desc: Label
var http: HTTPRequest
var font: SystemFont
var title: Label
var panel: PanelContainer
var panel_box := StyleBoxFlat.new()
var quality_opt: OptionButton
var preview_vp: SubViewport
var preview_cam: Camera3D
var preview_level: Node2D
var preview_stage: Node3D
var _pan := 0.0


func _ready() -> void:
	# parent is a plain Node, so anchors alone don't size us: follow the window
	_fit()
	get_viewport().size_changed.connect(_fit)
	font = SystemFont.new()
	font.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	var th := Theme.new()
	th.default_font = font
	th.default_font_size = 15
	theme = th

	_build_preview()

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	panel = PanelContainer.new()
	panel_box.set_corner_radius_all(6)
	panel_box.set_content_margin_all(16)
	panel.add_theme_stylebox_override("panel", panel_box)
	center.add_child(panel)
	var col := VBoxContainer.new()
	col.custom_minimum_size = Vector2(560, 0)
	col.add_theme_constant_override("separation", 6)
	panel.add_child(col)

	title = Label.new()
	title.text = "C A V E R N"
	title.name = "Title"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 54)
	col.add_child(title)
	var sub := Label.new()
	sub.name = "Sub"
	sub.text = "a 2.5D cave flyer — thrust, gravity, ballistics"
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(sub)
	col.add_child(HSeparator.new())

	map_opt = OptionButton.new()
	map_opt.item_selected.connect(_on_map)
	col.add_child(_row("Map", map_opt))
	desc = Label.new()
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD
	desc.modulate = Color(1, 1, 1, 0.75)
	col.add_child(desc)

	players_spin = SpinBox.new()
	players_spin.min_value = 1; players_spin.max_value = 4
	players_spin.value = App.settings["local_players"]
	players_spin.value_changed.connect(func(v): App.settings["local_players"] = int(v))
	col.add_child(_row("Local pilots", players_spin))

	style_opt = OptionButton.new()
	style_opt.add_item("Level's own")          # item 0: follow each map's "style"
	for s in App.styles:
		style_opt.add_item(s["name"])
	style_opt.item_selected.connect(func(i): App.set_style_pick("level" if i == 0 else App.styles[i - 1]["id"]))
	col.add_child(_row("Style (F1-F5)", style_opt))

	quality_opt = OptionButton.new()
	quality_opt.add_item("High (volumetric fog, SSAO, shadows)")
	quality_opt.add_item("Low (faster on older GPUs)")
	quality_opt.selected = 0 if App.settings.get("quality", "high") == "high" else 1
	quality_opt.item_selected.connect(func(i): App.set_quality("high" if i == 0 else "low"))
	col.add_child(_row("Effects", quality_opt))

	var b_local := Button.new()
	b_local.text = "▶  PLAY LOCAL"
	b_local.pressed.connect(func(): start_requested.emit("local"))
	col.add_child(b_local)
	col.add_child(HSeparator.new())

	name_edit = LineEdit.new(); name_edit.text = App.settings["name"]
	name_edit.text_changed.connect(func(t): App.settings["name"] = t)
	col.add_child(_row("Pilot name", name_edit))
	addr_edit = LineEdit.new(); addr_edit.text = App.settings["address"]
	addr_edit.text_changed.connect(func(t): App.settings["address"] = t)
	port_edit = LineEdit.new(); port_edit.text = str(App.settings["port"])
	port_edit.custom_minimum_size.x = 90
	port_edit.text_changed.connect(func(t): App.settings["port"] = int(t))
	var hb := HBoxContainer.new()
	addr_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(addr_edit); hb.add_child(port_edit)
	col.add_child(_row("Host : port", hb))
	var net := HBoxContainer.new()
	var b_host := Button.new(); b_host.text = "HOST ONLINE"
	b_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_host.pressed.connect(func(): start_requested.emit("host"))
	var b_join := Button.new(); b_join.text = "JOIN"
	b_join.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_join.pressed.connect(func(): start_requested.emit("client"))
	net.add_child(b_host); net.add_child(b_join)
	col.add_child(net)
	col.add_child(HSeparator.new())

	url_edit = LineEdit.new(); url_edit.text = App.settings["maps_url"]
	url_edit.text_changed.connect(func(t): App.settings["maps_url"] = t)
	var dl := HBoxContainer.new()
	url_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var b_dl := Button.new(); b_dl.text = "FETCH MAPS"
	b_dl.pressed.connect(_download_maps)
	dl.add_child(url_edit); dl.add_child(b_dl)
	col.add_child(_row("Map server", dl))

	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD
	col.add_child(status)

	var help := Label.new()
	help.text = "P1  A/D turn · W thrust · F fire · G missile\nP2  ←/→ turn · ↑ thrust · / fire · . missile\nP3  J/L · I · ; · '      P4  numpad 4/6 · 8 · 0 · .\nGamepads 1-4 map to P1-P4 (stick/dpad, A thrust, X fire, B missile)\nLand gently on a pad to refuel and repair. AMMO pads refill the cannon, MISSILE depots refill missiles."
	help.modulate = Color(1, 1, 1, 0.6)
	help.add_theme_font_size_override("font_size", 12)
	col.add_child(help)

	http = HTTPRequest.new()
	add_child(http)

	_fill_maps()
	App.style_changed.connect(_restyle)
	_restyle()


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size


func _row(label: String, ctl: Control) -> Control:
	var h := HBoxContainer.new()
	var l := Label.new()
	l.text = label
	l.custom_minimum_size.x = 160
	h.add_child(l)
	ctl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(ctl)
	return h


func _fill_maps() -> void:
	map_opt.clear()
	var sel := 0
	for i in App.maps.size():
		var m: Dictionary = App.maps[i]
		map_opt.add_item("%s%s" % [m["name"], "  ⬇" if m["source"] == "downloaded" else ""])
		if m["id"] == App.settings["map_id"]:
			sel = i
	if App.maps.size():
		map_opt.selected = sel
		_on_map(sel)


func _on_map(i: int) -> void:
	var m: Dictionary = App.maps[i]
	App.settings["map_id"] = m["id"]
	desc.text = "%s  [%s-%s pilots]" % [m["description"], m["players"][0], m["players"][1]]
	_preview_map(m["id"])


func _label_level_style() -> void:
	var i := App.style_id_index(App.map_style)
	style_opt.set_item_text(0, "Level's own — %s" % (App.styles[i]["name"] if i >= 0 else "none"))


func _restyle() -> void:
	var pick := str(App.settings["style_pick"])
	style_opt.selected = 0 if pick == "level" else App.style_id_index(pick) + 1
	var fg := App.col("ui.fg", Color.WHITE)
	var bgc := App.col("ui.bg", Color(0.05, 0.05, 0.08))
	panel_box.bg_color = App.col("ui.panel", Color(bgc, 0.82))
	panel_box.border_color = Color(App.col("ui.accent", fg), 0.5)
	panel_box.set_border_width_all(1)
	title.add_theme_color_override("font_color", App.col("ui.accent", fg))
	for t in ["Label", "Button", "OptionButton", "LineEdit"]:
		theme.set_color("font_color", t, fg)
	status.text = "%s — inspired by %s.\n%s" % [App.style()["name"], App.style().get("inspired_by", "?"), App.style().get("tagline", "")]


# ------------------------------------------------------------------ live preview

func _build_preview() -> void:
	var svc := SubViewportContainer.new()
	svc.stretch = true
	svc.set_anchors_preset(Control.PRESET_FULL_RECT)
	svc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(svc)
	preview_vp = SubViewport.new()
	preview_vp.own_world_3d = true
	preview_vp.msaa_3d = Viewport.MSAA_2X if Look.high_quality() else Viewport.MSAA_DISABLED
	svc.add_child(preview_vp)
	preview_stage = StageScript.new()
	preview_vp.add_child(preview_stage)
	preview_cam = Camera3D.new()
	preview_cam.near = 0.1
	preview_cam.far = 80.0
	preview_vp.add_child(preview_cam)
	preview_cam.make_current()


func _preview_map(id: String) -> void:
	var d = JSON.parse_string(App.map_text(id))
	if not App.validate_map(d):
		return
	if preview_level:
		preview_level.queue_free()
	App.use_map(d)
	_label_level_style()
	preview_level = LevelScript.new()
	preview_vp.add_child(preview_level)
	preview_level.build(d)
	preview_stage.build(preview_level.size)


func _process(delta: float) -> void:
	if not preview_level:
		return
	_pan += delta * 0.05
	var sz: Vector2 = preview_level.size
	var target := sz / 2.0 + Vector2(cos(_pan) * sz.x * 0.3, sin(_pan * 0.73) * sz.y * 0.28)
	var d := Look.cam_distance()
	var view_h := 820.0
	var pitch := deg_to_rad(App.num("camera.pitch", 0.0) + 4.0)
	preview_cam.fov = rad_to_deg(2.0 * atan(view_h * Look.K / (2.0 * d)))
	var p := Look.to3(target)
	preview_cam.position = p + Vector3(sin(_pan * 0.5) * 0.8, sin(pitch) * d, cos(pitch) * d)
	preview_cam.look_at(p, Vector3.UP)


# ------------------------------------------------------------------ map download

func _download_maps() -> void:
	var url: String = App.settings["maps_url"]
	status.text = "Fetching %s ..." % url
	var err := http.request(url)
	if err != OK:
		status.text = "Request failed: %s" % error_string(err)
		return
	var res: Array = await http.request_completed
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		status.text = "Index fetch failed (result %d, HTTP %d)" % [res[0], res[1]]
		return
	var idx = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	if not (idx is Dictionary) or not idx.has("maps"):
		status.text = "Not a cavern map index"
		return
	var base := url.get_base_dir()
	var got := 0
	for m in idx["maps"]:
		var murl := str(m["file"])
		if not murl.begins_with("http"):
			murl = base + "/" + murl
		if http.request(murl) != OK:
			continue
		var r: Array = await http.request_completed
		if r[0] == HTTPRequest.RESULT_SUCCESS and r[1] == 200:
			if App.save_downloaded_map((r[3] as PackedByteArray).get_string_from_utf8()) != "":
				got += 1
	App.refresh_maps()
	_fill_maps()
	status.text = "Downloaded %d map(s) into %s" % [got, ProjectSettings.globalize_path(App.USER_MAPS)]
