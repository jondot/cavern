class_name Missions
extends Node
## Single player and 2-pilot co-op: a guided tutorial ("Flight School") and missions stored as DATA
## (missions/index.json + one cavern-mission/1 file each; user://missions/*.json are picked up too).
## Lives at Game/Mission in local matches only (online play is untouched). It sets up Game/Modes
## (dogfight / race / cargo), adds robot pilots, watches real ship / turret / crate / pod state on
## the host, ends the match with game._set_state("over", ...) and saves stars in Records.
##
## Prior art (what the design takes from):
##  - Thrust (1986): every level is one clear job (lift the pod, mind the reactor), fuel is a
##    resource you top up mid-level. Missions here are one verb each: destroy, deliver, race,
##    collect, beat, survive. https://en.wikipedia.org/wiki/Thrust_(video_game)
##  - Gravitar (1982) / Solar Jetman (1990): pick a planet, clear its bunkers or collect its parts,
##    move on; progress opens the next world -> missions unlock in order.
##    https://en.wikipedia.org/wiki/Gravitar  https://en.wikipedia.org/wiki/Solar_Jetman
##  - Sub-Terrania, V-Wing: rescue / collect / shoot-the-turrets levels with a time and damage
##    score -> the star conditions are time, hull damage taken or crashes.
##  - Gravity Crash (2009): planets with simple objectives (gems, structures, rescue); reviews
##    faulted the sameness, so each mission here uses a different objective or map idea.
##    https://en.wikipedia.org/wiki/Gravity_Crash
##  - Gravity Force 2 / Luftrausers: small challenge lists next to versus play, reusing the arena.
##  - Super Grav: a campaign playable solo or split-screen co-op with 1-3 stars per mission.
##    https://store.steampowered.com/app/509820
##  - Tutorial design: one mechanic per step, then combine; show, don't tell (Super Mario Bros. 1-1);
##    detect the skill from real play instead of "press OK"; let people skip.
##    https://bugnet.io/blog/how-to-design-a-tutorial-that-doesnt-bore-players
##    https://www.wayline.io/blog/teach-game-mechanics-through-design
##
## Mission format cavern-mission/1 (validate() is the gate; files may be downloaded):
##   {format, id, name, map (a registered map id), order?, brief?,
##    objective: {type: tutorial|turrets|cargo|race|crates|bots|survive, count?, time?, laps?},
##    bots?: {count, level: easy|normal|hard}, lives? (0 = unlimited), time_limit? (s, 0 = none),
##    stars?: [{time: s} | {damage: hull points} | {deaths: n}] (up to 2: star 1 is finishing),
##    map_patch?: {turrets?: [...], crates?: [...]}   replaces those map arrays (App.validate_map checks)}

const FORMAT := "cavern-mission/1"
const DIR := "res://missions"
const USER_DIR := "user://missions"
const MAX_BYTES := 65536
const TYPES := ["tutorial", "turrets", "cargo", "race", "crates", "bots", "survive"]
const STAR_LIMITS := {"time": 3600.0, "damage": 10000.0, "deaths": 99.0}
const ModesScript := preload("res://scripts/modes.gd")
const BotScript := preload("res://scripts/bot.gd")
const STEPS := ["turn", "thrust", "hover", "land", "refuel", "shoot", "missile", "crate", "power"]

var game: Node
var m: Dictionary
var kind := ""
var state := "ready"            # ready (countdown) | run | won | lost
var done := 0                   # objective progress (turrets down, pods, kills, seconds...)
var goal := 1
var damage := 0.0               # hull points the human pilots lost this run
var run_time := 0.0
var stars := 0
var star_ok: Array = []         # per extra star condition: met?
var best := {}
var improved := false
var tut := {}                   # tutorial: ship name -> step record (see _begin_step)
var _hp := {}
var _turret_was := {}
var _turrets_down := {}         # turret idx -> state_t it went down (each counts once)
var _crate_was := {}
var _crates_taken := {}
var _last_state := ""


# ------------------------------------------------------------------ data (static)

