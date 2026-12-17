extends Node
## Game modes and match rules. One node per match at /root/Main/Game/Modes (same path on every peer,
## so its RPCs line up). The host (or the single machine in local play) decides everything here;
## clients mirror it: the config with _net_config, race progress with _net_race, pod deliveries with
## _net_cargo and the pod itself with _net_pod. Late joiners get all of it from sync_peer() (_rq_join).
##
## Modes
##   dogfight  kills to win (game.score_limit), the classic mode and the default
##   teams     slot % 2 picks the team (two style colours `teams.0/1`); team score = members' kills of
##             enemies; first team to score_limit wins; friendly fire is a rule (off by default)
##   race      ordered checkpoints from the map (`checkpoints`), shown as 3D rings; per lap 1, 2 .. n-1
##             and then ring 0 (the start/finish line) again. Lap times, finish order, best lap and
##             best race per map saved in records.cfg (Records). Guns are off unless the rule allows them
##   cargo     a heavy RigidBody2D pod (map `pod`); a ship that comes close and slow picks it up on a
##             PinJoint2D rod (it swings and weighs the ship down); a hit or a death drops it; set it
##             down on your home pad to score; first to score_limit deliveries wins
## Rules (any mode): gravity / air drag multipliers on the physics space, cannon, missiles and crates
## on/off. Settings keys: game_mode, race_laps, rule_gravity, rule_drag, rule_cannon, rule_missiles,
## rule_crates, friendly_fire, race_guns. `--mode=race --laps=1` on the command line override (unsaved).
##
## Bot hook: goal_for(ship) -> Vector2, where a ship should fly next (see the function).
##
## Prior art (what we took):
##  - Thrust (1986) and its remakes, e.g. https://random-precision-software.itch.io/thrust and the
##    Thrust II thread https://www.love2d.org/forums/viewtopic.php?p=239411 : the pod hangs on a
##    rigid rod, the pair swings around its common centre of mass, and the pod's mass changes how
##    the ship flies. We use the engine's PinJoint2D (pinned at the ship's centre = a rigid rod)
##    instead of hand-written rod physics, and Joint2D.disable_collision so ship and pod never jam.
##  - Godot forum rope threads (https://forum.godotengine.org/t/how-to-use-joint2d-to-create-a-rope/21993,
##    https://forum.godotengine.org/t/pinjoint2d-why-do-the-joints-stretch-bug-or-am-i-doing-it-wrong/66233,
##    https://github.com/aidanoflann/godot_rope): chains of PinJoint2D segments stretch and jitter
##    under load, so one rod joint is the stable choice; the pod's mass is kept light enough to lift
##    on heavy-gravity maps.
##  - Super Grav (https://store.steampowered.com/app/509820, https://www.mobygames.com/game/super-grav):
##    a 1-4 player cave flyer with race and cargo-carrying modes next to dogfights; races through
##    ordered gates with lap times, cargo returned to your own base.
##  - Gravity Force 2 / Turbo Raketti race modes: ordered checkpoints, the next one highlighted and
##    an on-screen arrow pointing to it; finish order on the results.
##  - Records use Godot's ConfigFile (INI) rather than a hand-rolled format.

const MODES := ["dogfight", "teams", "race", "cargo"]
const GRAVITY_MULT := [0.5, 1.0, 1.5]       # rule_gravity: low / normal / high
const DRAG_MULT := [0.3, 1.0, 4.0]          # rule_drag: thin / normal / thick air
const RACE_GRACE := 20.0                    # s the others get after the winner crosses the line
const TEAM_NAMES := ["RED", "BLUE"]  # i18n
const TEAM_FALLBACK := [Color("#e8433a"), Color("#2f8fe8")]
const POD_R := 18.0                         # pod radius, px (matches tools/gen_maps.py POD_R)
const POD_LAYER := 8                        # physics layer value (terrain 1, ships 2, projectiles 4)
const GRAB_DIST := 72.0                     # px between ship and pod centres to pick it up
const GRAB_SPEED := 150.0                   # px/s relative speed allowed when picking it up
const DROP_HIT := 5.0                       # damage from another pilot that knocks the pod loose
const HIGHLIGHT_LAYER := 11                 # render layers 11..14: "next ring" seen by one cell only
const BIT_FIRE := 8
const BIT_MISSILE := 16

var game: Node
var cfg := default_cfg()
var base_gravity := 150.0
var base_damp := 0.1
var checkpoints: Array = []      # [{pos: Vector2, radius: float}]
var pod_spawn := Vector2.INF     # pod centre at rest
var race := {}                   # ship name -> {next, lap, lap_start, laps: Array[float], finish}
var cargo := {}                  # ship name -> deliveries
var pod: RigidBody2D
var carrier := ""                # ship name holding the pod, "" = free
var record := {}                 # Records.race_best() for this map and lap count
var news: Array = []             # "New record!" lines from the last finish

var _first_finish := -1.0
var _joint: PinJoint2D
var _grab_cd := {}               # ship name -> s before it may pick the pod up again
var _pod_net := {}               # client: last pod state from the host
var _pod_tick := 0
var _flash := {}                 # ship name -> [text, until msec]: big per-pilot callouts
var _rings_root: Node3D
var _rings: Array = []
var _highlights: Array = []      # one ring per local pilot, on its own render layer
var _pod_vis: Node3D
var _tether: MeshInstance3D
var _mats := {}


