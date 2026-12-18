extends Control
## Front end: title -> Play (level tiles) / Online (host -> level tiles, join) / Options / Keys, over a live 2.5D preview of
## the selected map in its style (own World3D: Level + Stage + a slowly drifting camera).
## Pages are plain Control trees built in code; focus navigation works with mouse, keyboard
## (arrows, Enter, Esc = back) and gamepads (d-pad, A, B = back).

signal start_requested(mode: String)
signal editor_requested         # "Make a level" (main.gd opens editor.gd)

const LevelScript := preload("res://scripts/level.gd")
const StageScript := preload("res://scripts/stage.gd")
const BotScript := preload("res://scripts/bot.gd")
const LanScript := preload("res://scripts/lan.gd")   # games on the same network (online page)
const SCORE_LIMITS := [3, 5, 10, 20, 0]
const SCORE_NAMES := ["3", "5", "10", "20", "∞"]
const ArsenalScript := preload("res://scripts/arsenal.gd")
const ACTION_NAMES := ["Turn left", "Turn right", "Thrust", "Shoot", "Missile", "Power-up"]  # i18n

var pages := {}                 # name -> VBoxContainer
var page := ""
var _back := {"local": "title", "online": "title", "host": "online", "settings": "title", "controls": "settings", "credits": "title"}
var tile_grids: Array[GridContainer] = []
var map_descs: Array[Label] = []
var score_pills: Array[Container] = []
var style_pills: Container
var quality_pills: Container
var players_pills: Container
var net_players_pills: Container
var bot_pills: Array[Container] = []        # computer pilots: how many (local + host page)
var bot_level_pills: Array[Container] = []  # computer pilots: how good
var url_edit: LineEdit
var status: Label               # online page status (also used by main.gd --fetch)
var style_note: Label
var title: Label
var title_rule: TextureRect      # the hairline under the logo
var tagline: Label
var _gap: Control                # logo to page
var _scrim_k := 0.0              # 0 front page .. 1 sub-pages (darker, wider)
var scrim: TextureRect           # darkens the menu side of the live preview (_restyle)
var preview_post: ColorRect      # the style's post-FX on the live preview only, so the words stay crisp
var key_buttons := {}           # Vector2i(pilot, action) -> Button
var _rebinding := Vector2i(-1, -1)
var http: HTTPRequest
var preview_vp: SubViewport
var preview_cam: Camera3D
var preview_level: Node2D
var preview_stage: Node3D
var _map_cache := {}            # id -> parsed map (thumbnails)
var _pan := 0.0
var _scroll: ScrollContainer     # around the page stack; as tall as the page, or the room left
var lan_list: VBoxContainer       # online page: one big JOIN button per game found on the network
var _lan: Node                    # lan.gd looking while the online page shows
var pad_buttons := []           # [Button, pilot index] — which controller each pilot has (pads.gd)
var _joining := -1              # pilot waiting for "press A on your controller", -1 = none
var hull_buttons := []          # [Button, pilot index] — one ship picker per pilot (arsenal.gd HULLS)
var language_pills: Container    # Options: Auto + each language (l10n.gd)
var _ver: Label
var _title_foot: Control         # credits + version, front page only


