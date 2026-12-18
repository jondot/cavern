extends Node
## Global app state: styles, map repository, settings, input map.

signal style_changed
signal display_changed   # window mode / vsync / render_scale changed (View3D re-applies)
signal maps_changed      # a level was added from a file, the clipboard or the community pack (menu redraws tiles)

const CRATE_KINDS := ["parachute", "shield", "ammo", "missiles", "mines", "spread", "laser", "bomb", "mystery"]
const MAP_FORMAT := "cavern-map/1"
const USER_MAPS := "user://maps"
# the community level pack: levels players sent in (community/ in the game's repository)
const COMMUNITY_URL := "https://raw.githubusercontent.com/jondot/cavern/main/community/index.json"
const COMMUNITY_PAGE := "https://github.com/jondot/cavern/tree/main/community"
const COMMUNITY_SUBMIT := "https://github.com/jondot/cavern/issues/new?template=level.yml"
const OLD_MAPS_URL := "http://127.0.0.1:8000/index.json"   # the default before the community pack
const MAX_LOCAL := 4
const MAX_BOTS := 6                 # computer pilots per match (the menu offers 0-3)
var _session_only := {}             # --bots / --bot_level: key -> saved value (cmdline must not leak into later runs)

var styles: Array[Dictionary] = []
var style_index := 0                # the style currently on screen
const MAIN_STYLE := "luminara"       # the game's main look: shown first and on levels that name no style
var map_style := ""                  # style id the current map asks for ("" = none / unknown)
var maps: Array[Dictionary] = []   # {id, name, path, source, players, description}

var settings := {
	"local_players": 2,
	"map_id": "twin-caverns",
	"address": "127.0.0.1",
	"port": 7777,
	"maps_url": COMMUNITY_URL,
	"name": "pilot",
	"quality": "high",    # high | low  (low: no volumetric fog / SSAO / DOF / spot shadows)
	"style_pick": "level",   # "level" = each map's own style, or a style id to force everywhere
	"score_limit": 5,     # kills to win a match; 0 = no limit
	"fullscreen": false,
	"vsync": true,
	"render_scale": 1.0,  # 3D resolution vs the screen: 1.0 = sharp, lower = faster (View3D, FSR upscaling)
	"shake": true,        # camera shake on explosions
	"rumble": true,       # controller rumble on hits, crashes and shots (pads.gd)
	"breakable": true,    # blasts carve the rock (maps can opt out with "destructible": false)
	"vol_master": 0.8,    # 0..1, applied to the audio buses by Sound
	"vol_music": 0.6,
	"vol_sfx": 0.9,
	"bots": 0,            # computer pilots added to local / hosted matches (bot.gd)
	"bot_level": "normal",   # easy | normal | hard
	"keys": [],           # per-pilot physical keycodes [left, right, thrust, fire, missile]; [] = defaults
	"hulls": ["classic", "classic", "classic", "classic"],   # ship type per local pilot (see arsenal.gd HULLS)
	# game modes and match rules (scripts/modes.gd reads these on the host)
	"game_mode": "dogfight",   # dogfight | teams | race | cargo
	"race_laps": 3,
	"rule_gravity": 1,     # 0 low, 1 normal, 2 high
	"rule_drag": 1,        # 0 thin, 1 normal, 2 thick air
	"rule_cannon": true,
	"rule_missiles": true,
	"rule_crates": true,
	"friendly_fire": false, # teams
	"race_guns": false,    # race: weapons allowed
	# accessibility + helpers (scripts/access.gd)
	"pilot_colors": "normal",   # normal | safe (Okabe-Ito colours colour-blind players can tell apart)
	"text_size": 0,        # 0 normal, 1 big, 2 huge (menus + HUD)
	"calm_fx": false,      # gentle flashing: soft explosion flashes, HUD warnings don't blink
	"game_speed": 1.0,     # 1.0 | 0.75 | 0.5, local matches only
	"help_level": [false, false, false, false],   # per local pilot: ship rights itself
	"help_soft": [false, false, false, false],    # softer crashes and landings
	"help_fuel": [false, false, false, false],    # endless fuel
	"help_aim": [false, false, false, false],     # dotted cannon trajectory
	"help_tap": [false, false, false, false],     # tap thrust on / off instead of holding
	"mission_pilots": 1,   # missions: 1 solo or 2 co-op (scripts/missions.gd)
	"language": "auto",    # auto (the computer's language) | en | es | de | fr | he  (scripts/l10n.gd)
}