static func default_cfg() -> Dictionary:
	return {"mode": "dogfight", "laps": 3, "ff": false, "guns": false, "gravity": 1, "drag": 1,
		"cannon": true, "missiles": true, "crates": true}


static func sanitize(c: Variant) -> Dictionary:
	## configs come from settings, the command line or the host: coerce every field
	var d := default_cfg()
	if not (c is Dictionary):
		return d
	if str(c.get("mode", "")) in MODES: d["mode"] = str(c["mode"])
	d["laps"] = clampi(int(c.get("laps", 3)), 1, 9)
	d["gravity"] = clampi(int(c.get("gravity", 1)), 0, 2)
	d["drag"] = clampi(int(c.get("drag", 1)), 0, 2)
	for k in ["ff", "guns", "cannon", "missiles", "crates"]:
		d[k] = bool(c.get(k, d[k]))
	return d


static func cfg_from_settings() -> Dictionary:
	var s: Dictionary = App.settings
	var c := {"mode": s.get("game_mode", "dogfight"), "laps": s.get("race_laps", 3),
		"ff": s.get("friendly_fire", false), "guns": s.get("race_guns", false),
		"gravity": s.get("rule_gravity", 1), "drag": s.get("rule_drag", 1),
		"cannon": s.get("rule_cannon", true), "missiles": s.get("rule_missiles", true), "crates": s.get("rule_crates", true)}
	for a in OS.get_cmdline_user_args():   # --mode=race --laps=1: tests and screenshots, not saved
		var kv := a.trim_prefix("--").split("=")
		if kv.size() == 2 and kv[0] == "mode": c["mode"] = kv[1]
		if kv.size() == 2 and kv[0] == "laps": c["laps"] = int(kv[1])
	return sanitize(c)


static func map_supports(d: Dictionary, mode: String) -> bool:
	## a map can list its modes; race needs 3+ checkpoints and cargo a pod spot either way
	if d.is_empty():
		return false
	if d.has("modes") and not (mode in d["modes"]):
		return false
	match mode:
		"race": return d.get("checkpoints", []).size() >= 3
		"cargo": return d.has("pod")
	return true


func _ready() -> void:
	if App.mode != "client":
		cfg = cfg_from_settings()
	App.style_changed.connect(_restyle)


func _exit_tree() -> void:
	_team_colors(false)


func is_host() -> bool:
	return multiplayer.multiplayer_peer != null and multiplayer.is_server()


# ------------------------------------------------------------------ setup / mirroring

func on_map(d: Dictionary) -> void:
	## game._load_map_text: the level is built; read the mode data and apply the config
	base_gravity = float(d.get("physics", {}).get("gravity", 150.0))
	base_damp = float(d.get("physics", {}).get("linear_damp", 0.1))
	checkpoints.clear()
	for c in d.get("checkpoints", []):
		checkpoints.append({"pos": Vector2(c["pos"][0], c["pos"][1]), "radius": float(c.get("radius", 90.0))})
	pod_spawn = Vector2(d["pod"]["pos"][0], d["pod"]["pos"][1] - POD_R) if d.has("pod") else Vector2.INF
	_apply()


func configure(c: Dictionary) -> void:
	## host: switch mode / rules (tests call this, then game.rematch())
	cfg = sanitize(c)
	_apply()
	if multiplayer.multiplayer_peer is ENetMultiplayerPeer:
		_net_config.rpc(cfg)


func sync_peer(id: int) -> void:
	## host: a late joiner gets the config and everything that happened so far
	_net_config.rpc_id(id, cfg)
	for n in race:
		var r: Dictionary = race[n]
		_net_race.rpc_id(id, n, r["next"], r["lap"], r["lap_start"], r["laps"], r["finish"])
	for n in cargo:
		_net_cargo.rpc_id(id, n, cargo[n])
	_net_pod_event.rpc_id(id, "carrier", carrier)


@rpc("authority", "call_remote", "reliable")
func _net_config(c: Dictionary) -> void:
	cfg = sanitize(c)
	if game.level:
		_apply()


func _apply() -> void:
	if not game.level:
		return
	if is_host() and not map_supports(game.level.data, cfg["mode"]):
		cfg["mode"] = "dogfight"           # e.g. a downloaded map without checkpoints
	var space: RID = game.world.get_world_2d().space
	game.gravity = base_gravity * GRAVITY_MULT[cfg["gravity"]]
	PhysicsServer2D.area_set_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY, game.gravity)
	PhysicsServer2D.area_set_param(space, PhysicsServer2D.AREA_PARAM_LINEAR_DAMP, base_damp * DRAG_MULT[cfg["drag"]])
	_team_colors(cfg["mode"] == "teams")
	_reset_scores()
	record = Records.race_best(str(game.level.data.get("id", "")), cfg["laps"])
	_build_rings()
	_build_pod()
	_hide_crates()


func _reset_scores() -> void:
	race.clear()
	cargo.clear()
	news.clear()
	_flash.clear()
	_first_finish = -1.0


func on_rematch() -> void:
	## host: game.rematch() reset ships and crates; start the mode over too
	_reset_scores()
	if pod:
		_respawn_pod()
	_hide_crates()
	_net_reset.rpc()


@rpc("authority", "call_remote", "reliable")
func _net_reset() -> void:
	_reset_scores()


func _hide_crates() -> void:
	if cfg["crates"] or not game.level:
		return
	for c in game.level.crates:
		if c["present"]:
			game.level.set_crate(c["idx"], false)
			if is_host():
				game._net_crate.rpc(c["idx"], false)