func _ready() -> void:
	# parent is a plain Node, so anchors alone don't size us: follow the window
	_fit()
	get_viewport().size_changed.connect(_fit)
	theme = Ui.theme()
	_build_preview()
	App.pads.changed.connect(_sync_pads)

	scrim = TextureRect.new()   # the menu side of the screen darkens; the live cave stays clear beside it
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	scrim.stretch_mode = TextureRect.STRETCH_SCALE
	scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(scrim)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_top", 44)
	margin.add_theme_constant_override("margin_bottom", 28)
	margin.add_theme_constant_override("margin_left", 72)
	margin.add_theme_constant_override("margin_right", 72)   # the edge the column sits on in Hebrew (RTL)
	add_child(margin)
	var colm := VBoxContainer.new()
	colm.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	colm.custom_minimum_size.x = 640
	colm.add_theme_constant_override("separation", 6)
	margin.add_child(colm)
	title = Ui.label("CAVERN", 80)
	title.add_theme_font_override("font", Ui.logo(16.0))
	title.add_theme_constant_override("shadow_offset_x", 0)
	title.add_theme_constant_override("shadow_offset_y", 0)
	title.add_theme_constant_override("shadow_outline_size", 14)
	colm.add_child(title)
	title_rule = Ui.fade_line(Color.WHITE, 300.0)
	colm.add_child(title_rule)
	tagline = Ui.caption("A cave flyer for one to four pilots", 13)
	colm.add_child(tagline)
	_gap = Control.new()
	colm.add_child(_gap)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", StyleBoxEmpty.new())   # no box: the scrim carries the page
	colm.add_child(panel)
	_scroll = ScrollContainer.new()   # pages scroll when they don't fit (Huge words): access.gd
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = true
	_scroll.focus_mode = Control.FOCUS_NONE
	panel.add_child(_scroll)
	var stack := VBoxContainer.new()
	stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(stack)

	_page_title(stack)
	_page_play(stack, "local")
	_page_online(stack)
	_page_play(stack, "host")
	_page_settings(stack)
	_page_controls(stack)
	Credits.build(_new_page(stack, "credits"), func(): show_page("title"))   # [release] scripts/credits.gd
	ModeMenu.build_pages(self, stack)   # Rules + Records pages (mode_menu.gd)
	AccessMenu.build(self, stack)       # Helpers page: words size, colours, assists (access_menu.gd)
	MissionMenu.build(self, stack)      # Missions page (mission_menu.gd)

	var spring := Control.new()          # pushes the style note to the bottom edge
	spring.size_flags_vertical = Control.SIZE_EXPAND_FILL
	colm.add_child(spring)
	var bottom := HBoxContainer.new()   # style note, then (front page) credits + version
	bottom.add_theme_constant_override("separation", 24)
	colm.add_child(bottom)
	style_note = Ui.caption("", 11)
	style_note.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bottom.add_child(style_note)
	bottom.add_child(_title_foot)

	http = HTTPRequest.new()
	http.body_size_limit = MapLimits.MAX_BYTES   # [release] untrusted servers: cap downloads
	add_child(http)
	_fill_maps()
	App.maps_changed.connect(_fill_maps)
	App.style_changed.connect(_restyle)
	_restyle()
	show_page("title")
	if not App.mission.is_empty():   # back from a mission: straight to the mission list
		App.mission = {}
		show_page("missions")
	Release.crash_note(self)   # [release] "closed by surprise last time" note, only after a crash


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _scroll:
		_fit_page.call_deferred()


func _fit_page() -> void:
	## the panel is as tall as the page, but never taller than the window: then it scrolls
	var want := (_scroll.get_child(0) as Control).get_combined_minimum_size().y
	var colm := _scroll.get_parent().get_parent() as Control
	var others := colm.get_combined_minimum_size().y - _scroll.custom_minimum_size.y
	_scroll.custom_minimum_size.y = minf(want, size.y - 72.0 - others)
	_scroll.scroll_vertical = 0
	_scroll.set_deferred("scroll_vertical", 0)   # after follow_focus ran against the old size
	if page in ["local", "host"]:
		_focus_selected_tile(page)   # keep the picked tile in view


# ------------------------------------------------------------------ pages

func _new_page(stack: Node, pname: String) -> VBoxContainer:
	var p := VBoxContainer.new()
	p.name = pname
	p.add_theme_constant_override("separation", 10)
	stack.add_child(p)
	pages[pname] = p
	return p


func show_page(n: String) -> void:
	page = n
	_rebinding = Vector2i(-1, -1)
	if _joining >= 0:
		_joining = -1
		_sync_pads()
	for k in pages:
		pages[k].visible = k == n
	# the big logo only on the front page; sub-pages need the room
	var front := n == "title"
	title.add_theme_font_size_override("font_size", 80 if front else 34)
	title.add_theme_font_override("font", Ui.logo(16.0 if front else 8.0))
	title_rule.custom_minimum_size.x = 300.0 if front else 180.0
	tagline.visible = front
	_gap.custom_minimum_size.y = 18.0 if front else 6.0
	style_note.visible = n in ["title", "settings"]
	_title_foot.visible = front
	_scrim_to(0.0 if front else 1.0)
	if n == "missions":
		MissionMenu.refresh(self)   # stars and locks
	_sync_widgets()
	Access.scale_text(self)   # words size (access.gd)
	_fit_page.call_deferred()
	_lan_look(n == "online")
	Ui.reveal(pages[n])
	Ui.first_focus(pages[n])
	if n in ["local", "host"]:
		_focus_selected_tile.call_deferred(n)


