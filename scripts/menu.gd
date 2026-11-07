extends Control
## Front end: title -> Local match / Online / Settings / Controls, over a live 2.5D preview of
## the selected map in its style (own World3D: Level + Stage + a slowly drifting camera).
## Pages are plain Control trees built in code; focus navigation works with mouse, keyboard
## (arrows, Enter, Esc = back) and gamepads (d-pad, A, B = back).

signal start_requested(mode: String)

const LevelScript := preload("res://scripts/level.gd")
const StageScript := preload("res://scripts/stage.gd")
const SCORE_LIMITS := [3, 5, 10, 20, 0]

var pages := {}                 # name -> VBoxContainer
var page := ""
var _back := {"local": "title", "online": "title", "settings": "title", "controls": "settings"}
var map_opts: Array[OptionButton] = []
var map_descs: Array[Label] = []
var score_opts: Array[OptionButton] = []
var style_opt: OptionButton
var quality_opt: OptionButton
var players_spin: SpinBox
var net_players_spin: SpinBox
var url_edit: LineEdit
var status: Label               # online page status (also used by main.gd --fetch)
var style_note: Label
var title: Label
var key_buttons := {}           # Vector2i(pilot, action) -> Button
var _rebinding := Vector2i(-1, -1)
var http: HTTPRequest
var preview_vp: SubViewport
var preview_cam: Camera3D
var preview_level: Node2D
var preview_stage: Node3D
var _map_info := ""
var _pan := 0.0


func _ready() -> void:
	# parent is a plain Node, so anchors alone don't size us: follow the window
	_fit()
	get_viewport().size_changed.connect(_fit)
	theme = Ui.theme()
	_build_preview()

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 48)
	add_child(margin)
	var colm := VBoxContainer.new()
	colm.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	colm.custom_minimum_size.x = 600
	colm.add_theme_constant_override("separation", 10)
	margin.add_child(colm)
	title = Ui.label("C A V E R N", 58)
	colm.add_child(title)
	colm.add_child(Ui.label("a 2.5D cave flyer — thrust, gravity, ballistics", 15, 0.8))
	var panel := PanelContainer.new()
	colm.add_child(panel)
	var stack := VBoxContainer.new()
	panel.add_child(stack)

	_page_title(stack)
	_page_local(stack)
	_page_online(stack)
	_page_settings(stack)
	_page_controls(stack)

	style_note = Ui.label("", 12, 0.65, true)
	colm.add_child(style_note)

	http = HTTPRequest.new()
	add_child(http)
	_fill_maps()
	App.style_changed.connect(_restyle)
	_restyle()
	show_page("title")


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size


# ------------------------------------------------------------------ pages

func _new_page(stack: Node, pname: String) -> VBoxContainer:
	var p := VBoxContainer.new()
	p.name = pname
	p.add_theme_constant_override("separation", 8)
	stack.add_child(p)
	pages[pname] = p
	return p


func show_page(n: String) -> void:
	page = n
	_rebinding = Vector2i(-1, -1)
	for k in pages:
		pages[k].visible = k == n
	_sync_widgets()
	Ui.first_focus(pages[n])


func _page_title(stack: Node) -> void:
	var p := _new_page(stack, "title")
	p.add_child(Ui.button("▶  LOCAL MATCH        split-screen, 1-4 pilots", func(): show_page("local")))
	p.add_child(Ui.button("◆  ONLINE             host or join over the network", func(): show_page("online")))
	p.add_child(Ui.button("⚙  SETTINGS           display, effects, style, controls", func(): show_page("settings")))
	p.add_child(Ui.button("✕  QUIT", func(): Sound.quit()))
	p.add_child(HSeparator.new())
	p.add_child(Ui.label("Rotate, thrust against gravity, land gently on pads.\nHOME and FUEL pads refuel and repair · AMMO crates refill the cannon ·\nMISSILE depots hand out homing missiles (limited stock, it regrows).", 12, 0.7, true))


func _map_section(p: VBoxContainer) -> void:
	var o := OptionButton.new()
	o.item_selected.connect(_on_map)
	map_opts.append(o)
	p.add_child(Ui.row("Level", o))
	var d := Ui.label("", 12, 0.75, true)
	map_descs.append(d)
	p.add_child(d)


func _score_choice() -> OptionButton:
	var items := []
	for v in SCORE_LIMITS:
		items.append("First to %d kills" % v if v > 0 else "No limit (free play)")
	var o := Ui.choice(items, 0, func(i): App.set_setting("score_limit", SCORE_LIMITS[i]))
	score_opts.append(o)
	return o