func _team_colors(on: bool) -> void:
	if App.team_colors == on:
		return
	App.team_colors = on                  # App.ship_color() now answers with team colours
	Look.refresh()
	if game and game.ships_root:
		for s in game.all_ships():
			s._style_visual()


# ------------------------------------------------------------------ rules & hooks (called by game.gd / ship.gd)

func rule(k: String) -> bool:
	return bool(cfg.get(k, true))


func team(slot: int) -> int:
	return slot % 2


func same_team(a: int, b: int) -> bool:
	return cfg["mode"] == "teams" and a >= 0 and b >= 0 and team(a) == team(b)


func team_score(t: int) -> int:
	var n := 0
	for s in game.all_ships():
		if team(s.slot) == t:
			n += s.kills
	return n


func kills_win() -> bool:
	## dogfight ends at score_limit kills; the other modes count something else
	return cfg["mode"] == "dogfight"


func filter_bits(_ship: Node, bits: int) -> int:
	## host: strip the weapons the rules switched off (races are gun-free unless allowed)
	var guns: bool = cfg["mode"] != "race" or cfg["guns"]
	if not (guns and cfg["cannon"]):
		bits &= ~BIT_FIRE
	if not (guns and cfg["missiles"]):
		bits &= ~BIT_MISSILE
	return bits


func allow_damage(ship: Node, amount: float, from_slot: int) -> bool:
	## ship.damage(): false blocks it (friendly fire off). A hit from another pilot drops the pod.
	if from_slot < 0 or from_slot == ship.slot or amount >= 999.0:
		return true
	if game.mission and not game.mission.allow_damage(ship, from_slot):   # missions: co-op pilots are friends
		return false
	if same_team(from_slot, ship.slot) and not cfg["ff"]:
		return false
	if ship.name == carrier and amount >= DROP_HIT and ship.shield_t <= 0.0:
		_release.call_deferred(1.0)        # may run inside a physics callback: joints change after it
	return true


func on_ship_died(ship: Node, _killer_slot: int) -> void:
	if ship.name == carrier:
		_release.call_deferred(1.5)
	if cfg["mode"] == "teams" and game.match_state == "play" and game.score_limit > 0:
		for t in 2:
			if team_score(t) >= game.score_limit:
				game._set_state("over", "%s TEAM WINS" % TEAM_NAMES[t])  # i18n: English on the wire, L10n.shown()
				return


func goal_for(ship: Node) -> Vector2:
	## Bot hook: where `ship` should head right now, in map px.
	##   race:  the centre of its next checkpoint ring (its home pad once it has finished)
	##   cargo: the pod; its own home pad while it carries the pod
	##   dogfight / teams: the nearest live enemy; its home pad when there is none
	var home: Vector2 = game.level.home_pad(ship.slot)["pos"] - Vector2(0, 40) if game.level else ship.position
	match cfg["mode"]:
		"race":
			var r := race_of(ship.name)
			if checkpoints.size() and r["finish"] < 0.0:
				return checkpoints[r["next"]]["pos"]
			return home
		"cargo":
			if pod:
				return home if carrier == ship.name else pod.position
	var best := home
	var bd := INF
	for s in game.all_ships():
		if s == ship or not s.alive or same_team(s.slot, ship.slot):
			continue
		var d: float = s.position.distance_to(ship.position)
		if d < bd:
			bd = d
			best = s.position
	return best


# ------------------------------------------------------------------ host simulation

func _physics_process(delta: float) -> void:
	if not game or not game.level:
		return
	if not is_host():
		return
	if cfg["mode"] == "race" and game.match_state == "play":
		_race_tick()
	if pod:
		_cargo_tick(delta)


func race_of(n: String) -> Dictionary:
	if not race.has(n):
		race[n] = {"next": 1 % maxi(1, checkpoints.size()), "lap": 0, "lap_start": 0.0, "laps": [], "finish": -1.0}
	return race[n]


func _race_tick() -> void:
	var n := checkpoints.size()
	if n == 0:
		return
	var ships: Array = game.all_ships()
	for s in ships:
		if not s.alive:
			continue
		var r := race_of(s.name)
		if r["finish"] >= 0.0:
			continue
		var cp: Dictionary = checkpoints[r["next"]]
		if s.position.distance_to(cp["pos"]) > cp["radius"]:
			continue
		var ev := "cp"
		if r["next"] == 0:                    # back through the start ring: a lap
			r["laps"].append(game.state_t - r["lap_start"])
			r["lap_start"] = game.state_t
			r["lap"] += 1
			ev = "lap"
			if r["lap"] >= cfg["laps"]:
				r["finish"] = game.state_t
				ev = "finish"
				if _first_finish < 0.0:
					_first_finish = game.state_t
		r["next"] = (r["next"] + 1) % n
		_net_race.rpc(s.name, r["next"], r["lap"], r["lap_start"], r["laps"], r["finish"])
		_event(ev, s.name)
	if _first_finish >= 0.0:
		var all_done := true
		for s in ships:
			if race_of(s.name)["finish"] < 0.0:
				all_done = false
		if all_done or game.state_t - _first_finish > RACE_GRACE:
			var order := finish_order()
			var champ: Node = game.get_ship(order[0]) if order.size() else null
			game._set_state("over", "%s WINS" % str(champ.pilot).to_upper() if champ else "RACE OVER")  # i18n: L10n.shown()