var mode := "local"          # local | host | client
var pending_map_text := ""    # map JSON text, used when the host streams a map to us
var test_map := ""            # level editor "Test fly": the map JSON being made (editor.gd); "" = none
var mission := {}             # the mission being played (scripts/missions.gd); {} = a normal match
var team_colors := false      # set by modes.gd in a Teams match: ship_color() answers with team colours
var pads: Pads                # which controller drives which pilot (scripts/pads.gd)


func _ready() -> void:
	Release.begin_session()   # [release] crash note: see scripts/release.gd
	_load_styles()
	refresh_maps()
	_load_settings()
	pads = Pads.new()
	add_child(pads)
	setup_input()
	get_window().files_dropped.connect(_on_files_dropped)   # drop a level file on the window to add it
	_parse_cmdline()
	L10n.apply()   # language (l10n.gd)
	apply_display()


# ---------------------------------------------------------------- styles

func _load_styles() -> void:
	styles.clear()
	var ids := ["umbra", "voxel-storm", "luminara", "papercraft", "steel-abyss"]
	for id in ids:
		var d = _read_json("res://styles/%s.json" % id)
		if d is Dictionary:
			styles.append(d)
	if styles.is_empty():
		push_error("no styles found")
	style_index = maxi(0, style_id_index(MAIN_STYLE))


func style() -> Dictionary:
	return styles[style_index]


func style_id_index(id: String) -> int:
	for i in styles.size():
		if styles[i]["id"] == id:
			return i
	return -1


func set_style(i: int) -> void:
	## Show style i right now (F1-F5 / Tab, screenshots). Doesn't change the menu's pick.
	i = wrapi(i, 0, styles.size())
	if i == style_index:
		return
	style_index = i
	Look.refresh()          # shared 3D materials update in place
	style_changed.emit()


func set_style_pick(pick: String) -> void:
	## Menu choice: "level" follows each map's `style`, a style id forces that style.
	settings["style_pick"] = pick
	_save_settings()
	_apply_pick()


func use_map(d: Dictionary) -> void:
	## Called whenever a map is shown (match or menu preview).
	var id := str(d.get("style", ""))
	map_style = id if style_id_index(id) >= 0 else ""
	_apply_pick()


func _apply_pick() -> void:
	var pick := str(settings["style_pick"])
	var id := pick
	if pick == "level":
		id = map_style if map_style != "" else MAIN_STYLE   # levels without a look use the main one
	var i := style_id_index(id)
	if i >= 0:
		set_style(i)


func set_quality(q: String) -> void:
	settings["quality"] = q
	_save_settings()
	Look.refresh()
	style_changed.emit()


func col(path: String, fallback := Color.MAGENTA) -> Color:
	## col("rock.a") -> Color from current style
	var v: Variant = style()
	for k in path.split("."):
		if v is Dictionary and v.has(k):
			v = v[k]
		elif v is Array and k.is_valid_int() and int(k) < v.size():
			v = v[int(k)]
		else:
			return fallback
	return Color.from_string(str(v), fallback)


func num(path: String, fallback := 0.0) -> float:
	var v: Variant = style()
	for k in path.split("."):
		if v is Dictionary and v.has(k):
			v = v[k]
		else:
			return fallback
	return float(v)