func _page_title(stack: Node) -> void:
	var p := _new_page(stack, "title")
	p.add_theme_constant_override("separation", 2)
	p.add_child(Ui.big_button("PLAY", "Up to 4 pilots on one screen", func(): show_page("local")))
	p.add_child(Ui.big_button("MISSIONS", "Learn to fly, then win stars, alone or with a friend", func(): show_page("missions")))
	# [release] browsers can't do ENet (UDP): online stays visible but greyed, with a friendly why
	var online := Release.online_available()
	var b_online := Ui.big_button("PLAY ONLINE", "Fly with friends on other computers" if online
		else "Download Cavern to fly online (not in the browser)", func(): show_page("online"))
	b_online.disabled = not online
	p.add_child(b_online)
	p.add_child(Ui.big_button("MAKE A LEVEL", "Dig your own cave", func(): editor_requested.emit()))
	p.add_child(Ui.big_button("OPTIONS", "Sound, screen and keys", func(): show_page("settings")))
	p.add_child(Ui.big_button("RECORDS", "Best laps and races, pilot totals", func(): show_page("records")))
	if not OS.has_feature("web"):   # a browser tab can't quit itself
		p.add_child(Ui.big_button("QUIT", "", func(): Sound.quit()))
	var foot := HBoxContainer.new()   # [release] credits link + version; sits in the bottom line (_ready)
	foot.add_theme_constant_override("separation", 16)
	var b_credits := Ui.item("CREDITS", func(): show_page("credits"))
	b_credits.add_theme_font_size_override("font_size", 13)
	b_credits.custom_minimum_size.y = 34
	b_credits.tooltip_text = "Who made Cavern, and the music, sounds and engine"
	foot.add_child(b_credits)
	var ver := Ui.caption(tr("version %s") % Release.version(), 11)
	_ver = ver
	ver.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	foot.add_child(ver)
	_title_foot = foot


func _page_play(stack: Node, mode: String) -> void:
	## the level picker: a grid of picture tiles. "local" plays here, "host" opens an online game.
	var p := _new_page(stack, mode)
	p.add_child(Ui.heading("Pick a cave" if mode == "local" else "Host a game: pick a cave", 24))
	p.add_child(ModeMenu.mode_row(self))   # Dogfight / Teams / Race / Cargo
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 248)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	var g := GridContainer.new()
	g.columns = 3
	g.add_theme_constant_override("h_separation", 10)
	g.add_theme_constant_override("v_separation", 10)
	g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(g)
	p.add_child(scroll)
	tile_grids.append(g)
	var d := Ui.label("", 15, 0.8)
	d.clip_text = true
	d.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	map_descs.append(d)
	p.add_child(d)
	p.add_child(Ui.row("More levels", _levels_row(), 150))
	var n := App.MAX_LOCAL if mode == "local" else 2
	var names := []
	for i in n:
		names.append(str(i + 1))
	var pp := Ui.pills(names, int(App.settings["local_players"]) - 1,
		_set_pilots, 56.0)
	if mode == "local":
		players_pills = pp
	else:
		net_players_pills = pp
	p.add_child(Ui.row("Pilots" if mode == "local" else "Pilots here", pp, 150))
	p.add_child(Ui.row("Controllers", _pad_row(n), 150))
	p.add_child(Ui.row("Ships", _hull_row(n), 150))
	p.add_child(Ui.row("Robot pilots", _bot_row(), 150))   # computer pilots (bot.gd)
	var sp := Ui.pills(SCORE_NAMES, 1, func(i): App.set_setting("score_limit", SCORE_LIMITS[i]), 56.0)
	score_pills.append(sp)
	var score_row := Ui.row("Wins needed", sp, 150)
	score_row.add_to_group("score_rows")   # ModeMenu renames / hides it per mode
	p.add_child(score_row)
	p.add_child(ModeMenu.laps_row(self))
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	h.add_child(Ui.back(func(): show_page(_back[mode])))
	h.add_child(ModeMenu.rules_button(self, mode))
	var go := Ui.primary("START" if mode == "local" else "START HOSTING", func(): start_requested.emit(mode))
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(go)
	p.add_child(h)


func _levels_row() -> HBoxContainer:
	## levels from friends and the community: a level file, one pasted from a message, or the community pack
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	var row := []
	if not OS.has_feature("web"):   # browsers can't open files from disk this way
		row.append(["OPEN FILE", _open_level_file])  # i18n
	row.append(["PASTE", _paste_level])  # i18n
	row.append(["GET MORE", _get_community])  # i18n
	for r in row:
		var b := Ui.button(r[0], r[1])
		b.custom_minimum_size = Vector2(0, 46)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		h.add_child(b)
	return h


func _open_level_file() -> void:
	var fd := FileDialog.new()
	fd.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.use_native_dialog = true
	fd.filters = PackedStringArray(["*.json ; " + tr("Cavern levels")])
	fd.title = tr("Open a level")
	fd.files_selected.connect(_files_picked.bind(fd))
	fd.canceled.connect(fd.queue_free)
	add_child(fd)
	fd.popup_centered_ratio(0.7)


func _files_picked(files: PackedStringArray, fd: FileDialog) -> void:
	App._on_files_dropped(files)
	fd.queue_free()