func finish_order() -> Array:
	## ship names that finished, fastest first (host and clients alike)
	var done := race.keys().filter(func(k): return race[k]["finish"] >= 0.0)
	done.sort_custom(func(a, b): return race[a]["finish"] < race[b]["finish"])
	return done


@rpc("authority", "call_remote", "reliable")
func _net_race(n: String, next: int, lap: int, lap_start: float, laps: Array, finish: float) -> void:
	var r := race_of(n)
	var ev := "lap" if lap > r["lap"] else "cp"
	if finish >= 0.0 and r["finish"] < 0.0:
		ev = "finish"
	r["next"] = clampi(next, 0, maxi(0, checkpoints.size() - 1))
	r["lap"] = lap
	r["lap_start"] = lap_start
	r["laps"] = laps
	r["finish"] = finish
	_event(ev, n)


func _cargo_tick(delta: float) -> void:
	for k in _grab_cd.keys():
		_grab_cd[k] -= delta
	if carrier == "":
		if game.match_state == "play":
			for s in game.all_ships():
				if not s.alive or _grab_cd.get(s.name, 0.0) > 0.0:
					continue
				if s.position.distance_to(pod.position) < GRAB_DIST and (s.linear_velocity - pod.linear_velocity).length() < GRAB_SPEED:
					_attach(s)
					break
	else:
		var s: Node = game.get_ship(carrier)
		if s == null or not s.alive:
			_release(1.5)
		else:
			var pad: Dictionary = game.level.home_pad(s.slot)
			var dp: Vector2 = pad["pos"] - pod.position
			if absf(dp.x) < float(pad["width"]) / 2.0 + 30.0 and dp.y > -10.0 and dp.y < 90.0:
				_deliver(s)
	var sz: Vector2 = game.level.size
	if pod.position.x < -60 or pod.position.y < -60 or pod.position.x > sz.x + 60 or pod.position.y > sz.y + 60 \
			or game.level.hazards.in_zone("lava", pod.position):   # dropped into lava: nobody can fetch it
		_respawn_pod()
	_pod_tick += 1
	if _pod_tick % 3 == 0 and multiplayer.multiplayer_peer is ENetMultiplayerPeer:
		_net_pod.rpc(pod.position, pod.linear_velocity, pod.rotation, carrier)


func _attach(s: Node) -> void:
	carrier = s.name
	_joint = PinJoint2D.new()                  # a rigid rod: pinned at the ship's centre
	_joint.name = "Tether"
	_joint.position = s.position
	_joint.softness = 0.0
	_joint.disable_collision = true            # ship and pod never collide with each other
	game.world.add_child(_joint)
	_joint.node_a = _joint.get_path_to(s)
	_joint.node_b = _joint.get_path_to(pod)
	_net_pod_event.rpc("grab", carrier)
	_event("grab", carrier)


func _release(cooldown: float) -> void:
	if carrier == "":
		return
	var was := carrier
	carrier = ""
	if _joint:
		_joint.queue_free()
		_joint = null
	_grab_cd[was] = cooldown
	_net_pod_event.rpc("drop", was)
	_event("drop", was)


func _deliver(s: Node) -> void:
	cargo[s.name] = int(cargo.get(s.name, 0)) + 1
	_net_cargo.rpc(s.name, cargo[s.name])
	_release(1.0)
	_net_pod_event.rpc("deliver", s.name)
	_event("deliver", s.name)
	_respawn_pod()
	if game.match_state == "play" and game.score_limit > 0 and cargo[s.name] >= game.score_limit:
		game._set_state("over", "%s WINS" % str(s.pilot).to_upper())


func _respawn_pod() -> void:
	if carrier != "":
		_release(0.5)
	if not pod or pod_spawn == Vector2.INF:
		return
	var rid := pod.get_rid()
	PhysicsServer2D.body_set_state(rid, PhysicsServer2D.BODY_STATE_TRANSFORM, Transform2D(0.0, pod_spawn))
	PhysicsServer2D.body_set_state(rid, PhysicsServer2D.BODY_STATE_LINEAR_VELOCITY, Vector2.ZERO)
	PhysicsServer2D.body_set_state(rid, PhysicsServer2D.BODY_STATE_ANGULAR_VELOCITY, 0.0)
	pod.position = pod_spawn


@rpc("authority", "call_remote", "reliable")
func _net_cargo(n: String, count: int) -> void:
	cargo[n] = count


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_pod(pos: Vector2, vel: Vector2, rot: float, who: String) -> void:
	_pod_net = {"pos": pos, "vel": vel, "rot": rot, "t": Time.get_ticks_msec()}
	carrier = who


@rpc("authority", "call_remote", "reliable")
func _net_pod_event(kind: String, who: String) -> void:
	if kind == "carrier":
		carrier = who
		return
	carrier = who if kind == "grab" else ""
	_event(kind, who)