func ship_color(slot: int) -> Color:
	var safe: Variant = Access.ship_color(slot, team_colors)   # "Pilot colours: easy to tell apart"
	if safe != null:
		return safe
	if team_colors:   # red / blue by slot % 2; the second pilot of a team gets a lighter shade
		var tc := col("teams.%d" % (slot % 2), [Color("#e8433a"), Color("#2f8fe8")][slot % 2])
		return tc.lerp(Color.WHITE, 0.3 * ((slot >> 1) & 1))
	var arr: Array = style().get("ships", ["#ffffff"])
	return Color.from_string(str(arr[slot % arr.size()]), Color.WHITE)


# ---------------------------------------------------------------- maps

func refresh_maps() -> void:
	maps.clear()
	var idx = _read_json("res://maps/index.json")
	if idx is Dictionary:
		for m in idx.get("maps", []):
			_register_map("res://maps/" + str(m["file"]), "built-in")
	DirAccess.make_dir_recursive_absolute(USER_MAPS)
	var dir := DirAccess.open(USER_MAPS)
	if dir:
		for f in dir.get_files():
			if f.ends_with(".json") and f != "index.json":
				_register_map(USER_MAPS + "/" + f, "downloaded")


func _register_map(path: String, source: String) -> void:
	if not MapLimits.file_ok(path):   # [release] don't even read oversize files
		push_warning("map file too big: " + path)
		return
	var d = _read_json(path)
	if not validate_map(d):
		push_warning("invalid map: " + path)
		return
	var ver := int(d.get("version", 1))
	for i in maps.size():
		if maps[i]["id"] == d["id"]:
			if ver <= int(maps[i]["version"]):
				return          # only a newer version replaces a map we already have
			maps.remove_at(i)   # e.g. a downloaded v3 overrides the built-in v2
			break
	maps.append({
		# "made" = saved by the level editor (editor.gd / CaveDoc.AUTHOR)
		"id": d["id"], "name": d.get("name", d["id"]), "path": path, "version": ver,
		"source": "made" if source == "downloaded" and d.get("author", "") == "cavern-editor" else source,
		"players": d.get("players", [2, 4]), "description": d.get("description", ""),
	})


func validate_map(d: Variant) -> bool:
	if not (d is Dictionary): return false
	if MapLimits.check(d) != "": return false   # [release] counts, sizes, finite numbers: scripts/map_limits.gd
	if d.get("format", "") != MAP_FORMAT: return false
	if d.has("style") and not (d["style"] is String): return false   # optional style id
	for k in ["id", "size", "solids", "pads"]:
		if not d.has(k): return false
	if not (d["pads"] is Array) or d["pads"].is_empty() or not (d["solids"] is Array): return false
	if not _num_pair(d["size"]): return false
	for p in d["pads"]:
		if not (p is Dictionary) or not _num_pair(p.get("pos")): return false
		if p.has("width") and not (p["width"] is float or p["width"] is int): return false
		if p.has("home") and not (p["home"] is float or p["home"] is int): return false
		if p.has("kind") and not (str(p["kind"]) in ["home", "fuel", "ammo", "missiles"]): return false
		if p.has("stock") and not (p["stock"] is float or p["stock"] is int): return false
	for s in d["solids"]:
		if not (s is Array) or s.size() < 6 or s.size() % 2: return false
	if d.has("crates"):   # optional pick-ups lying in the cave
		if not (d["crates"] is Array): return false
		for c in d["crates"]:
			if not (c is Dictionary) or not _num_pair(c.get("pos")): return false
			if not (str(c.get("kind", "")) in CRATE_KINDS): return false
			if c.has("respawn") and not (c["respawn"] is float or c["respawn"] is int): return false
	if d.has("destructible") and not (d["destructible"] is bool): return false   # breakable walls
	if d.has("unbreakable"):   # optional rock that blasts never carve: simple polygons like solids
		if not (d["unbreakable"] is Array) or d["unbreakable"].size() > 256: return false
		for s in d["unbreakable"]:
			if not (s is Array) or s.size() < 6 or s.size() % 2 or s.size() > 2048: return false
			for v in s:
				if not (v is float or v is int): return false
	if d.has("checkpoints"):   # optional race gates, in order: [{pos, radius}]
		if not (d["checkpoints"] is Array) or d["checkpoints"].size() > 64: return false
		for c in d["checkpoints"]:
			if not (c is Dictionary) or not _num_pair(c.get("pos")): return false
			if not (c.get("radius", 90) is float or c.get("radius", 90) is int) or float(c.get("radius", 90)) <= 0.0: return false
	if d.has("pod") and not (d["pod"] is Dictionary and _num_pair(d["pod"].get("pos"))): return false   # cargo pod spot
	if d.has("modes"):         # optional list of the game modes this map supports
		if not (d["modes"] is Array): return false
		for m in d["modes"]:
			if not (m is String): return false
	if not load("res://scripts/hazards.gd").validate(d): return false   # zones, turrets, gates
	return true