func _page_local(stack: Node) -> void:
	var p := _new_page(stack, "local")
	p.add_child(Ui.label("LOCAL MATCH", 20))
	_map_section(p)
	players_spin = SpinBox.new()
	players_spin.min_value = 1; players_spin.max_value = App.MAX_LOCAL
	players_spin.value_changed.connect(func(v): App.set_setting("local_players", int(v)))
	p.add_child(Ui.row("Pilots", players_spin))
	p.add_child(Ui.row("Match", _score_choice()))
	p.add_child(HSeparator.new())
	var b := Ui.button("▶  START", func(): start_requested.emit("local"))
	p.add_child(b)
	p.add_child(Ui.button("‹  BACK", func(): show_page("title")))


func _page_online(stack: Node) -> void:
	var p := _new_page(stack, "online")
	p.add_child(Ui.label("ONLINE", 20))
	var name_edit := LineEdit.new(); name_edit.text = App.settings["name"]
	name_edit.max_length = 12
	name_edit.text_changed.connect(func(t): App.settings["name"] = t)
	p.add_child(Ui.row("Pilot name", name_edit))
	net_players_spin = SpinBox.new()
	net_players_spin.min_value = 1; net_players_spin.max_value = 2
	net_players_spin.value_changed.connect(func(v): App.set_setting("local_players", int(v)))
	p.add_child(Ui.row("Pilots here", net_players_spin))
	var addr_edit := LineEdit.new(); addr_edit.text = App.settings["address"]
	addr_edit.text_changed.connect(func(t): App.settings["address"] = t)
	addr_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var port_edit := LineEdit.new(); port_edit.text = str(App.settings["port"])
	port_edit.custom_minimum_size.x = 90
	port_edit.text_changed.connect(func(t): App.settings["port"] = int(t))
	var hb := HBoxContainer.new()
	hb.add_child(addr_edit); hb.add_child(port_edit)
	p.add_child(Ui.row("Host : port", hb))
	p.add_child(HSeparator.new())
	p.add_child(Ui.label("Hosting uses this level and score limit; joiners get the host's map.", 12, 0.7, true))
	_map_section(p)
	p.add_child(Ui.row("Match", _score_choice()))
	var net := HBoxContainer.new()
	var b_host := Ui.button("◆  HOST", func(): start_requested.emit("host"))
	b_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var b_join := Ui.button("➜  JOIN", func(): start_requested.emit("client"))
	b_join.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	net.add_child(b_host); net.add_child(b_join)
	p.add_child(net)
	p.add_child(HSeparator.new())
	url_edit = LineEdit.new(); url_edit.text = App.settings["maps_url"]
	url_edit.text_changed.connect(func(t): App.settings["maps_url"] = t)
	url_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var dl := HBoxContainer.new()
	dl.add_child(url_edit)
	dl.add_child(Ui.button("⬇ FETCH MAPS", _download_maps))
	p.add_child(Ui.row("Map server", dl))
	status = Ui.label("", 12, 0.8, true)
	p.add_child(status)
	p.add_child(Ui.button("‹  BACK", func(): show_page("title")))


func _page_settings(stack: Node) -> void:
	var p := _new_page(stack, "settings")
	p.add_child(Ui.label("SETTINGS", 20))
	var win := Ui.choice(["Windowed", "Fullscreen"], 1 if App.settings["fullscreen"] else 0,
		func(i): App.set_setting("fullscreen", i == 1))
	p.add_child(Ui.row("Display", win))
	var vs := Ui.choice(["On", "Off"], 0 if App.settings["vsync"] else 1, func(i): App.set_setting("vsync", i == 0))
	p.add_child(Ui.row("V-Sync", vs))
	quality_opt = Ui.choice(["High — volumetric fog, SSAO, shadows", "Low — for older GPUs"],
		0 if App.settings["quality"] == "high" else 1, func(i): App.set_quality("high" if i == 0 else "low"))
	p.add_child(Ui.row("Effects", quality_opt))
	var shake := Ui.choice(["On", "Off"], 0 if App.settings["shake"] else 1, func(i): App.set_setting("shake", i == 0))
	p.add_child(Ui.row("Screen shake", shake))
	style_opt = OptionButton.new()
	style_opt.add_item("Level's own")          # item 0: follow each map's "style"
	for s in App.styles:
		style_opt.add_item(s["name"])
	style_opt.item_selected.connect(func(i): App.set_style_pick("level" if i == 0 else App.styles[i - 1]["id"]))
	p.add_child(Ui.row("Style  (F1-F5)", style_opt))
	for v in [["Master volume", "vol_master"], ["Music volume", "vol_music"], ["Effects volume", "vol_sfx"]]:
		var key: String = v[1]
		p.add_child(Ui.row(v[0], Ui.slider(float(App.settings[key]), func(x): App.set_setting(key, x))))
	p.add_child(HSeparator.new())
	p.add_child(Ui.button("⌨  CONTROLS", func(): show_page("controls")))
	p.add_child(Ui.button("‹  BACK", func(): show_page("title")))