func _paste_level() -> void:
	var text := DisplayServer.clipboard_get()
	if text.strip_edges() == "":
		App.pads.say(tr("Nothing to paste. Copy a level from a message first."))
		return
	App.pads.say(App.level_note(App.add_level_text(text)))


func _get_community() -> void:
	await _download_maps(App.COMMUNITY_URL)


func _hull_row(n: int) -> HBoxContainer:
	## one button per pilot; pressing it swaps to the next ship (Dart -> Classic -> Tank)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	for li in n:
		var b := Button.new()
		b.custom_minimum_size = Vector2(0, 46)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.pressed.connect(_cycle_hull.bind(li))
		h.add_child(b)
		hull_buttons.append([b, li])
	_sync_hulls()
	return h


func _pad_row(n: int) -> HBoxContainer:
	## one button per pilot: press it, then press A on the controller that pilot will hold
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	for li in n:
		var b := Button.new()
		b.custom_minimum_size = Vector2(0, 46)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.tooltip_text = tr("Press this, then press A on the controller this pilot will use (Enter = keys only)")
		b.pressed.connect(_start_join.bind(li))
		h.add_child(b)
		pad_buttons.append([b, li])
	_sync_pads()
	return h


func _start_join(li: int) -> void:
	_joining = li
	_sync_pads()


func _sync_pads() -> void:
	for e in pad_buttons:
		if not is_instance_valid(e[0]):
			continue
		e[0].text = "%d · %s" % [e[1] + 1, tr("Press A") if e[1] == _joining else App.pads.label(e[1])]
		e[0].modulate = Color.WHITE if e[1] < int(App.settings["local_players"]) else Color(1, 1, 1, 0.45)


func _join_input(e: InputEvent) -> bool:
	## while a pilot waits for a controller: any pad button takes the seat; Enter/Space = keys; Esc stops
	if _joining < 0:
		return false
	if e is InputEventJoypadButton and e.pressed:
		App.pads.assign(_joining, e.device)
	elif e is InputEventKey and e.pressed and not e.echo and e.physical_keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		App.pads.assign(_joining, -1)
	elif e is InputEventKey and e.pressed and e.physical_keycode == KEY_ESCAPE:
		_joining = -1
		_sync_pads()
		return true
	else:
		return e is InputEventJoypadButton or e is InputEventJoypadMotion   # keep pads from moving the menu meanwhile
	Sound.play("ui_press")
	_joining += 1   # the next pilot picks theirs straight away
	if _joining >= int(App.settings["local_players"]):
		_joining = -1
	_sync_pads()
	return true


func _set_pilots(i: int) -> void:
	App.set_setting("local_players", i + 1)
	_sync_hulls()
	_sync_pads()


func _cycle_hull(li: int) -> void:
	var ids: Array = ArsenalScript.HULL_IDS
	App.set_hull(li, ids[(ids.find(App.hull_for(li)) + 1) % ids.size()])
	_sync_hulls()


func _sync_hulls() -> void:
	for e in hull_buttons:
		var hd: Dictionary = ArsenalScript.hull(App.hull_for(e[1]))
		e[0].text = "%d · %s" % [e[1] + 1, tr(hd["name"])]
		e[0].tooltip_text = hd["hint"]
		e[0].modulate = Color.WHITE if e[1] < int(App.settings["local_players"]) else Color(1, 1, 1, 0.45)


func _bot_row() -> HBoxContainer:
	## computer pilots: how many (they get no screen) + how good
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 24)
	var bp := Ui.pills(["0", "1", "2", "3"], clampi(int(App.settings.get("bots", 0)), 0, 3),
		func(i): App.set_setting("bots", i), 56.0)
	bot_pills.append(bp)
	h.add_child(bp)
	var lp := Ui.pills(["Easy", "Normal", "Hard"], maxi(BotScript.LEVEL_IDS.find(App.settings.get("bot_level", "normal")), 0),
		func(i): App.set_setting("bot_level", BotScript.LEVEL_IDS[i]), 84.0)
	bot_level_pills.append(lp)
	h.add_child(lp)
	return h


func _tile(m: Dictionary, i: int, group: ButtonGroup) -> Button:
	var b := Button.new()
	b.theme_type_variation = "Tile"
	b.toggle_mode = true
	b.button_group = group
	b.custom_minimum_size = Vector2(186, 148)
	b.pressed.connect(func(): _on_map(i))
	b.set_meta("map_id", m["id"])
	var v := VBoxContainer.new()
	v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 8)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_theme_constant_override("separation", 4)
	var th := MapThumb.new()
	th.custom_minimum_size = Vector2(0, 100)
	th.size_flags_vertical = Control.SIZE_EXPAND_FILL
	th.setup(_map_data(m["id"]))
	v.add_child(th)
	var mark: String = "  ↓" if m["source"] == "downloaded" else ("  ✎" if m["source"] == "made" else "")
	var l := Ui.label(m["name"] if mark == "" else "%s%s" % [m["name"], mark], 14)   # a bare name translates itself (l10n.gd)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(l)
	b.add_child(v)
	return b