static func all() -> Array:
	## every valid mission whose map is installed and fits the objective, in play order
	var files := []
	var idx = JSON.parse_string(FileAccess.get_file_as_string(DIR + "/index.json"))
	if idx is Dictionary and idx.get("missions") is Array:
		for f in idx["missions"]:
			files.append(DIR + "/" + str(f).get_file())
	if DirAccess.dir_exists_absolute(USER_DIR):
		for f in DirAccess.get_files_at(USER_DIR):
			if f.ends_with(".json"):
				files.append(USER_DIR + "/" + f)
	var out := []
	var seen := {}
	for path in files:
		var text := FileAccess.get_file_as_string(path)
		if text == "" or text.length() > MAX_BYTES:
			continue
		var d = JSON.parse_string(text)
		if not validate(d) or seen.has(d["id"]) or map_for(d).is_empty():
			continue
		seen[d["id"]] = true
		out.append(d)
	out.sort_custom(func(a, b): return _order(a) < _order(b) or (_order(a) == _order(b) and str(a["id"]) < str(b["id"])))
	return out


static func _order(d: Dictionary) -> float:
	return float(d.get("order", 0))


static func find(id: String) -> Dictionary:
	for d in all():
		if d["id"] == id:
			return d
	return {}


static func next_of(id: String) -> Dictionary:
	## the mission after `id` (empty at the end of the list)
	var list := all()
	for i in list.size() - 1:
		if list[i]["id"] == id:
			return list[i + 1]
	return {}


static func unlocked(list: Array, i: int) -> bool:
	## the tutorial is always open; a mission opens when the one before it has a star
	if list[i]["objective"]["type"] == "tutorial":
		return true
	for j in range(i - 1, -1, -1):
		if list[j]["objective"]["type"] != "tutorial":
			return Records.mission_best(str(list[j]["id"]))["stars"] >= 1
	return true


static func pilots() -> int:
	return clampi(int(App.settings.get("mission_pilots", 1)), 1, 2)


static func map_for(d: Dictionary) -> Dictionary:
	## the mission's map with its patch applied, or {} if the map is missing / unfit for the objective
	var known := false
	for mm in App.maps:
		known = known or mm["id"] == d["map"]
	if not known:
		return {}
	var md = JSON.parse_string(App.map_text(str(d["map"])))
	if not (md is Dictionary):
		return {}
	for k in d.get("map_patch", {}):
		md[k] = d["map_patch"][k].duplicate(true)
	if not App.validate_map(md):
		return {}
	var o: Dictionary = d["objective"]
	var n := int(o.get("count", 1))
	match str(o["type"]):
		"race": return md if ModesScript.map_supports(md, "race") else {}
		"cargo": return md if ModesScript.map_supports(md, "cargo") else {}
		"turrets": return md if md.get("turrets", []).size() >= n else {}
		"crates": return md if md.get("crates", []).size() >= n else {}
		"tutorial": return md if md.get("turrets", []).size() >= 1 and md.get("crates", []).size() >= 1 else {}
	return md


static func validate(d: Variant) -> bool:
	if not (d is Dictionary) or d.get("format") != FORMAT:
		return false
	for k in ["id", "name", "map"]:
		if not (d.get(k) is String) or d[k] == "" or d[k].length() > 64:
			return false
	if d["id"] != d["id"].validate_filename():
		return false
	if d.has("brief") and not (d["brief"] is String and d["brief"].length() <= 300):
		return false
	if d.has("order") and not _num(d["order"], 0, 9999):
		return false
	var o = d.get("objective")
	if not (o is Dictionary) or not (str(o.get("type", "")) in TYPES):
		return false
	if o.has("count") and not _num(o["count"], 1, 99): return false
	if o.has("time") and not _num(o["time"], 1, 3600): return false
	if o.has("laps") and not _num(o["laps"], 1, 9): return false
	if o["type"] == "survive" and not o.has("time"): return false
	if d.has("bots"):
		var b = d["bots"]
		if not (b is Dictionary) or not _num(b.get("count", 0), 0, App.MAX_BOTS): return false
		if b.has("level") and not (str(b["level"]) in BotScript.LEVEL_IDS): return false
	if d.has("lives") and not _num(d["lives"], 0, 99): return false
	if d.has("time_limit") and not _num(d["time_limit"], 0, 3600): return false
	if d.has("stars"):
		if not (d["stars"] is Array) or d["stars"].size() > 2: return false
		for s in d["stars"]:
			if not (s is Dictionary) or s.size() != 1: return false
			var k := str(s.keys()[0])
			if not STAR_LIMITS.has(k) or not _num(s[k], 0, STAR_LIMITS[k]): return false
	if d.has("map_patch"):   # shapes are checked by App.validate_map on the patched map (map_for)
		var p = d["map_patch"]
		if not (p is Dictionary): return false
		for k in p:
			if not (k in ["turrets", "crates"]) or not (p[k] is Array): return false
	return true