func _num_pair(v: Variant) -> bool:
	return v is Array and v.size() == 2 and (v[0] is float or v[0] is int) and (v[1] is float or v[1] is int)


func hull_for(li: int) -> String:
	## the ship type local pilot li picked (validated: settings files can be stale or hand-edited)
	var h: Variant = settings.get("hulls", [])
	return str(h[li]) if h is Array and li < h.size() and str(h[li]) in ["dart", "classic", "tank"] else "classic"


func set_hull(li: int, id: String) -> void:
	var h := []
	for i in MAX_LOCAL:
		h.append(id if i == li else hull_for(i))
	set_setting("hulls", h)


func map_text(id: String) -> String:
	for m in maps:
		if m["id"] == id:
			return FileAccess.get_file_as_string(m["path"])
	return FileAccess.get_file_as_string(maps[0]["path"]) if maps.size() else ""


func save_downloaded_map(text: String) -> String:
	if not MapLimits.text_ok(text): return ""   # [release] size gate before parsing
	var d = JSON.parse_string(text)
	if not validate_map(d):
		return ""
	var id := str(d["id"]).validate_filename()
	for m in maps:   # never overwrite a level file we keep with an older or equal copy (e.g. your own work)
		if m["id"] == d["id"] and int(m["version"]) >= int(d.get("version", 1)) and str(m["path"]).begins_with(USER_MAPS):
			return id
	var f := FileAccess.open("%s/%s.json" % [USER_MAPS, id], FileAccess.WRITE)
	f.store_string(text)
	f.close()
	return id


func add_level_text(text: String) -> Dictionary:
	## a level someone shared (file, clipboard, message): check it, keep it in user://maps and pick it.
	## Accepts the JSON with chat clutter around it (code fences, a line of text). Returns {ok, name, why}.
	var a := text.find("{")
	var b := text.rfind("}")
	if a < 0 or b <= a:
		return {"ok": false, "why": tr("That isn't a Cavern level.")}
	var body := text.substr(a, b - a + 1)
	if not MapLimits.text_ok(body):
		return {"ok": false, "why": tr("That level is too big.")}
	var d = JSON.parse_string(body)
	if not (d is Dictionary) or d.get("format", "") != MAP_FORMAT:
		return {"ok": false, "why": tr("That isn't a Cavern level.")}
	if not validate_map(d):
		return {"ok": false, "why": tr("That level is broken or made for a newer Cavern.")}
	for m in maps:
		if m["id"] == d["id"] and int(m["version"]) >= int(d.get("version", 1)):
			settings["map_id"] = m["id"]
			maps_changed.emit()
			return {"ok": true, "name": str(m["name"]), "already": true}
	if save_downloaded_map(body) == "":
		return {"ok": false, "why": tr("That level couldn't be saved.")}
	refresh_maps()
	settings["map_id"] = str(d["id"])
	maps_changed.emit()
	return {"ok": true, "name": str(d.get("name", d["id"]))}


func add_level_file(path: String) -> Dictionary:
	if not path.get_extension().to_lower() in ["json", "txt", "cavern"]:
		return {"ok": false, "why": tr("That isn't a Cavern level.")}
	if not MapLimits.file_ok(path):
		return {"ok": false, "why": tr("That level is too big.")}
	return add_level_text(FileAccess.get_file_as_string(path))