func _map_data(id: String) -> Dictionary:
	if not _map_cache.has(id):
		var d = JSON.parse_string(App.map_text(id))
		_map_cache[id] = d if App.validate_map(d) else {}
	return _map_cache[id]


func _focus_selected_tile(mode: String) -> void:
	var g: GridContainer = tile_grids[0 if mode == "local" else 1]
	for b in g.get_children():
		if b is Button and b.button_pressed:
			b.grab_focus()
			return


func _page_online(stack: Node) -> void:
	var p := _new_page(stack, "online")
	p.add_child(Ui.heading("Play online", 24))
	var name_edit := LineEdit.new(); name_edit.text = App.settings["name"]
	name_edit.max_length = 12
	name_edit.text_changed.connect(func(t): App.settings["name"] = t)
	p.add_child(Ui.row("Your name", name_edit, 170))
	p.add_child(Ui.big_button("HOST A GAME", "Pick a cave, then friends join you", func(): show_page("host")))
	p.add_child(HSeparator.new())
	p.add_child(Ui.caption("Games near you", 13))
	lan_list = VBoxContainer.new()
	lan_list.add_theme_constant_override("separation", 6)
	p.add_child(lan_list)
	_fill_lan()
	p.add_child(Ui.caption("Or join a friend: type their invite words, or an address" if Release.internet_available() else "Or join a friend: type their address", 13))
	var addr_edit := LineEdit.new(); addr_edit.text = App.settings["address"]
	addr_edit.text_changed.connect(func(t): App.settings["address"] = t)
	addr_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	addr_edit.placeholder_text = "e.g. grape-otter-lunch, or 192.168.1.20" if Release.internet_available() else "e.g. 192.168.1.20"
	var port_edit := LineEdit.new(); port_edit.text = str(App.settings["port"])
	port_edit.custom_minimum_size.x = 90
	port_edit.tooltip_text = "port"
	port_edit.text_changed.connect(func(t): App.settings["port"] = int(t))
	var hb := HBoxContainer.new()
	hb.add_child(addr_edit); hb.add_child(port_edit)
	var b_join := Ui.button("JOIN", func(): start_requested.emit("client"))
	b_join.custom_minimum_size.x = 130
	b_join.alignment = HORIZONTAL_ALIGNMENT_CENTER
	hb.add_child(b_join)
	p.add_child(hb)
	p.add_child(HSeparator.new())
	p.add_child(Ui.caption("Get more caves from the internet", 13))
	url_edit = LineEdit.new(); url_edit.text = App.settings["maps_url"]
	url_edit.text_changed.connect(func(t): App.settings["maps_url"] = t)
	url_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var dl := HBoxContainer.new()
	dl.add_child(url_edit)
	var b_dl := Ui.button("GET", _download_maps)
	b_dl.custom_minimum_size.x = 130
	b_dl.alignment = HORIZONTAL_ALIGNMENT_CENTER
	dl.add_child(b_dl)
	p.add_child(dl)
	status = Ui.label("", 14, 0.8, true)
	p.add_child(status)
	var back := Ui.back(func(): show_page("title"))
	back.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	p.add_child(back)


func _lan_look(on: bool) -> void:
	## look for games on the network only while the online page is open
	if on and not _lan:
		_lan = LanScript.new().look()
		_lan.changed.connect(_fill_lan)
		add_child(_lan)
	elif not on and _lan:
		_lan.queue_free()
		_lan = null
	_fill_lan()


func _fill_lan() -> void:
	var had_focus := false
	for c in lan_list.get_children():
		had_focus = had_focus or c.has_focus()
		lan_list.remove_child(c)
		c.queue_free()
	var found: Array = _lan.games.values() if _lan else []
	if found.is_empty():
		lan_list.add_child(Ui.label("Looking for games on your network…", 14, 0.7))
		return
	for g in found.slice(0, 4):
		var hint := tr_n("%s · %d pilot", "%s · %d pilots", g["players"]) % [tr(g["map"]), g["players"]]
		var b := Ui.big_button(tr("FLY WITH %s") % g["name"].to_upper(), hint, _join_lan.bind(g))
		lan_list.add_child(b)
	if had_focus:
		lan_list.get_child(0).grab_focus()