func _event(kind: String, n: String) -> void:
	## every peer: sounds and callouts for race / cargo moments
	var s: Node = game.get_ship(n)
	if not s:
		return
	var mine: bool = s.owner_peer == multiplayer.get_unique_id()
	var msec := Time.get_ticks_msec()
	match kind:
		"cp":
			if mine: Sound.play("ui_press")
		"lap":
			if mine: Sound.play("go")
			_flash[n] = [tr("LAP %d!") % (race_of(n)["lap"] + 1), msec + 1500]
		"finish":
			Sound.play("match_over" if finish_order().size() == 1 else "go")
			var place := finish_order().find(n) + 1
			_flash[n] = [tr("FINISHED %s!") % _ordinal(place), msec + 4000]
		"grab":
			Sound.play("pickup", s.position, game.fx_root)
			_flash[n] = [tr("GOT THE POD!"), msec + 1500]
		"drop":
			Sound.play("dry_fire", s.position, game.fx_root)
			if s.alive: _flash[n] = [tr("POD LOST!"), msec + 1500]
		"deliver":
			Sound.play("go")
			_flash[n] = [tr("DELIVERED!"), msec + 2000]
			game._set_message(tr("%s DELIVERED THE POD!") % str(s.pilot).to_upper(), 2.0)


static func _ordinal(i: int) -> String:
	# TRANSLATORS: finishing places; "%dth" is 4th, 5th... (languages without suffixes keep just %d)
	match i:
		1: return App.tr("1st")
		2: return App.tr("2nd")
		3: return App.tr("3rd")
	return App.tr("%dth") % i


# ------------------------------------------------------------------ 3D visuals

func _mat(key: String) -> StandardMaterial3D:
	if not _mats.has(key):
		_mats[key] = StandardMaterial3D.new()
	return _mats[key]


func _restyle() -> void:
	var ring := App.col("checkpoint.ring", App.col("pad.neutral", Color(0.95, 0.9, 0.75)))
	var nxt := App.col("checkpoint.next", App.col("ui.accent", Color(1.0, 0.8, 0.2)))
	for k in ["ring", "next"]:
		var m := _mat(k)
		var c: Color = ring if k == "ring" else nxt
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.albedo_color = Color(c, 0.35 if k == "ring" else 0.95)
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = 0.3 if k == "ring" else 0.6   # higher burns the colour to white
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	var pm := _mat("pod")
	pm.albedo_color = App.col("pod", App.col("pad.neutral", Color(0.9, 0.8, 0.5)))
	pm.metallic = 0.4
	pm.roughness = 0.35
	pm.emission_enabled = true
	pm.emission = pm.albedo_color
	pm.emission_energy_multiplier = 0.25
	var tm := _mat("tether")
	tm.albedo_color = App.col("ship.trim", Color(0.1, 0.1, 0.12)).lightened(0.35)
	tm.roughness = 0.6


func _torus(r_px: float, thick_px: float) -> TorusMesh:
	var t := TorusMesh.new()
	t.outer_radius = r_px * Look.K
	t.inner_radius = (r_px - thick_px) * Look.K
	t.rings = 48
	t.ring_segments = 8
	return t


func _build_rings() -> void:
	if _rings_root:
		_rings_root.queue_free()
	_rings_root = null
	_rings.clear()
	_highlights.clear()
	if cfg["mode"] != "race" or checkpoints.is_empty():
		_cull_masks(false)
		return
	_restyle()
	_rings_root = Node3D.new()
	_rings_root.name = "ModeRings"
	game.level.add_child(_rings_root)
	for i in checkpoints.size():
		var cp: Dictionary = checkpoints[i]
		var m := MeshInstance3D.new()
		m.mesh = _torus(cp["radius"], 14.0 if i == 0 else 8.0)    # the start / finish ring is thicker
		m.material_override = _mat("ring")
		m.rotation.x = PI / 2.0                 # face the camera: the ring's hole is the play plane
		m.position = Look.to3(cp["pos"])
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_rings_root.add_child(m)
		_rings.append(m)
	for li in game.local_count:
		var h := MeshInstance3D.new()
		h.mesh = _torus(1.0 / Look.K, 0.2 / Look.K)   # unit ring, scaled to the checkpoint each frame
		h.material_override = _mat("next")
		h.rotation.x = PI / 2.0
		h.layers = 1 << (HIGHLIGHT_LAYER - 1 + li)
		h.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_rings_root.add_child(h)
		_highlights.append(h)
	_cull_masks(true)


func _cull_masks(on: bool) -> void:
	## each split-screen camera sees only its own pilot's "next ring" layer
	var all_hl := 0
	for i in 4:
		all_hl |= 1 << (HIGHLIGHT_LAYER - 1 + i)
	for i in game.cameras.size():
		var m: int = game.cameras[i].cull_mask & ~all_hl
		if on and i < game.local_count:
			m |= 1 << (HIGHLIGHT_LAYER - 1 + i)
		game.cameras[i].cull_mask = m