func level_note(r: Dictionary) -> String:
	## the toast for add_level_*: what happened, in plain words
	if not r["ok"]:
		return str(r["why"])
	if r.get("already", false):
		return tr("You already have \"%s\". It's picked.") % tr(r["name"])
	return tr("Added \"%s\" to your levels!") % tr(r["name"])


func _on_files_dropped(files: PackedStringArray) -> void:
	for f in files.slice(0, 16):
		pads.say(level_note(add_level_file(f)))


# ---------------------------------------------------------------- input

const KEYS := [
	# left, right, thrust, fire, missile, power-up
	[KEY_A, KEY_D, KEY_W, KEY_F, KEY_G, KEY_S],
	[KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_SLASH, KEY_PERIOD, KEY_DOWN],
	[KEY_J, KEY_L, KEY_I, KEY_SEMICOLON, KEY_APOSTROPHE, KEY_K],
	[KEY_KP_4, KEY_KP_6, KEY_KP_8, KEY_KP_0, KEY_KP_PERIOD, KEY_KP_5],
]
const ACTIONS := ["left", "right", "thrust", "fire", "missile", "power"]


func key_for(p: int, a: int) -> int:
	var ks: Variant = settings.get("keys", [])
	# saved rows from before an action existed are shorter: take the default for the rest
	if ks is Array and ks.size() == MAX_LOCAL and ks[p] is Array and a < ks[p].size():
		return int(ks[p][a])
	return KEYS[p][a]


func key_name(p: int, a: int) -> String:
	var k := key_for(p, a)
	if k >= KEY_KP_MULTIPLY and k <= KEY_KP_9:
		return OS.get_keycode_string(k)   # keypad: name the key, not what numlock makes of it
	return OS.get_keycode_string(DisplayServer.keyboard_get_keycode_from_physical(k)) if DisplayServer.get_name() != "headless" else OS.get_keycode_string(k)


func rebind(p: int, a: int, physical: int) -> void:
	## Bind pilot p's action a to a key; whoever had that key gets p's old key (a swap, never a clash).
	var ks := []
	for i in MAX_LOCAL:
		var row := []
		for j in ACTIONS.size():
			row.append(key_for(i, j))
		ks.append(row)
	var old: int = ks[p][a]
	for i in MAX_LOCAL:
		for j in ACTIONS.size():
			if ks[i][j] == physical:
				ks[i][j] = old
	ks[p][a] = physical
	settings["keys"] = ks
	_save_settings()
	setup_input()


func reset_keys() -> void:
	settings["keys"] = []
	_save_settings()
	setup_input()


func apply_display() -> void:
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if settings["fullscreen"] else DisplayServer.WINDOW_MODE_WINDOWED)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if settings["vsync"] else DisplayServer.VSYNC_DISABLED)
	display_changed.emit()


func set_setting(k: String, v: Variant) -> void:
	settings[k] = v
	_session_only.erase(k)            # chosen in the menu: keep it
	_save_settings()
	if k in ["fullscreen", "vsync", "render_scale"]:
		apply_display()
	elif k.begins_with("vol_"):
		Sound.apply_volumes()
	elif k == "language":
		L10n.apply()