func _join_lan(g: Dictionary) -> void:
	App.settings["address"] = g["ip"]
	App.settings["port"] = g["port"]
	start_requested.emit("client")


const RENDER_SCALES := [1.0, 0.75, 0.5]   # Resolution pills: 3D resolution, upscaled by the engine (view3d.gd)


func _page_settings(stack: Node) -> void:
	var p := _new_page(stack, "settings")
	p.add_child(Ui.heading("Options", 24))
	for v in [["Volume", "vol_master"], ["Music", "vol_music"], ["Sounds", "vol_sfx"]]:  # i18n
		var key: String = v[1]
		p.add_child(Ui.row(v[0], Ui.slider(float(App.settings[key]), func(x): App.set_setting(key, x))))
	p.add_child(Ui.row("Full screen", Ui.pills(["Off", "On"], 1 if App.settings["fullscreen"] else 0,
		func(i): App.set_setting("fullscreen", i == 1), 90.0)))
	p.add_child(Ui.row("Screen shake", Ui.pills(["Off", "On"], 1 if App.settings["shake"] else 0,
		func(i): App.set_setting("shake", i == 1), 90.0)))
	p.add_child(Ui.row("Rumble", Ui.pills(["Off", "On"], 1 if App.settings.get("rumble", true) else 0,
		func(i): App.set_setting("rumble", i == 1), 90.0)))
	p.add_child(Ui.row("Breakable walls", Ui.pills(["Off", "On"], 1 if App.settings["breakable"] else 0,
		func(i): App.set_setting("breakable", i == 1), 90.0)))
	quality_pills = Ui.pills(["Fancy", "Fast"], 0 if App.settings["quality"] == "high" else 1,
		func(i): App.set_quality("high" if i == 0 else "low"), 90.0)
	quality_pills.tooltip_text = "Fast is for older computers"
	p.add_child(Ui.row("Graphics", quality_pills))
	p.add_child(Ui.row("Resolution", Ui.pills(["Full", "75%", "50%"], maxi(0, RENDER_SCALES.find(float(App.settings["render_scale"]))),
		func(i): App.set_setting("render_scale", RENDER_SCALES[i]), 90.0)))
	p.add_child(Ui.row("No tearing", Ui.pills(["Off", "On"], 1 if App.settings["vsync"] else 0,
		func(i): App.set_setting("vsync", i == 1), 90.0)))
	var looks := ["Cave's own"]  # i18n
	for s in App.styles:
		looks.append(s["name"])
	style_pills = Ui.pills(looks, 0, _on_style_pill, 90.0, true)
	p.add_child(Ui.row("World look", style_pills))
	language_pills = Ui.pills(L10n.pill_names(), L10n.pick_index(),   # l10n.gd: the menu re-translates live
		func(i): App.set_setting("language", L10n.LANGS[i]), 90.0, true)
	p.add_child(Ui.row("Language", language_pills))
	p.add_child(HSeparator.new())
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	h.add_child(Ui.back(func(): show_page("title")))
	var keys := Ui.button("CHANGE KEYS", func(): show_page("controls"))
	keys.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	keys.alignment = HORIZONTAL_ALIGNMENT_CENTER
	h.add_child(keys)
	var helpers := Ui.button("HELPERS", func(): show_page("helpers"))   # access_menu.gd
	helpers.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	helpers.alignment = HORIZONTAL_ALIGNMENT_CENTER
	helpers.tooltip_text = "Bigger words, easy colours, slower game, flying helpers"
	h.add_child(helpers)
	p.add_child(h)


func _on_style_pill(i: int) -> void:
	App.set_style_pick("level" if i == 0 else App.styles[i - 1]["id"])