static func _num(v: Variant, lo: float, hi: float) -> bool:
	return (v is int or v is float) and is_finite(float(v)) and float(v) >= lo and float(v) <= hi


# ------------------------------------------------------------------ controller (Game/Mission)

func setup(d: Dictionary) -> void:
	## game._ready, before the map loads: pick the mode the objective runs in
	m = d
	kind = str(d["objective"]["type"])
	var o: Dictionary = d["objective"]
	var c := {"mode": "dogfight"}
	match kind:
		"race": c = {"mode": "race", "laps": int(o.get("laps", 1))}
		"cargo": c["mode"] = "cargo"
	game.modes.cfg = ModesScript.sanitize(c)
	goal = maxi(1, int(o.get("count", 1)))
	match kind:
		"tutorial": goal = STEPS.size()
		"race": goal = 1
		"survive": goal = int(o["time"])
		"bots": goal = int(o.get("count", 3))


func map_text() -> String:
	return JSON.stringify(map_for(m))


func start() -> void:
	## game._ready, after the pilots spawned: free play (we end the match), robots hunt humans only
	game.score_limit = 0
	if kind == "turrets" and not m["objective"].has("count"):
		goal = game.level.hazards.turrets.size()
	if kind == "crates" and not m["objective"].has("count"):
		goal = game.level.crates.size()
	var b: Dictionary = m.get("bots", {})
	for i in int(b.get("count", 0)):
		var brain: RefCounted = game.add_bot(BotScript.level_name(b.get("level", "normal")))
		brain.is_enemy = func(s: Node) -> bool: return is_human(s)
	game._rematch_btn.text = "↺  TRY AGAIN"
	if kind == "tutorial":   # skippable: one step at a time from the pause menu
		var pv: VBoxContainer = game.pause_ui.get_child(0)
		var skip := Ui.button("»  SKIP THIS STEP", skip_step)
		pv.add_child(skip)
		pv.move_child(skip, 2)


func is_human(s: Node) -> bool:
	return not game.bots.has(String(s.name))


func humans() -> Array:
	return game.all_ships().filter(is_human)


func allow_damage(ship: Node, from_slot: int) -> bool:
	## modes.allow_damage: co-op pilots can't hurt each other (humans hold the first slots)
	return not (from_slot < game.local_count and ship.slot < game.local_count)


func _physics_process(delta: float) -> void:
	if not game or not game.level:
		return
	var st: String = game.match_state
	if st != _last_state:
		_last_state = st
		if st == "countdown":       # first round or TRY AGAIN
			_reset()
	if state == "ready" and st == "play":
		state = "run"
	if state != "run":
		return
	if st == "over":                # a race ends itself when every pilot is through
		_track(delta)
		_finish(_progress() >= goal)
		return
	if st != "play":
		return
	_track(delta)
	if kind == "tutorial":
		_tutorial(delta)
	done = _progress()
	if done >= goal:
		_finish(true)
	elif _lost():
		_finish(false)


func _reset() -> void:
	state = "ready"
	done = 0
	damage = 0.0
	run_time = 0.0
	improved = false
	tut.clear()
	_hp.clear()
	_turret_was.clear()
	_turrets_down.clear()
	_crate_was.clear()
	_crates_taken.clear()


func _track(_delta: float) -> void:
	for s in humans():
		var prev: float = _hp.get(s.name, s.health)
		if s.health < prev:
			damage += prev - maxf(0.0, s.health)
		_hp[s.name] = s.health
	for t in game.level.hazards.turrets:
		if _turret_was.get(t["idx"], true) and not t["alive"]:
			_turrets_down[t["idx"]] = game.state_t
		_turret_was[t["idx"]] = t["alive"]
	for c in game.level.crates:
		if _crate_was.get(c["idx"], true) and not c["present"]:
			_crates_taken[c["idx"]] = true
		_crate_was[c["idx"]] = c["present"]