func _page_controls(stack: Node) -> void:
	var p := _new_page(stack, "controls")
	p.add_child(Ui.label("CONTROLS — click a key, then press the new one (Esc cancels)", 16, 1.0, true))
	var g := GridContainer.new()
	g.columns = App.ACTIONS.size() + 1
	g.add_theme_constant_override("h_separation", 6)
	g.add_child(Label.new())
	for a in App.ACTIONS:
		var l := Ui.label(str(a).to_upper(), 12, 0.7)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		g.add_child(l)
	for pi in App.MAX_LOCAL:
		g.add_child(Ui.label("P%d" % (pi + 1)))
		for ai in App.ACTIONS.size():
			var v := Vector2i(pi, ai)
			var b := Button.new()
			b.custom_minimum_size = Vector2(92, 0)
			b.alignment = HORIZONTAL_ALIGNMENT_CENTER
			b.pressed.connect(func(): _start_rebind(v))
			key_buttons[v] = b
			g.add_child(b)
	p.add_child(g)
	p.add_child(Ui.label("Gamepad N drives pilot N: stick / d-pad turn · A or RT thrust · X or RB fire · B or LB missile · Start pause", 12, 0.7, true))
	p.add_child(Ui.button("↺  RESET TO DEFAULTS", _reset_keys))
	p.add_child(Ui.button("‹  BACK", func(): show_page("settings")))


func _reset_keys() -> void:
	App.reset_keys()
	_sync_keys()


func _start_rebind(v: Vector2i) -> void:
	_sync_keys()
	_rebinding = v
	key_buttons[v].text = "press…"


func _sync_keys() -> void:
	for v in key_buttons:
		key_buttons[v].text = App.key_name(v.x, v.y)


func _sync_widgets() -> void:
	players_spin.set_value_no_signal(clampi(int(App.settings["local_players"]), 1, App.MAX_LOCAL))
	net_players_spin.set_value_no_signal(clampi(int(App.settings["local_players"]), 1, 2))
	var si := SCORE_LIMITS.find(int(App.settings["score_limit"]))
	for o in score_opts:
		o.selected = si if si >= 0 else 1
	_sync_keys()


func _input(e: InputEvent) -> void:
	if _rebinding.x >= 0 and e is InputEventKey and e.pressed and not e.echo:
		var k := e as InputEventKey
		if k.physical_keycode != KEY_ESCAPE:
			App.rebind(_rebinding.x, _rebinding.y, k.physical_keycode)
		_rebinding = Vector2i(-1, -1)
		_sync_keys()
		get_viewport().set_input_as_handled()


func _unhandled_input(e: InputEvent) -> void:
	if e.is_action_pressed("ui_cancel") and _back.has(page):
		Sound.play("ui_back")
		show_page(_back[page])
		get_viewport().set_input_as_handled()


# ------------------------------------------------------------------ maps

func _fill_maps() -> void:
	var sel := 0
	for i in App.maps.size():
		if App.maps[i]["id"] == App.settings["map_id"]:
			sel = i
	for o in map_opts:
		o.clear()
		for m in App.maps:
			o.add_item("%s%s" % [m["name"], "  ⬇" if m["source"] == "downloaded" else ""])
		if App.maps.size():
			o.selected = sel
	if App.maps.size():
		_on_map(sel)


func _on_map(i: int) -> void:
	var m: Dictionary = App.maps[i]
	App.settings["map_id"] = m["id"]
	for o in map_opts:
		o.selected = i
	_preview_map(m["id"])
	for d in map_descs:
		d.text = "%s\n%d-%d pilots · %s" % [m["description"], int(m["players"][0]), int(m["players"][1]), _map_info]


func _pad_summary(d: Dictionary) -> String:
	var n := {"home": 0, "fuel": 0, "ammo": 0, "missiles": 0}
	for p in d["pads"]:
		var k := str(p.get("kind", "home" if int(p.get("home", -1)) >= 0 else "fuel"))
		n[k] = n.get(k, 0) + 1
	var parts := ["%d home pads" % n["home"]]
	if n["fuel"]: parts.append("%d fuel" % n["fuel"])
	if n["ammo"]: parts.append("%d ammo" % n["ammo"])
	if n["missiles"]: parts.append("%d missile depot%s" % [n["missiles"], "s" if n["missiles"] > 1 else ""])
	return ", ".join(parts)


func _restyle() -> void:
	Ui.restyle()
	var pick := str(App.settings["style_pick"])
	style_opt.selected = 0 if pick == "level" else App.style_id_index(pick) + 1
	var i := App.style_id_index(App.map_style)
	style_opt.set_item_text(0, "Level's own — %s" % (App.styles[i]["name"] if i >= 0 else "none"))
	title.add_theme_color_override("font_color", App.col("ui.accent", App.col("ui.fg", Color.WHITE)))
	style_note.text = "Style: %s — inspired by %s. %s   (F1-F5 / Tab to flip)" % [App.style()["name"], App.style().get("inspired_by", "?"), App.style().get("tagline", "")]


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
	_map_info = _pad_summary(d)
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