func _page_controls(stack: Node) -> void:
	var p := _new_page(stack, "controls")
	p.add_child(Ui.heading("Change keys", 24))
	p.add_child(Ui.label("Click a box, then press the new key. (Esc to cancel)", 16, 0.85))
	var g := GridContainer.new()
	g.columns = App.ACTIONS.size() + 1
	g.add_theme_constant_override("h_separation", 6)
	g.add_theme_constant_override("v_separation", 6)
	g.add_child(Label.new())
	for a in ACTION_NAMES:
		var l := Ui.caption(a, 11)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		g.add_child(l)
	for pi in App.MAX_LOCAL:
		var pl := Ui.heading("P%d" % (pi + 1), 20)
		pl.set_meta("pilot", pi)
		g.add_child(pl)
		for ai in App.ACTIONS.size():
			var v := Vector2i(pi, ai)
			var b := Button.new()
			b.custom_minimum_size = Vector2(100, 44)
			b.alignment = HORIZONTAL_ALIGNMENT_CENTER
			b.add_theme_font_size_override("font_size", 15)
			b.pressed.connect(func(): _start_rebind(v))
			key_buttons[v] = b
			g.add_child(b)
	p.add_child(g)
	p.add_child(Ui.label("Gamepads work too (Xbox, PlayStation, Switch...): Stick turns · A thrust · X shoot · B missile · Y power-up · Start pauses. Pick whose is whose under Controllers before a match.", 15, 0.8, true))
	p.add_child(HSeparator.new())
	p.add_child(Ui.caption("How to fly", 13))
	p.add_child(Ui.label("Turn left and right, and hold thrust to climb against gravity.\nLand gently on a pad to refuel and repair. Some pads restock bullets or homing missiles.\nFly into a crate to collect it: a parachute slows your fall, a shield protects you for 5 seconds. Use it when you like.", 15, 0.8, true))
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	h.add_child(Ui.back(func(): show_page("settings")))
	var rs := Ui.button("START OVER", _reset_keys)
	rs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rs.alignment = HORIZONTAL_ALIGNMENT_CENTER
	h.add_child(rs)
	p.add_child(h)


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
	Ui.set_pill(players_pills, clampi(int(App.settings["local_players"]), 1, App.MAX_LOCAL) - 1)
	Ui.set_pill(net_players_pills, clampi(int(App.settings["local_players"]), 1, 2) - 1)
	var si := SCORE_LIMITS.find(int(App.settings["score_limit"]))
	for sp in score_pills:
		Ui.set_pill(sp, si if si >= 0 else 1)
	_sync_hulls()
	for bp in bot_pills:
		Ui.set_pill(bp, clampi(int(App.settings.get("bots", 0)), 0, 3))
	for lp in bot_level_pills:
		Ui.set_pill(lp, maxi(BotScript.LEVEL_IDS.find(App.settings.get("bot_level", "normal")), 0))
	_sync_keys()
	ModeMenu.sync(self)


func _input(e: InputEvent) -> void:
	if _join_input(e):
		get_viewport().set_input_as_handled()
		return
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
	## (re)build the picture tiles on both level pickers
	_map_cache.clear()
	var sel := 0
	for i in App.maps.size():
		if App.maps[i]["id"] == App.settings["map_id"]:
			sel = i
	for g in tile_grids:
		for c in g.get_children():
			c.queue_free()
		var group := ButtonGroup.new()
		for i in App.maps.size():
			g.add_child(_tile(App.maps[i], i, group))
	if App.maps.size():
		_on_map(sel)
	ModeMenu.sync(self)   # grey out caves without this mode


func _on_map(i: int) -> void:
	var m: Dictionary = App.maps[i]
	App.settings["map_id"] = m["id"]
	for g in tile_grids:
		for b in g.get_children():
			if b is Button and not b.is_queued_for_deletion():
				b.set_pressed_no_signal(b.get_meta("map_id") == m["id"])
	_preview_map(m["id"])
	_show_desc(m)


func _show_desc(m: Dictionary) -> void:
	for d in map_descs:
		d.text = "%s — %s" % [tr(m["name"]), tr(m["description"])]
		d.tooltip_text = tr(m["description"])


func _restyle() -> void:
	Ui.restyle()
	var pick := str(App.settings["style_pick"])
	Ui.set_pill(style_pills, 0 if pick == "level" else App.style_id_index(pick) + 1)
	var fg := App.col("ui.fg", Color.WHITE)
	var accent := App.col("ui.accent", fg)
	title.add_theme_color_override("font_color", fg.lerp(accent, 0.25))
	title.add_theme_color_override("font_shadow_color", Color(accent, 0.16))
	title_rule.modulate = accent
	_paint_scrim()
	Post.apply(preview_post, true)
	style_note.text = tr("World look: %s   ·   F1–F5 to try another") % App.style()["name"]