func deaths() -> int:
	var n := 0
	for s in humans():
		n += int(s.deaths)
	return n


func _progress() -> int:
	var n := 0
	match kind:
		"turrets": n = _turrets_down.size()
		"crates": n = _crates_taken.size()
		"cargo":
			for s in humans():
				n += int(game.modes.cargo.get(s.name, 0))
		"race":
			for s in humans():
				if float(game.modes.race_of(s.name)["finish"]) >= 0.0:
					n = 1
		"bots":
			for s in humans():
				n += int(s.kills)
		"survive": n = int(game.state_t)
		"tutorial":
			n = STEPS.size()
			for s in humans():
				n = mini(n, int(tut.get(s.name, {}).get("step", 0)))
	return n


func _lost() -> bool:
	var lives := int(m.get("lives", 0))
	var limit := float(m.get("time_limit", 0))
	return (lives > 0 and deaths() >= lives) or (limit > 0.0 and game.state_t > limit)


func _finish(won: bool) -> void:
	state = "won" if won else "lost"
	run_time = game.state_t
	star_ok.clear()
	stars = 0
	if won:
		stars = 1
		for s in m.get("stars", []):
			var k := str(s.keys()[0])
			var v := float(s[k])
			var ok: bool = (k == "time" and run_time <= v) or (k == "damage" and damage <= v) or (k == "deaths" and deaths() <= int(v))
			star_ok.append(ok)
			stars += 1 if ok else 0
	improved = Records.submit_mission(str(m["id"]), stars, run_time) and won
	best = Records.mission_best(str(m["id"]))
	game._set_state("over", "MISSION COMPLETE!" if won else "MISSION FAILED")  # i18n: L10n.shown()


# ------------------------------------------------------------------ tutorial

func _tutorial(delta: float) -> void:
	for s in humans():
		if not tut.has(s.name):
			tut[s.name] = {"step": 0, "flash": 0}
			_begin_step(s, tut[s.name])
		var r: Dictionary = tut[s.name]
		if r["step"] >= STEPS.size() or not s.alive:
			continue
		if _step_done(s, r, delta):
			_advance(s, r)


func _begin_step(s: Node, r: Dictionary) -> void:
	r["t0"] = game.state_t
	r["y0"] = s.position.y
	r["rot"] = s.rotation
	r["left"] = 0.0
	r["right"] = 0.0
	r["hover"] = 0.0
	match STEPS[mini(r["step"], STEPS.size() - 1)]:
		"refuel":
			s.fuel = minf(s.fuel, 30.0)       # something to fill up
		"missile":
			if s.missiles == 0:
				s.missiles = 1
		"crate":
			s.power = ""                      # hands free for the box
			s.power_uses = 0
	r["missiles"] = s.missiles


func _step_done(s: Node, r: Dictionary, delta: float) -> bool:
	match STEPS[r["step"]]:
		"turn":    # both ways, about 45 degrees each
			var d := wrapf(s.rotation - float(r["rot"]), -PI, PI)
			r["rot"] = s.rotation
			r["right" if d > 0.0 else "left"] += absf(d)
			return r["left"] > 0.8 and r["right"] > 0.8
		"thrust":  # climb 140 px above the lowest point since the step began
			r["y0"] = maxf(r["y0"], s.position.y)
			return r["y0"] - s.position.y > 140.0
		"hover":   # 1.5 s floating slowly in the air
			if not s.landed and s.get_contact_count() == 0 and s.linear_velocity.length() < 60.0:
				r["hover"] += delta
			return r["hover"] >= 1.5
		"land": return s.landed
		"refuel": return s.fuel >= 99.0
		"shoot":   # a target turret went down since this step began
			for t in _turrets_down.values():
				if t >= r["t0"]:
					return true
			return false
		"missile": return s.missiles < r["missiles"]
		"crate": return s.power != "" or s.shield_t > 0.0 or s.chute
		"power": return s.shield_t > 0.0 or s.chute or s.power == ""
	return false


func _advance(s: Node, r: Dictionary) -> void:
	r["step"] += 1
	r["flash"] = Time.get_ticks_msec() + 1300
	Sound.play("dock" if r["step"] < STEPS.size() else "go")
	if r["step"] < STEPS.size():
		_begin_step(s, r)