func _build_pod() -> void:
	if pod:
		pod.queue_free()
		pod = null
	if _joint:
		_joint.queue_free()
		_joint = null
	carrier = ""
	if cfg["mode"] != "cargo" or pod_spawn == Vector2.INF:
		return
	_restyle()
	pod = RigidBody2D.new()
	pod.name = "Pod"
	# heavy enough to drag the ship around, light enough to lift on heavy-gravity maps:
	# ship + pod must still climb with margin (thrust is 440 px/s^2 for a ship of mass 1)
	pod.mass = clampf(440.0 / (1.4 * maxf(1.0, game.gravity)) - 1.0, 0.15, 0.8)
	pod.can_sleep = false
	pod.angular_damp = 2.0
	pod.physics_material_override = PhysicsMaterial.new()
	pod.physics_material_override.bounce = 0.2
	pod.physics_material_override.friction = 0.8
	var cs := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = POD_R
	cs.shape = circle
	pod.add_child(cs)
	if is_host():
		pod.collision_layer = POD_LAYER
		pod.collision_mask = 1 | 2                 # rock and ships
	else:
		pod.freeze = true                          # clients: a kinematic copy that follows the host
		pod.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		pod.collision_layer = 0
		pod.collision_mask = 0
	pod.position = pod_spawn
	game.world.add_child(pod)
	_pod_vis = Node3D.new()
	pod.add_child(_pod_vis)
	var ball := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = POD_R * Look.K
	sm.height = 2.0 * POD_R * Look.K
	ball.mesh = sm
	ball.material_override = _mat("pod")
	_pod_vis.add_child(ball)
	var band := MeshInstance3D.new()
	band.mesh = _torus(POD_R + 2.0, 5.0)
	band.material_override = _mat("next")
	_pod_vis.add_child(band)
	var glow := OmniLight3D.new()
	glow.light_color = _mat("pod").albedo_color
	glow.light_energy = 0.5
	glow.omni_range = 0.8
	glow.position.z = 0.3
	_pod_vis.add_child(glow)
	_tether = MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.008
	cm.bottom_radius = 0.008
	cm.height = 1.0
	cm.radial_segments = 6
	cm.rings = 1
	_tether.mesh = cm
	_tether.material_override = _mat("tether")
	pod.add_child(_tether)


func _process(delta: float) -> void:
	if pod:
		if not is_host() and not _pod_net.is_empty():
			var age: float = (Time.get_ticks_msec() - int(_pod_net["t"])) / 1000.0
			var want: Vector2 = _pod_net["pos"] + _pod_net["vel"] * minf(age, 0.25)   # dead-reckon a little
			pod.position = want if pod.position.distance_to(want) > 250.0 else pod.position.lerp(want, 1.0 - exp(-18.0 * delta))
			pod.rotation = lerp_angle(pod.rotation, _pod_net["rot"], 1.0 - exp(-18.0 * delta))
		_pod_vis.transform = Transform3D(Basis(Vector3.BACK, -pod.rotation), Look.to3(pod.position))
		var s: Node = game.get_ship(carrier) if carrier != "" else null
		_tether.visible = s != null and s.alive
		if _tether.visible:
			var a := Look.to3(s.position)
			var b := Look.to3(pod.position)
			var len := a.distance_to(b)
			if len > 0.001:
				var up := (a - b) / len
				var basis := Basis(up.cross(Vector3.BACK).normalized(), up, Vector3.BACK).orthonormalized()
				_tether.transform = Transform3D(basis.scaled_local(Vector3(1, len, 1)), (a + b) / 2.0)
	if _rings_root:
		var t := Time.get_ticks_msec() / 1000.0
		for li in _highlights.size():
			var h: MeshInstance3D = _highlights[li]
			var s: Node = game.get_ship(game.huds[li].ship_name) if li < game.huds.size() else null
			var r := race_of(s.name) if s else {}
			h.visible = s != null and r["finish"] < 0.0
			if h.visible:
				var cp: Dictionary = checkpoints[r["next"]]
				h.position = Look.to3(cp["pos"], 0.08)   # just in front of the plain ring: no sort fight
				h.scale = Vector3.ONE * cp["radius"] * Look.K * (1.04 + 0.05 * sin(t * 6.0))


# ------------------------------------------------------------------ HUD, minimap, results

func time_text(t: float) -> String:
	return Records.time_text(t)


func score_text(s: Node) -> String:
	## one scoreboard line (hud.gd)
	match cfg["mode"]:
		"race":
			var r := race_of(s.name)
			return "%s  %s" % [s.pilot, time_text(r["finish"]) if r["finish"] >= 0.0 else tr("L%d/%d") % [mini(r["lap"] + 1, cfg["laps"]), cfg["laps"]]]
		"cargo":
			return "%s  %d" % [s.pilot, int(cargo.get(s.name, 0))]
	return "%s  %d" % [s.pilot, s.kills]


func goal_text() -> String:
	## the small line under the scoreboard (hud.gd)
	var lim: int = game.score_limit
	match cfg["mode"]:
		"teams": return "%s %d · %s %d%s" % [tr(TEAM_NAMES[0]), team_score(0), tr(TEAM_NAMES[1]), team_score(1), " / %d" % lim if lim > 0 else ""]
		"race": return tr_n("%d LAP RACE", "%d LAPS RACE", cfg["laps"]) % cfg["laps"]
		"cargo": return tr("FIRST TO %d PODS") % lim if lim > 0 else tr("CARGO")
	return tr("FIRST TO %d") % lim if lim > 0 else ""