func _paint_scrim() -> void:
	## a soft dark (or, for paper, light) wash from the menu edge that fades out over the live cave
	var bg := App.col("ui.bg", Color(0.05, 0.05, 0.08))
	var k := _scrim_k
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, lerpf(0.30, 0.48, k), lerpf(0.62, 0.78, k), 1.0])
	g.colors = PackedColorArray([Color(bg, lerpf(0.88, 0.92, k)), Color(bg, lerpf(0.74, 0.86, k)), Color(bg, 0.0), Color(bg, 0.0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 256
	gt.height = 1
	scrim.texture = gt
	scrim.flip_h = L10n.is_rtl()


func _scrim_to(k: float) -> void:
	if not is_node_ready() or is_equal_approx(k, _scrim_k):
		_scrim_k = k
		_paint_scrim()
		return
	create_tween().tween_method(_set_scrim, _scrim_k, k, 0.3)


func _set_scrim(x: float) -> void:
	_scrim_k = x
	_paint_scrim()


func _notification(what: int) -> void:
	## the language changed (Options): plain texts re-translate by themselves; redo the made-up ones
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready() and title:
		_relocalize.call_deferred()


func _relocalize() -> void:
	_ver.text = tr("version %s") % Release.version()
	Ui.set_pill(language_pills, L10n.pick_index())
	_restyle()
	_sync_widgets()
	for m in App.maps:
		if m["id"] == App.settings["map_id"]:
			_show_desc(m)
	_fill_lan()
	var credits := find_child("CreditsText", true, false)
	if credits:
		Credits.fill(credits)
	if page == "missions":
		MissionMenu.refresh(self)
	_fit_page.call_deferred()


# ------------------------------------------------------------------ live preview

func _build_preview() -> void:
	var svc := View3D.new()                    # renders at real screen pixels (view3d.gd)
	add_child(svc)
	preview_vp = svc.vp
	preview_vp.own_world_3d = true
	preview_stage = StageScript.new()
	preview_vp.add_child(preview_stage)
	preview_cam = Camera3D.new()
	preview_cam.near = 0.1
	preview_cam.far = 80.0
	preview_vp.add_child(preview_cam)
	preview_cam.make_current()
	var bb := BackBufferCopy.new()   # the style's post-FX (post.gd) reads the preview only, not the words
	bb.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	add_child(bb)
	preview_post = Post.make_rect()
	add_child(preview_post)


func _preview_map(id: String) -> void:
	var d = JSON.parse_string(App.map_text(id))
	if not App.validate_map(d):
		return
	if preview_level:
		preview_level.queue_free()
	App.use_map(d)
	preview_level = LevelScript.new()
	preview_level.foreground = false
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
	# keep the view inside the cave's rectangle: past its edge there is only the far backdrop (black bands)
	var half := Vector2(view_h * size.x / maxf(size.y, 1.0), view_h) / 2.0 + Vector2(80, 80)
	target.x = sz.x / 2.0 if sz.x <= half.x * 2.0 else clampf(target.x, half.x, sz.x - half.x)
	target.y = sz.y / 2.0 if sz.y <= half.y * 2.0 else clampf(target.y, half.y, sz.y - half.y)
	var pitch := deg_to_rad(App.num("camera.pitch", 0.0) + 4.0)
	preview_cam.fov = rad_to_deg(2.0 * atan(view_h * Look.K / (2.0 * d)))
	var p := Look.to3(target)
	preview_cam.position = p + Vector3(sin(_pan * 0.5) * 0.8, sin(pitch) * d, cos(pitch) * d)
	preview_cam.look_at(p, Vector3.UP)


# ------------------------------------------------------------------ map download

func _note(text: String) -> void:
	## download progress: on the online page's status line and as a toast (the level page has no status line)
	status.text = text
	App.pads.say(text)


func _download_maps(from := "") -> void:
	var url: String = from if from != "" else str(App.settings["maps_url"])
	if http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return                          # already fetching
	_note(tr("Looking for caves at %s ...") % url)
	var err := http.request(url)
	if err != OK:
		_note(tr("Couldn't connect (%s)") % error_string(err))
		return
	var res: Array = await http.request_completed
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		_note(tr("Couldn't get the cave list (result %d, HTTP %d)") % [res[0], res[1]])
		return
	var idx = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	if not (idx is Dictionary) or not (idx.get("maps") is Array):
		_note(tr("That address doesn't have any caves"))
		return
	if idx["maps"].is_empty():
		_note(tr("No levels there yet. Make one and send it in!"))
		return
	var base := url.get_base_dir()
	var had := {}                       # id -> version, so only new levels (or newer versions) count
	for m in App.maps:
		had[m["id"]] = int(m["version"])
	for m in idx["maps"].slice(0, MapLimits.MAX_INDEX_MAPS):   # [release] bounded, malformed entries skipped
		if not (m is Dictionary) or not (m.get("file") is String):
			continue
		var murl := str(m["file"])
		if not murl.begins_with("http"):
			murl = base + "/" + murl
		if http.request(murl) != OK:
			continue
		var r: Array = await http.request_completed
		if r[0] == HTTPRequest.RESULT_SUCCESS and r[1] == 200:
			App.save_downloaded_map((r[3] as PackedByteArray).get_string_from_utf8())
	App.refresh_maps()
	var got := 0
	for m in App.maps:
		if int(m["version"]) > int(had.get(m["id"], 0)):
			got += 1
	_fill_maps()
	_note(tr_n("Got %d new cave! Find it under PLAY.", "Got %d new caves! Find them under PLAY.", got) % got)