func skip_step() -> void:
	## pause menu "SKIP THIS STEP": every pilot moves on
	for s in humans():
		var r: Dictionary = tut.get(s.name, {})
		if r.has("step") and r["step"] < STEPS.size():
			_advance(s, r)
	game.set_paused(false)


func step_of(ship_name: String) -> int:
	return int(tut.get(ship_name, {}).get("step", 0))


func _prompt(ship: Node) -> Array:
	## [big line, small line] for this pilot's tutorial step, with their real keys and buttons
	var li: int = ship.local_index
	var k := func(a: String) -> String: return App.key_name(li, App.ACTIONS.find(a))
	var step := step_of(ship.name)
	match STEPS[step] if step < STEPS.size() else "done":
		"turn": return [tr("Turn your ship around"), tr("Press %s and %s   ·   gamepad: stick left / right") % [k.call("left"), k.call("right")]]
		"thrust": return [tr("Fly up high!"), tr("Hold %s to thrust   ·   gamepad: A") % k.call("thrust")]
		"hover": return [tr("Now float in one spot"), tr("Tap %s gently so you don't go up or down") % k.call("thrust")]
		"land": return [tr("Land on your pad"), tr("Come down slowly with the nose up")]
		"refuel": return [tr("Fill up your fuel"), tr("Sit still on the pad until FUEL is full")]
		"shoot": return [tr("Shoot the target!"), tr("Press %s to fire at the turret   ·   gamepad: X") % k.call("fire")]
		"missile": return [tr("Fire a homing missile!"), tr("Press %s   ·   gamepad: B") % k.call("missile")]
		"crate": return [tr("Grab the crate!"), tr("Fly into the shield box near your pad")]
		"power": return [tr("Use your power-up!"), tr("Press %s to switch the shield on   ·   gamepad: Y") % k.call("power")]
	return [tr("You can fly!"), tr("Wait for your friend to finish") if _progress() < goal else tr("Well done, pilot!")]


# ------------------------------------------------------------------ HUD + results

func objective_text() -> String:
	match kind:
		"turrets": return tr("TURRETS DOWN  %d / %d") % [done, goal]
		"crates": return tr("BOXES FOUND  %d / %d") % [done, goal]
		"cargo": return tr("PODS HOME  %d / %d") % [done, goal]
		"race": return tr("FLY THROUGH THE RINGS")
		"bots": return tr("ROBOTS BEATEN  %d / %d") % [done, goal]
		"survive": return tr("STAY ALIVE  %d s") % maxi(0, goal - done)
	return tr("LESSONS DONE  %d / %d") % [mini(done, goal), goal]


