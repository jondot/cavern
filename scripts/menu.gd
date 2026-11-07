extends Control
## Main menu: map, players, style, local / host / join, and map downloads.

signal start_requested(mode: String)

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
var bg: ColorRect


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	font = SystemFont.new()
	font.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	var th := Theme.new()
	th.default_font = font
	th.default_font_size = 15
	theme = th

	bg = ColorRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.name = "Bg"
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var col := VBoxContainer.new()
	col.custom_minimum_size = Vector2(560, 0)
	col.add_theme_constant_override("separation", 10)
	center.add_child(col)

	title = Label.new()
	title.text = "C A V E R N"
	title.name = "Title"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 54)
	col.add_child(title)
	var sub := Label.new()
	sub.name = "Sub"
	sub.text = "a cave flyer — thrust, gravity, ballistics"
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
	for s in App.styles:
		style_opt.add_item(s["name"])
	style_opt.selected = App.style_index
	style_opt.item_selected.connect(func(i): App.set_style(i))
	col.add_child(_row("Style (F1-F5)", style_opt))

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
	help.text = "P1  A/D turn · W thrust · F fire · G bomb\nP2  ←/→ turn · ↑ thrust · / fire · . bomb\nP3  J/L · I · ; · '      P4  numpad 4/6 · 8 · 0 · .\nGamepads 1-4 map to P1-P4 (stick/dpad, A thrust, X fire, B bomb)\nLand gently on a pad to refuel, rearm and repair."
	help.modulate = Color(1, 1, 1, 0.6)
	help.add_theme_font_size_override("font_size", 12)
	col.add_child(help)

	http = HTTPRequest.new()
	add_child(http)

	_fill_maps()
	App.style_changed.connect(_restyle)
	_restyle()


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


func _restyle() -> void:
	style_opt.selected = App.style_index
	bg.color = App.col("bg.top").lerp(App.col("bg.bottom"), 0.4)
	var hc := App.col("hud", Color.WHITE)
	var ec := App.col("edge.color", Color.WHITE)
	title.add_theme_color_override("font_color", ec)
	theme.set_color("font_color", "Label", hc)
	status.text = App.style().get("tagline", "")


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