func draw_hud(hud: Control, ship: Node) -> void:
	## extra HUD for race / cargo / teams: a panel at the top centre, an arrow to the goal, callouts
	var hc := App.col("hud", Color.WHITE)
	var bg := App.col("hud_bg", Color(0, 0, 0, 0.5))
	var nxt := App.col("checkpoint.next", App.col("ui.accent", Color(1, 0.8, 0.2)))
	var font: Font = hud.font
	var lines := []
	var arrow := false
	match cfg["mode"]:
		"race":
			if checkpoints.is_empty():
				return
			var r := race_of(ship.name)
			var n := checkpoints.size()
			if r["finish"] >= 0.0:
				lines.append(tr("FINISHED %s   %s") % [_ordinal(finish_order().find(ship.name) + 1), time_text(r["finish"])])
			else:
				lines.append(tr("LAP %d/%d   RING %d/%d") % [mini(r["lap"] + 1, cfg["laps"]), cfg["laps"], r["next"] if r["next"] > 0 else n, n])
				var now: float = game.state_t if game.match_state == "play" else 0.0
				lines.append(tr("%s   this lap %s") % [time_text(now), time_text(now - r["lap_start"])])
				arrow = true
			var best := -1.0
			for lt in r["laps"]:
				best = lt if best < 0.0 or lt < best else best
			lines.append(tr("BEST LAP %s   RECORD %s") % [time_text(best), time_text(record.get("lap", -1.0))])
		"cargo":
			if not pod:
				return
			lines.append(tr("PODS %d%s") % [int(cargo.get(ship.name, 0)), " / %d" % game.score_limit if game.score_limit > 0 else ""])
			var who: Node = game.get_ship(carrier) if carrier != "" else null
			if who == ship:
				lines.append(tr("TAKE IT HOME!"))
			elif who:
				lines.append(tr("%s HAS THE POD!") % str(who.pilot).to_upper())
			else:
				lines.append(tr("GRAB THE POD!"))
			arrow = ship.alive
		"teams":
			lines.append("%s %d  ·  %s %d" % [tr(TEAM_NAMES[0]), team_score(0), tr(TEAM_NAMES[1]), team_score(1)])
			lines.append(tr("YOU ARE %s") % tr(TEAM_NAMES[team(ship.slot)]))
	if lines.is_empty():
		return
	# under the pilot panel and the power-up badge (hud.gd draws those at x 8..276, y 8..102)
	var x := 8.0
	var y := 106.0
	hud.draw_rect(Rect2(x, y, 268, 8 + 16 * lines.size()), bg)
	hud.draw_rect(Rect2(x, y, 5, 8 + 16 * lines.size()), App.ship_color(ship.slot) if cfg["mode"] == "teams" else nxt)
	for i in lines.size():
		hud.draw_string(font, Vector2(x + 14, y + 17 + 16 * i), lines[i], HORIZONTAL_ALIGNMENT_LEFT, 250, 13 if i == 0 else 11, hc)
	if arrow:
		var to: Vector2 = goal_for(ship) - ship.position
		if to.length() > 300.0:          # only when the goal is off this screen
			var c: Vector2 = hud.size / 2.0
			var dir := to.normalized()
			var tip := c + dir * (minf(hud.size.x, hud.size.y) * 0.5 - 70.0)
			var side := dir.orthogonal() * 13.0
			hud.draw_colored_polygon(PackedVector2Array([tip + dir * 22.0, tip + side, tip - side]), Color(0, 0, 0, 0.55))
			hud.draw_colored_polygon(PackedVector2Array([tip + dir * 18.0, tip + side * 0.75, tip - side * 0.75]), nxt)
			hud.draw_string(font, tip - dir * 22.0 - Vector2(12, -4), "%d" % int(to.length() / 10.0), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, nxt)
	var f: Array = _flash.get(ship.name, [])
	if f.size() and Time.get_ticks_msec() < int(f[1]):
		hud._center_at(f[0], 30, nxt, hud.size.y * 0.3)


func minimap_blips(mm: Control, canvas: Node2D, ship: Node) -> void:
	## minimap.gd: rings (the next one filled) and the pod, under the round mask
	var me: Vector2 = ship.position
	var nxt := App.col("checkpoint.next", App.col("ui.accent", Color(1, 0.8, 0.2)))
	if cfg["mode"] == "race" and checkpoints.size():
		var ring := App.col("checkpoint.ring", Color(0.95, 0.9, 0.75))
		var r := race_of(ship.name)
		for i in checkpoints.size():
			var cp: Dictionary = checkpoints[i]
			var p: Vector2 = mm._to_radar(cp["pos"], me)
			var rr := maxf(cp["radius"] * mm.SCALE, 3.0)
			if i == r["next"] and r["finish"] < 0.0:
				canvas.draw_circle(p, rr, Color(nxt, 0.8))
			canvas.draw_arc(p, rr, 0.0, TAU, 20, Color(0, 0, 0, 0.6), 2.5, true)
			canvas.draw_arc(p, rr, 0.0, TAU, 20, ring if i else nxt, 1.5, true)
	if pod:
		var pp: Vector2 = mm._to_radar(pod.position, me)
		canvas.draw_circle(pp, 4.5, Color(0, 0, 0, 0.7))
		canvas.draw_circle(pp, 3.2, _mat("pod").albedo_color)


func minimap_overlay(mm: Control, canvas: Control, ship: Node) -> void:
	## minimap.gd: the goal (next ring / pod) pinned to the rim when it is off the radar
	if cfg["mode"] not in ["race", "cargo"] or (cfg["mode"] == "cargo" and not pod):
		return
	if cfg["mode"] == "cargo" and carrier == ship.name:
		return                                  # the home "H" on the rim already points the way
	var c := Vector2(mm._r, mm._r)
	var p: Vector2 = mm._to_radar(goal_for(ship), ship.position)
	if p.distance_to(c) <= mm._r - 6.0:
		return
	var dir := (p - c).normalized()
	var tip: Vector2 = c + dir * (float(mm._r) + 4.0)
	var side := dir.orthogonal() * 6.0
	var col := App.col("checkpoint.next", App.col("ui.accent", Color(1, 0.8, 0.2))) if cfg["mode"] == "race" else _mat("pod").albedo_color
	canvas.draw_colored_polygon(PackedVector2Array([tip, tip - dir * 11.0 + side, tip - dir * 11.0 - side]), Color(0, 0, 0, 0.7))
	canvas.draw_colored_polygon(PackedVector2Array([tip - dir * 1.5, tip - dir * 9.5 + side * 0.7, tip - dir * 9.5 - side * 0.7]), col)