func draw_hud(hud: Control, ship: Node) -> void:
	## hud.gd, for each pilot's cell: the objective panel at the top, tutorial prompts at the bottom
	if not is_human(ship):
		return
	var hc := App.col("hud", Color.WHITE)
	var bg := App.col("hud_bg", Color(0, 0, 0, 0.5))
	var acc := App.col("ui.accent", Color(1, 0.8, 0.2))
	var f := Ui.font(650)
	var w := 300.0
	var x := hud.size.x / 2.0 - w / 2.0
	var lines := [tr(str(m["name"])).to_upper(), objective_text()]
	var t: float = run_time if state in ["won", "lost"] else (game.state_t if game.match_state == "play" else 0.0)
	var info := tr("TIME %s") % Records.time_text(t)
	if float(m.get("time_limit", 0)) > 0.0:
		info += " / %s" % Records.time_text(float(m["time_limit"]))
	if int(m.get("lives", 0)) > 0:
		info += tr("    LIVES %d") % maxi(0, int(m["lives"]) - deaths())
	lines.append(info)
	hud.draw_rect(Rect2(x, 8, w, 62), bg)
	hud.draw_rect(Rect2(x, 8, w, 4), acc)
	hud.draw_string(f, Vector2(x, 30), lines[0], HORIZONTAL_ALIGNMENT_CENTER, w, 15, acc)
	hud.draw_string(f, Vector2(x, 48), lines[1], HORIZONTAL_ALIGNMENT_CENTER, w, 14, hc)
	hud.draw_string(f, Vector2(x, 64), lines[2], HORIZONTAL_ALIGNMENT_CENTER, w, 11, hc * Color(1, 1, 1, 0.8))
	if kind != "tutorial" or state in ["won", "lost"]:
		return
	# the lesson: big friendly text in the lower part of the cell
	var p := _prompt(ship)
	var big := clampf(hud.size.y / 16.0, 22.0, 46.0)
	var small := big * 0.5
	var bw := minf(hud.size.x - 32.0, maxf(f.get_string_size(p[0], HORIZONTAL_ALIGNMENT_LEFT, -1, int(big)).x,
		f.get_string_size(p[1], HORIZONTAL_ALIGNMENT_LEFT, -1, int(small)).x) + 60.0)
	var bh := big + small + 44.0
	var mm := clampf(minf(hud.size.x, hud.size.y) * 0.13, 48.0, 84.0) * 2.0 + 16.0   # minimap.gd's radar
	var by := minf(hud.size.y * 0.62, hud.size.y - mm - bh - 12.0)
	var bx := hud.size.x / 2.0 - bw / 2.0
	hud.draw_rect(Rect2(bx, by, bw, bh), bg)
	hud.draw_rect(Rect2(bx, by, 6, bh), acc)
	var step := step_of(ship.name)
	hud.draw_string(f, Vector2(bx, by + 18), tr("STEP %d OF %d") % [mini(step + 1, STEPS.size()), STEPS.size()] if step < STEPS.size() else tr("ALL DONE"),
		HORIZONTAL_ALIGNMENT_CENTER, bw, 11, acc)
	hud.draw_string(f, Vector2(bx, by + 18 + big), p[0], HORIZONTAL_ALIGNMENT_CENTER, bw, int(big), hc)
	hud.draw_string(Ui.font(), Vector2(bx, by + 28 + big + small), p[1], HORIZONTAL_ALIGNMENT_CENTER, bw, int(small), hc)
	if Time.get_ticks_msec() < int(tut.get(ship.name, {}).get("flash", 0)):
		hud._center_at(tr("Great!"), int(big * 1.3), acc, hud.size.y * 0.3)


func results_extra(list: VBoxContainer) -> void:
	## game._fill_results: stars, which goals were met, best run, and the way to the next mission
	var acc := App.col("ui.accent", Color.WHITE)
	if state == "won":
		var sl := Ui.label("★".repeat(stars) + "☆".repeat(3 - stars), 44)
		sl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		sl.add_theme_color_override("font_color", acc)
		list.add_child(sl)
		list.add_child(Ui.label("✓  " + tr("Finish the mission"), 16))
		var conds: Array = m.get("stars", [])
		for i in conds.size():
			list.add_child(Ui.label(("✓  " if star_ok[i] else "✗  ") + star_text(conds[i]), 16, 1.0 if star_ok[i] else 0.6))
		list.add_child(Ui.label(tr("Time %s   ·   best %s") % [Records.time_text(run_time), Records.time_text(float(best.get("time", -1.0)))], 13, 0.75))
		if improved:
			var nl := Ui.label("★ NEW BEST!", 18)
			nl.add_theme_color_override("font_color", acc)
			list.add_child(nl)
		var nxt := next_of(str(m["id"]))
		if not nxt.is_empty():
			list.add_child(Ui.button(tr("▶  NEXT MISSION: %s") % tr(str(nxt["name"])).to_upper(), func(): _play(nxt)))
	elif state == "lost":
		list.add_child(Ui.label("So close! Have another go.", 18))


static func star_text(c: Dictionary) -> String:
	var k := str(c.keys()[0])
	match k:
		"time": return App.tr("Finish in %s") % Records.time_text(float(c[k])).trim_suffix(".00")
		"damage": return App.tr("Lose less than %d hull") % int(c[k]) if int(c[k]) > 0 else App.tr("Don't get hit at all")
		"deaths": return App.tr("Don't crash at all") if int(c[k]) == 0 else App.tr_n("Crash no more than %d time", "Crash no more than %d times", int(c[k])) % int(c[k])
	return k


func _play(d: Dictionary) -> void:
	App.mission = d
	get_tree().paused = false
	game.get_parent().start_game.call_deferred("local")