func setup_input() -> void:
	# pause / in-game menu: Esc or Start on any pad (B is a weapon, so not ui_cancel)
	if InputMap.has_action("pause"):
		InputMap.erase_action("pause")
	InputMap.add_action("pause")
	var esc := InputEventKey.new()
	esc.physical_keycode = KEY_ESCAPE
	InputMap.action_add_event("pause", esc)
	_joy_btn("pause", -1, JOY_BUTTON_START)
	for p in MAX_LOCAL:
		for a in ACTIONS.size():
			var act := "p%d_%s" % [p, ACTIONS[a]]
			if InputMap.has_action(act):
				InputMap.erase_action(act)
			InputMap.add_action(act, 0.35)
			var k := InputEventKey.new()
			k.physical_keycode = key_for(p, a) as Key
			InputMap.action_add_event(act, k)
			# the pilot's own controller (pads.gd), alongside the keyboard
			var dev := pads.device[p] if pads else p
			if dev < 0:
				continue
			match ACTIONS[a]:
				"left":
					_joy_axis(act, dev, JOY_AXIS_LEFT_X, -1.0); _joy_btn(act, dev, JOY_BUTTON_DPAD_LEFT)
				"right":
					_joy_axis(act, dev, JOY_AXIS_LEFT_X, 1.0); _joy_btn(act, dev, JOY_BUTTON_DPAD_RIGHT)
				"thrust":
					_joy_btn(act, dev, JOY_BUTTON_A); _joy_axis(act, dev, JOY_AXIS_TRIGGER_RIGHT, 1.0)
				"fire":
					_joy_btn(act, dev, JOY_BUTTON_X); _joy_btn(act, dev, JOY_BUTTON_RIGHT_SHOULDER)
				"missile":
					_joy_btn(act, dev, JOY_BUTTON_B); _joy_btn(act, dev, JOY_BUTTON_LEFT_SHOULDER)
				"power":
					_joy_btn(act, dev, JOY_BUTTON_Y); _joy_btn(act, dev, JOY_BUTTON_DPAD_DOWN)


func _joy_btn(act: String, dev: int, b: int) -> void:
	var e := InputEventJoypadButton.new()
	e.device = dev; e.button_index = b
	InputMap.action_add_event(act, e)


func _joy_axis(act: String, dev: int, axis: int, v: float) -> void:
	var e := InputEventJoypadMotion.new()
	e.device = dev; e.axis = axis; e.axis_value = v
	InputMap.action_add_event(act, e)


func read_input_bits(local_index: int) -> int:
	var bits := 0
	for a in ACTIONS.size():
		if Input.is_action_pressed("p%d_%s" % [local_index, ACTIONS[a]]):
			bits |= 1 << a
	return Access.filter_input(local_index, bits)   # tap to thrust (access.gd)


# ---------------------------------------------------------------- persistence

func _save_settings() -> void:
	var cfg := ConfigFile.new()
	for k in settings:
		cfg.set_value("settings", k, _session_only.get(k, settings[k]))
	cfg.save("user://settings.cfg")


func save() -> void:
	_save_settings()


func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") != OK:
		return
	for k in settings:
		settings[k] = cfg.get_value("settings", k, settings[k])
	if str(settings["maps_url"]) == OLD_MAPS_URL:
		settings["maps_url"] = COMMUNITY_URL
	var forced := style_id_index(str(settings["style_pick"]))
	if forced >= 0:
		style_index = forced


func _parse_cmdline() -> void:
	# e.g. godot --path . -- --style=2 --map=crossroads --players=4
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=")
		if kv.size() != 2: continue
		match kv[0]:
			"style":   # --style=level | --style=<id> | --style=<index, 0-based>
				var pick := kv[1]
				if pick.is_valid_int():
					pick = styles[clampi(int(pick), 0, styles.size() - 1)]["id"]
				if pick == "level" or style_id_index(pick) >= 0:
					settings["style_pick"] = pick
					if pick != "level":
						style_index = style_id_index(pick)
			"map": settings["map_id"] = kv[1]
			"players": settings["local_players"] = clampi(int(kv[1]), 1, MAX_LOCAL)
			"quality": settings["quality"] = kv[1]
			"port": settings["port"] = clampi(int(kv[1]), 1024, 65535)
			"score_limit": settings["score_limit"] = maxi(0, int(kv[1]))   # 0: free play, no winner
			"hulls": settings["hulls"] = Array(kv[1].split(","))   # --hulls=dart,tank (validated by hull_for)
			"bots", "bot_level":            # session only (not saved), unlike the flags above
				_session_only[kv[0]] = _session_only.get(kv[0], settings[kv[0]])
				settings[kv[0]] = clampi(int(kv[1]), 0, MAX_BOTS) if kv[0] == "bots" else kv[1]


func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))