func results_heads() -> Array:
	match cfg["mode"]:
		"teams": return ["TEAM", "KILLS", "DEATHS"]  # i18n: results table heads (game.gd translates them)
		"race": return ["TIME", "BEST LAP", "LAPS"]  # i18n
		"cargo": return ["PODS", "KILLS", "DEATHS"]  # i18n
	return ["KILLS", "DEATHS"]  # i18n


func results_row(s: Node) -> Array:
	match cfg["mode"]:
		"teams": return [TEAM_NAMES[team(s.slot)], str(s.kills), str(s.deaths)]
		"race":
			var r := race_of(s.name)
			var best := -1.0
			for lt in r["laps"]:
				best = lt if best < 0.0 or lt < best else best
			return [time_text(r["finish"]) if r["finish"] >= 0.0 else "—", time_text(best), "%d/%d" % [r["lap"], cfg["laps"]]]
		"cargo": return [str(cargo.get(s.name, 0)), str(s.kills), str(s.deaths)]
	return [str(s.kills), str(s.deaths)]


func results_before(a: Node, b: Node) -> bool:
	## sort_custom for the results table: best first
	match cfg["mode"]:
		"teams":
			var ta := team_score(team(a.slot))
			var tb := team_score(team(b.slot))
			if ta != tb: return ta > tb
		"race":
			var ra := race_of(a.name)
			var rb := race_of(b.name)
			if (ra["finish"] >= 0.0) != (rb["finish"] >= 0.0): return ra["finish"] >= 0.0
			if ra["finish"] >= 0.0: return ra["finish"] < rb["finish"]
			if ra["lap"] != rb["lap"]: return ra["lap"] > rb["lap"]
			return ra["next"] > rb["next"]
		"cargo":
			var ca := int(cargo.get(a.name, 0))
			var cb := int(cargo.get(b.name, 0))
			if ca != cb: return ca > cb
	return a.kills > b.kills or (a.kills == b.kills and a.deaths < b.deaths)


func results_extra(list: VBoxContainer) -> void:
	## under the results table: team totals, new records
	var acc := App.col("ui.accent", Color.WHITE)
	if cfg["mode"] == "teams":
		list.add_child(Ui.label(tr("%s TEAM %d   ·   %s TEAM %d") % [tr(TEAM_NAMES[0]), team_score(0), tr(TEAM_NAMES[1]), team_score(1)], 18))
	for n in news:
		var l := Ui.label(tr("★ NEW RECORD! %s") % n, 18)
		l.add_theme_color_override("font_color", acc)
		list.add_child(l)
	if cfg["mode"] == "race" and news.is_empty() and record.get("lap", -1.0) > 0.0:
		list.add_child(Ui.label(tr("Record lap: %s by %s") % [time_text(record["lap"]), record["lap_by"]], 13, 0.7))


func on_over() -> void:
	## every peer, once per final whistle (game._show_state): save the records book
	var map_id := str(game.level.data.get("id", "")) if game.level else ""
	var ships: Array = game.all_ships()
	news.clear()
	if cfg["mode"] == "race" and map_id != "":
		var rows := []
		for s in ships:
			var r := race_of(s.name)
			var best := -1.0
			for lt in r["laps"]:
				best = lt if best < 0.0 or lt < best else best
			rows.append({"pilot": s.pilot, "best_lap": best, "race": r["finish"]})
		news = Records.submit_race(map_id, cfg["laps"], rows)
		record = Records.race_best(map_id, cfg["laps"])
	var winners := _winners(ships)
	var stats := []
	for s in ships:
		stats.append([str(s.pilot), {"wins": 1 if s in winners else 0, "kills": s.kills, "deaths": s.deaths,
			"deliveries": int(cargo.get(s.name, 0))}])
	Records.add_pilots(stats)


func _winners(ships: Array) -> Array:
	if ships.is_empty():
		return []
	match cfg["mode"]:
		"race":
			var order := finish_order()
			return [game.get_ship(order[0])] if order.size() else []
		"teams":
			var t := 0 if team_score(0) >= team_score(1) else 1
			if team_score(0) == team_score(1): return []
			return ships.filter(func(s): return team(s.slot) == t)
	var sorted := ships.duplicate()
	sorted.sort_custom(results_before)
	var top: Node = sorted[0]
	var score := int(cargo.get(top.name, 0)) if cfg["mode"] == "cargo" else int(top.kills)
	return [top] if score > 0 else []


func trace_text() -> String:
	## appended to game's --trace line, so headless runs can assert what a client mirrors
	match cfg["mode"]:
		"race":
			var parts := []
			for n in race:
				parts.append("%s:L%d/n%d" % [n, race[n]["lap"], race[n]["next"]])
			return " race=" + ",".join(parts)
		"cargo":
			var parts := []
			for n in cargo:
				parts.append("%s:%d" % [n, cargo[n]])
			return " pod=%s pods=%s" % [carrier if carrier != "" else "-", ",".join(parts)]
	return " mode=" + str(cfg["mode"])
