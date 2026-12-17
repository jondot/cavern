extends RefCounted
## A computer pilot ("bot"). Each physics tick it reads the world and returns the same six
## input bits a human sends (1 left, 2 right, 4 thrust, 8 fire, 16 missile, 32 power), so a bot
## ship is an ordinary ship: netplay, scoring, HUD and minimap need nothing special.
## game.gd owns one brain per bot ship (and per --demo ship) and calls `tick()`.
## It plays every mode (modes.gd): Dogfight, Teams (never aims at team mates or shoots through
## them), Race (flies the checkpoint loop, guns only if the rules allow), Cargo (grabs the pod,
## carries it home slowly, everyone else hunts the carrier). It uses every held power-up, keeps
## out of lava, turret sights and known mines, shoots gate switches its path needs, and flies
## with the local gravity / drag of water and wind zones.
##
## Prior art this is built from:
##  - Steering behaviours (seek / arrive / path following / wall avoidance / separation),
##    C. Reynolds, "Steering Behaviors For Autonomous Characters" (red3d.com/cwr/steer/): the bot
##    always works out a *desired velocity*; steering = desired - current. Path following looks a
##    few waypoints ahead (string pulling) instead of chasing the nearest point.
##  - Lunar-lander / thrust autopilots (e.g. hackaday.com/2024/08/16/lunar-lander-game-asks-you-
##    to-write-a-simple-autopilot, phaser.io/packs/thrust-craft.md): with one nose-mounted
##    engine you turn the steering acceleration (minus gravity, plus drag) into "which way to
##    point" and "how hard to push"; binary thrust is pulse-width modulated (sigma-delta).
##    Rotation here is set-velocity-then-damped, so the turn controller predicts where the nose
##    will coast to and "winds away" for small corrections (see _turn_bits).
##  - Racing-line AI (GameAIPro ch. 38 "An Architecture Overview for AI in Racing Games",
##    gameaipro.com; gamedev.net "generating AI data for a race game" thread; the US patent
##    "Computing a target speed in a virtual racing environment"): follow waypoints with a
##    look-ahead, and give each corner a *target speed* from how sharp it is, braking in time
##    from the known deceleration (v^2 = v_corner^2 + 2 a d). Used for race rings and for every
##    path corner, which is also what stops wall scrapes in turns.
##  - Braking-distance speed governor (same v^2 = 2 a d plus a reaction time, as in the racing
##    articles' "is the path ahead clear for my braking distance" test): the speed toward rock in
##    each of 8 directions is capped by how far the rock is, using the ship's real thrust, the
##    local gravity and the time it needs to turn the nose round. Fixes the falls into floors.
##  - Phaser's cave-flyer pack notes ray-only steering bounces around tight caves, so paths come
##    from a grid planner: Godot's AStarGrid2D over cells whose clearance (a chamfer distance
##    transform of the rock) is wider than the ship, with weights that keep paths mid-tunnel,
##    plus line-of-sight string pulling (shape casts) to cut corners (Red Blob Games' A* pages).
##  - Cost fields / influence maps (Red Blob Games "A* with terrain costs"; AStarGrid2D
##    `set_point_weight_scale`): lava and the air just above it are very expensive, a turret's
##    field of fire and gate bars cost extra, so routes prefer cover but still exist.
##  - CTF bot roles (Unreal Tournament / Quake 3 CTF guides, e.g. playmorepromode.com CPMA CTF
##    guide, BeyondUnreal bot threads): the carrier heads straight home and doesn't stop to
##    fight; the others drop what they do and intercept the carrier; the nearest free pilot goes
##    for the loose flag (here: the pod).
##  - Lead aiming: the standard intercept quadratic (gamedev.net "Shooting At Stuff", Unreal wiki
##    "Projectile Aiming") solved by fixed-point iteration so gravity on bullet and target and
##    the shooter's inherited velocity are included: R(t) = r + (vT - vS) t + (aT - g) t^2 / 2,
##    |R(t)| = v_bullet t.
##  - Missile evasion: our missiles use proportional navigation with a gimbal limit and need
##    line of sight; the classic counter is to fly across the line of sight (beam / break turn),
##    which maximises the LOS rate the seeker has to follow (fighter-evasion literature, e.g.
##    web.itu.edu.tr/altilar/papers/SCSC2009.pdf), and to pop the shield when it gets close.
##
## API for game modes / tests (all optional):
##   brain.set_goal(pos) / brain.clear_goal()   fly to a point and hover there
##   brain.goal_override = func(brain) -> Vector2   called every think; Vector2.INF = no override
##   brain.is_enemy = func(ship) -> bool          who to shoot; default: everyone not on our team
##   brain.state                                    what it is doing (read-only, for HUD / tests)

const ShipScript := preload("res://scripts/ship.gd")
const ArsenalScript := preload("res://scripts/arsenal.gd")

const NAMES := ["Robo Rex", "Beep Bop", "Zippy", "Captain Bolt", "Sparky", "Dot Drone",
	"Whirly", "Gizmo", "Turbo Tess", "Pip", "Boing", "Nova"]
const LEVEL_IDS := ["easy", "normal", "hard"]

## think = reaction time (s) between decisions / target snapshots; aim_err = rad of aim wobble;
## lead = how much of the intercept it works out; burst = [s firing, s pausing]; engage = px it
## starts shooting from; evade = chance to dodge a missile; cruise = px/s it likes to fly;
## care = extra braking margin (1 = exact); smart_power = uses shields / curses cleverly
const LEVELS := {
	"easy":   {"think": 0.5, "aim_err": 0.22, "lead": 0.35, "fire_tol": 2.5, "burst": [0.45, 1.6],
		"missile_cd": 14.0, "cruise": 120.0, "engage": 420.0, "evade": 0.0, "standoff": 330.0, "smart_power": false, "care": 1.5},
	"normal": {"think": 0.22, "aim_err": 0.07, "lead": 0.85, "fire_tol": 1.4, "burst": [0.8, 0.6],
		"missile_cd": 6.0, "cruise": 170.0, "engage": 600.0, "evade": 0.6, "standoff": 280.0, "smart_power": true, "care": 1.3},
	"hard":   {"think": 0.1, "aim_err": 0.02, "lead": 1.0, "fire_tol": 1.0, "burst": [2.0, 0.15],
		"missile_cd": 2.5, "cruise": 220.0, "engage": 760.0, "evade": 1.0, "standoff": 240.0, "smart_power": true, "care": 1.15},
}

const COAST := 0.16                               # s: released at full rate, the nose coasts ~0.62 rad
const PROBE := 13.0                               # px radius of the shape cast used for "can I fly there"
const MARGIN := 24.0                              # px the governor keeps between hull and rock
const LOOK := 300.0                               # px the governor looks for rock

var game: Node
var bullet_speed := 640.0         # game.gd sets its BULLET_SPEED
var ship_name := ""
var level_id := "normal"
var p: Dictionary
var state := "idle"
var dbg := ""                # BOT_VERBOSE=1: last steering decision, for tests/bot_stats.gd
static var _verbose := OS.get_environment("BOT_VERBOSE") != ""
var goal_override: Callable
var is_enemy: Callable

var _me: Node
var _goal_fixed := Vector2.INF
var _think_t := 0.0
var _path := PackedVector2Array()
var _path_i := 0
var _path_goal := Vector2.INF
var _path_t := 0.0
var _wp := Vector2.INF
var _dest := Vector2.INF          # where this think wants to end up
var _arrive := true
var _end_speed := 0.0             # px/s wanted at _dest when not arriving (race rings)
var _slow := 1.0                  # cruise multiplier (carrying the pod)
var _fight := true                # may stop to aim at ships this think
var _pad: Dictionary = {}         # pad we are going to land on
var _crate := -1
var _target = null                # ship we hunt (untyped: may be freed)
var _static_aim := Vector2.INF    # a switch / turret to shoot instead of a ship
var _static_body = null
var _gate := -1                   # gate whose switch we are shooting
var _gate_spot := Vector2.INF
var _snap_pos := Vector2.ZERO
var _snap_vel := Vector2.ZERO
var _snap_acc := Vector2.ZERO
var _snap_t := 0.0
var _aim_wobble := 0.0
var _burst_t := 0.0
var _missile_t := 0.0
var _special_t := 0.0
var _pw_last := false
var _evade_from = null
var _evade_side := 1.0
var _will_evade := false
var _duty_acc := 0.0
var _stuck_t := 0.0
var _stuck_pos := Vector2.ZERO
var _unstick_t := 0.0
var _vel := {}                    # ship name -> [last pos, smoothed vel, smoothed acc] for ships we only see
var _rng := RandomNumberGenerator.new()
var _now := 0.0
# the ship's flight model this tick (hull, curse, water / wind zone, pod on the rod)
var _g := Vector2(0, 150)
var _damp := 0.0
var _thr := ShipScript.THRUST
var _turn := ShipScript.ROT_SPEED
var _pod_on := false
var _rod := 0.0
var _fill_up := {}          # cargo: the pad we tank up at before fetching the pod


func _init(g: Node, ship: String, level := "normal") -> void:
	game = g
	ship_name = ship
	level_id = level if LEVELS.has(level) else "normal"
	p = LEVELS[level_id]
	_rng.seed = hash(ship) ^ Time.get_ticks_usec()
	_think_t = _rng.randf() * p["think"]
	_missile_t = p["missile_cd"] * _rng.randf_range(0.5, 1.0)   # no missile salvo at "GO"


static func level_name(v: Variant) -> String:
	## "easy" | "normal" | "hard" from a name or an index (settings, cmdline)
	var s := str(v)
	if s.is_valid_int():
		return LEVEL_IDS[clampi(int(s), 0, 2)]
	return s if LEVELS.has(s) else "normal"


func set_goal(pos: Vector2) -> void:
	_goal_fixed = pos


func clear_goal() -> void:
	_goal_fixed = Vector2.INF


# ------------------------------------------------------------------ main loop

func tick(delta: float) -> int:
	var me: Node = game.get_ship(ship_name)
	_me = me
	if me == null or not me.alive or game.level == null:
		_path = PackedVector2Array()
		_target = null
		_pad = {}
		_gate = -1
		state = "dead"
		return 0
	_now += delta
	_track_all()
	var nav := _nav()
	if nav == null:
		return 0
	_flight_model(me)
	_think_t -= delta
	if _think_t <= 0.0:
		_think_t = p["think"] * _rng.randf_range(0.8, 1.2)
		_think(me, nav)
	return _act(me, nav, delta)


func _flight_model(me: Node) -> void:
	## what the engine will do to us here: the physics server's own sum of map gravity, wind /
	## water / lava overrides and gravity_scale (curses), the drag, and the hull's thrust and turn
	_g = Vector2(0, game.gravity)
	_damp = 0.0
	if me.authority:
		var st := PhysicsServer2D.body_get_direct_state(me.get_rid())
		if st:
			_g = st.total_gravity
			_damp = st.total_linear_damp
	_turn = me.turn_speed
	_thr = me.thrust_acc
	var pod: Node = game.modes.pod
	_pod_on = pod != null and game.modes.carrier == ship_name
	if _pod_on:
		_thr *= me.mass / (me.mass + pod.mass)        # same engine, more to lift
		_rod = me.position.distance_to(pod.position)


func _mode() -> String:
	return str(game.modes.cfg["mode"])


func _guns() -> bool:
	return _mode() != "race" or bool(game.modes.cfg["guns"])


func _think(me: Node, nav: Nav) -> void:
	var pos: Vector2 = me.position
	_aim_wobble = _rng.randfn(0.0, p["aim_err"])
	_slow = 1.0
	_fight = _guns()
	_end_speed = 0.0
	_static_aim = Vector2.INF
	_static_body = null
	# missile on our tail?
	var threat = null
	var td := INF
	for m in game.missiles_tracking(me.name):
		var d: float = m.position.distance_to(pos)
		if d < td:
			td = d; threat = m
	if threat != _evade_from:
		_evade_from = threat
		_will_evade = threat != null and _rng.randf() < p["evade"]
	_pick_target(me)

	var want := Vector2.INF
	if goal_override.is_valid():
		want = goal_override.call(self)
	if want == Vector2.INF:
		want = _goal_fixed
	var mode := _mode()
	var carrying := _pod_on
	var racing: bool = mode == "race" and game.modes.checkpoints.size() > 0 and game.modes.race_of(ship_name)["finish"] < 0.0
	if want != Vector2.INF:
		state = "goal"
		_pad = {}
		_crate = -1
		_set_dest(want, true)
	elif _will_evade and td < 600.0 and not carrying and not _fuel_low(me, 0.7):   # dry tank: run for the pad
		state = "evade"
	elif _keep_docked(me):
		state = "docked"
	elif carrying and _objective(me, nav):
		pass                                  # can't land with the pod hanging below: straight home
	elif racing and not _fuel_low(me, 1.2) and me.health > 20.0 and _objective(me, nav):
		pass                                  # the race first; only an empty tank stops it
	elif _want_supply(me, nav):
		state = "supply"
	elif _objective(me, nav):
		pass                                  # the mode's job beats a crate
	elif not racing and _want_crate(me):
		state = "crate"
	elif _target != null:
		state = "hunt"
		_hunt(me, nav)
	else:
		state = "patrol"
		if _dest == Vector2.INF or pos.distance_to(_dest) < 80.0:
			var pads: Array = game.level.pads
			var pd: Dictionary = pads[_rng.randi() % pads.size()]
			_set_dest(nav.open_near(pd["pos"] + Vector2(0, -120)), true)
	if state in ["hunt", "patrol"] and _fight:
		_pick_turret(me)

	# stuck (wedged on rock, or hovering against a wall): replan and pop upward for a moment
	if pos.distance_to(_stuck_pos) > 40.0 or me.landed:
		_stuck_pos = pos
		_stuck_t = 0.0
	else:
		_stuck_t += p["think"]
		if _stuck_t > 3.0 and state not in ["docked", "goal", "switch"]:
			_stuck_t = 0.0
			_unstick_t = 0.8
			_path_goal = Vector2.INF

	_replan(pos, nav)
	_check_gates(me, nav)


func _hunt(me: Node, nav: Nav) -> void:
	_pad = {}
	var pos: Vector2 = me.position
	var tp: Vector2 = _target.position
	if pos.distance_to(tp) < p["engage"] * 1.3 and game.line_of_sight(pos, tp):
		# hang back above-ish of the target: bullets drop, and height is safety
		var off: Vector2 = ((pos - tp).normalized() + Vector2(0, -0.9)).normalized() * p["standoff"]
		_set_dest(nav.open_near(tp + off), true)
	else:
		_set_dest(tp, false)


func _objective(me: Node, nav: Nav) -> bool:
	## the mode's job (race rings, the cargo pod); false in Dogfight / Teams
	var modes: Node = game.modes
	var pos: Vector2 = me.position
	match _mode():
		"race":
			var cps: Array = modes.checkpoints
			if cps.is_empty():
				return false
			var r: Dictionary = modes.race_of(ship_name)
			if r["finish"] >= 0.0:
				return false                  # done: free to roam (guns rule still applies)
			state = "race"
			_pad = {}
			var cp: Vector2 = cps[r["next"]]["pos"]
			var nx: Vector2 = cps[(r["next"] + 1) % cps.size()]["pos"]
			# racing line: carry speed through the ring, as much as the next bend allows
			var bend := absf(angle_difference((cp - pos).angle(), (nx - cp).angle()))
			_end_speed = lerpf(p["cruise"] * 1.1, 60.0, clampf(bend / 2.4, 0.0, 1.0))
			_set_dest(nav.open_near(cp), false)
			_fight = _guns() and _target != null and _target.position.distance_to(pos) < 320.0
			return true
		"cargo":
			var pod: Node = modes.pod
			if pod == null:
				return false
			if _pod_on:
				state = "carry"
				_pad = {}
				_slow = 0.85
				_fight = false                # carrier doesn't stop to fight: straight home
				var home: Dictionary = game.level.home_pad(me.slot)
				_set_dest(nav.open_near(home["pos"] - Vector2(0, _rod + 42.0)), true)
				return true
			var who: Node = game.get_ship(modes.carrier) if modes.carrier != "" else null
			if who != null and who.alive:
				if _enemy(who):
					state = "hunt"                # intercept the carrier
					if _target != who:
						_burst_t = 0.0
					_target = who
					_snap_target()
					_hunt(me, nav)
				else:
					state = "escort"              # a team mate has it: fly with them
					_set_dest(nav.open_near(who.position + Vector2(0, -140)), true)
				return true
			# loose pod: go if we're (near enough) the closest one to it
			# (the nearest pilot goes for it; one more of each side races them; the rest hunt)
			var mine: float = pos.distance_to(pod.position)
			var ahead := 0
			for o in game.all_ships():
				if o != me and o.alive and o.position.distance_to(pod.position) < mine - 60.0:
					ahead += 1 if _enemy(o) else 2
			if ahead > 1:
				return false
			# with the pod on we can't land to refuel, so tank up first if the trip home needs it
			# (carrying, ~1 per 24 px of straight line: we hold a higher thrust under the extra weight) and a
			# stop at the fuel pad nearest the pod would get us there with clearly more in the tank
			var trip: float = mine / 24.0 + pod.position.distance_to(game.level.home_pad(me.slot)["pos"]) / 24.0
			var fp := _nearest(_supply_pads("fuel"), pod.position)
			if me.fuel < 15.0 + trip and not fp.is_empty() \
					and me.fuel - mine / 24.0 < 90.0 - pod.position.distance_to(fp["pos"]) / 24.0:
				_fill_up = fp
				return false
			state = "pod"
			_pad = {}
			_crate = -1
			_set_dest(nav.open_near(pod.position + Vector2(0, -42)), true)
			_fight = false                    # a race to the pod: dogfights on the way lose it
			return true
	return false


func _set_dest(d: Vector2, arrive: bool) -> void:
	_dest = d
	_arrive = arrive


func _replan(pos: Vector2, nav: Nav) -> void:
	_path_t -= p["think"]
	if _dest == Vector2.INF:
		_path = PackedVector2Array()
		return
	if _path_goal == Vector2.INF or _path_goal.distance_to(_dest) > 60.0 or _path_t <= 0.0 or _path_i >= _path.size():
		_path = nav.path(pos, _dest)
		_path_i = 0
		_path_goal = _dest
		_path_t = 1.2
	# drop waypoints we have reached, then pull the string to the farthest one we can fly to
	while _path_i < _path.size() - 1 and pos.distance_to(_path[_path_i]) < 36.0:
		_path_i += 1
	var best := _path_i
	for j in range(_path_i + 1, mini(_path.size(), _path_i + 16)):
		if nav.clear(game, pos, _path[j], PROBE + (8.0 if _pod_on else 0.0)) and nav.hazard_free(pos, _path[j]):
			best = j
	_path_i = best
	_wp = _path[_path_i] if _path_i < _path.size() else _dest


# ------------------------------------------------------------------ decisions

func _enemy(s: Node) -> bool:
	if is_enemy.is_valid():
		return is_enemy.call(s)
	return _me == null or not game.modes.same_team(s.slot, _me.slot)   # teams: never a team mate


func _pick_target(me: Node) -> void:
	var best = null
	var best_s := INF
	for s in game.all_ships():
		if s == me or not s.alive or not _enemy(s):
			continue
		var d: float = s.position.distance_to(me.position)
		var sc := d * (0.6 if game.line_of_sight(me.position, s.position) else 1.0)
		if s == _target:
			sc *= 0.75                     # stick with who we were chasing
		if s.name == game.modes.carrier:
			sc *= 0.3                      # cargo: whoever has the pod
		if sc < best_s:
			best_s = sc; best = s
	if best != _target:
		_burst_t = 0.0
	_target = best
	_snap_target()


func _snap_target() -> void:
	if _target != null:
		var tv: Array = _vel_of(_target)
		_snap_pos = _target.position
		_snap_vel = tv[0]
		_snap_acc = tv[1]
		_snap_t = _now


func _pick_turret(me: Node) -> void:
	## a live turret that can see us and is closer than any pilot: shoot it down first
	var pos: Vector2 = me.position
	var tgt_d: float = _target.position.distance_to(pos) if _target != null else INF
	var best := 520.0
	for t in game.level.hazards.turrets:
		var d: float = pos.distance_to(t["pos"])
		if t["alive"] and d < best and d < tgt_d * 0.8 and d < t["range"] \
				and absf(angle_difference(t["normal"].angle(), (pos - t["pos"]).angle())) < 1.5 \
				and _sees(pos, t["pos"], t["body"]):
			best = d
			_static_aim = t["pos"]
			_static_body = t["body"]


func _check_gates(me: Node, nav: Nav) -> void:
	## a closed gate across the next stretch of our path: stop short and shoot its switch
	var hz: Node = game.level.hazards
	var pos: Vector2 = me.position
	if hz.gates.is_empty() or state in ["docked", "goal", "evade"]:
		_gate = -1
		return
	var blocked := -1
	var a := pos
	var run := 0.0
	for j in range(_path_i, mini(_path.size(), _path_i + 40)):
		var b: Vector2 = _path[j]
		for g in hz.gates:
			if hz.gate_closed(g["idx"]) and Geometry2D.segment_intersects_segment(a, b, g["a"], g["b"]) != null:
				blocked = g["idx"]
		run += a.distance_to(b)
		a = b
		if blocked >= 0 or run > 520.0:
			break
	if blocked < 0:
		_gate = -1
		return
	if blocked != _gate:
		_gate = blocked
		_gate_spot = Vector2.INF
	if not _fight and me.ammo <= 0:
		return
	var g: Dictionary = hz.gates[blocked]
	var sw: Vector2 = g["switch"]
	if _gate_spot == Vector2.INF or not _sees(_gate_spot, sw, g["sw_body"]):
		_gate_spot = _switch_spot(pos, sw, g["sw_body"], nav)
	state = "switch"
	_static_aim = sw
	_static_body = g["sw_body"]
	if _gate_spot != Vector2.INF and not (pos.distance_to(sw) < 620.0 and _sees(pos, sw, g["sw_body"])):
		_set_dest(_gate_spot, true)
		_path_goal = Vector2.INF
		_replan(pos, nav)
	elif _gate_spot != Vector2.INF:
		_set_dest(pos, true)                 # we can see it: hover here and shoot


func _switch_spot(from: Vector2, sw: Vector2, body: Object, nav: Nav) -> Vector2:
	## the nearest open cell (to us) that sees the switch from a sensible range
	var best := Vector2.INF
	var bd := INF
	for r in [120.0, 200.0, 300.0, 420.0]:
		for i in 24:
			var c: Vector2 = sw + Vector2.from_angle(TAU * i / 24.0) * r
			if nav.clearance(c) < 40.0 or nav.danger(c) > 0:
				continue
			var d := c.distance_to(from)
			if d < bd and _sees(c, sw, body):
				bd = d; best = c
	return best


func _sees(a: Vector2, b: Vector2, body: Object) -> bool:
	## line of sight to a static target that is itself part of the rock layer
	var hit := _ray(a, b)
	return hit.is_empty() or hit["collider"] == body or hit["position"].distance_to(b) < 18.0


func _supply_pads(svc: String) -> Array:
	return game.level.pads.filter(func(pd): return svc in pd["services"] and (svc != "missiles" or pd["stock"] != 0))


func _nearest(pads: Array, pos: Vector2) -> Dictionary:
	var best: Dictionary = {}
	var bd := INF
	for pd in pads:
		var d: float = pos.distance_to(pd["pos"])
		for o in game.all_ships():           # someone parked there: worth a detour, not a long one
			if o.name != ship_name and o.alive and o.landed and o.position.distance_to(pd["pos"]) < 70.0:
				d += 450.0
		for b in _brains():                  # another robot heading there and closer: let it have it
			if b != self and b.state == "supply" and not b._pad.is_empty() and b._pad["pos"] == pd["pos"] \
					and b._me != null and is_instance_valid(b._me) and b._me.position.distance_to(pd["pos"]) < d:
				d += 450.0
		if d < bd:
			bd = d; best = pd
	return best


func _fuel_low(me: Node, k := 1.0) -> bool:
	## not enough fuel left to reach the nearest fuel pad with a margin (k < 1: cut it finer)
	var fp := _nearest(_supply_pads("fuel"), me.position)
	if fp.is_empty():
		return false
	# burning ~3.5/s at ~110 px/s plus a slow landing (and a detour if that pad is taken)
	return me.fuel < (20.0 + me.position.distance_to(fp["pos"]) / 24.0) * k


func _brains() -> Array:
	return game.bots.values() + game._demo_brains.values()


func _want_supply(me: Node, nav: Nav) -> bool:
	var pos: Vector2 = me.position
	var pd: Dictionary = {}
	var fuel_pad := _nearest(_supply_pads("fuel"), pos)
	if not fuel_pad.is_empty():
		if me.fuel > 96.0 or _mode() != "cargo":
			_fill_up = {}
		if state in ["supply", "docked"] and not _pad.is_empty() and "fuel" in _pad["services"] \
				and me.fuel < 60.0 and pos.distance_to(_pad["pos"]) < 200.0:
			pd = _pad                       # bounced off the deck mid-refuel: settle again, don't wander off
		elif not _fill_up.is_empty() and not _fuel_low(me):
			pd = _fill_up
		elif _fuel_low(me) or me.health < 40.0:
			pd = fuel_pad
			# committed and nearly there: don't swap to a far pad because someone else is coming
			if state == "supply" and not _pad.is_empty() and "fuel" in _pad["services"] \
					and pos.distance_to(_pad["pos"]) < 450.0:
				pd = _pad
	var guns := _guns()
	if pd.is_empty() and me.ammo < 8 and guns:
		pd = _nearest(_supply_pads("ammo"), pos)
	if pd.is_empty() and me.missiles == 0 and guns and (_target == null or _target.position.distance_to(pos) > 700.0):
		pd = _nearest(_supply_pads("missiles"), pos)
	if pd.is_empty() and not _pad.is_empty() and state == "supply":
		pd = _pad                           # keep going to the one we picked
	if pd.is_empty():
		_pad = {}
		return false
	_pad = pd
	_crate = -1
	var above: Vector2 = pd["pos"] + Vector2(0, -60)
	_set_dest(nav.open_near(above), true)
	return true


func _keep_docked(me: Node) -> bool:
	if not me.landed or _pad.is_empty():
		return false
	var svc: Array = _pad["services"]
	var busy := false
	if "fuel" in svc and me.fuel < 97.0: busy = true
	if "repair" in svc and me.health < 97.0: busy = true
	if "ammo" in svc and me.ammo < me.ammo_max and _guns(): busy = true
	if "missiles" in svc and me.missiles < me.missiles_max and _pad["stock"] != 0 and _guns(): busy = true
	if not busy:
		_pad = {}
	return busy


func _want_crate(me: Node) -> bool:
	var pos: Vector2 = me.position
	var best := -1
	var bd := 900.0
	for c in game.level.crates:
		if not c["present"] or not _useful(me, c["kind"]) or game.level.hazards.in_zone("lava", c["pos"]):
			continue
		var d: float = pos.distance_to(c["pos"])
		if d < bd:
			bd = d; best = c["idx"]
	if best < 0:
		_crate = -1
		return false
	if _target != null and _target.position.distance_to(pos) < 350.0 and bd > 250.0:
		return false                        # busy fighting
	_crate = best
	_pad = {}
	_set_dest(game.level.crates[best]["pos"] + Vector2(0, -20), true)
	return true


func _useful(me: Node, kind: String) -> bool:
	match kind:
		"ammo": return me.ammo < me.ammo_max - 10
		"missiles": return me.missiles < me.missiles_max
		"parachute", "shield", "mines", "spread", "laser", "bomb": return me.power == ""
		"mystery": return me.power == "" and me.curse == ""   # a gamble, but robots like surprises
	return false


# ------------------------------------------------------------------ acting every tick

func _act(me: Node, nav: Nav, delta: float) -> int:
	var pos: Vector2 = me.position
	var vel: Vector2 = _vel_of(me)[0]
	var bits := 0
	var cruise: float = p["cruise"] * _slow
	if state == "docked":
		return _power_bits(me, vel, false)
	if state == "dead":
		return 0
	var up := -_g.normalized() if _g.length() > 1.0 else Vector2.UP
	var up_h := up.angle()

	# where to go this tick
	var v_des := Vector2.ZERO
	var avoid := true
	var tilt_max := 1.25 if _g.length() >= 90.0 else 1.9
	if _pod_on:
		tilt_max = 0.9                      # a swinging pod: no wild banking
	var precise := false
	if state == "evade" and _evade_from != null and is_instance_valid(_evade_from):
		var rel: Vector2 = pos - _evade_from.position
		var side := rel.orthogonal().normalized()
		if Engine.get_physics_frames() % 20 == 0:
			_evade_side = 1.0 if _room(pos, side) >= _room(pos, -side) else -1.0
		v_des = side * _evade_side * cruise * 1.4 + rel.normalized() * 40.0
	elif not _pad.is_empty() and state == "supply" and (pos.distance_to(_pad["pos"] + Vector2(0, -60)) < 45.0 \
			or (absf(pos.x - _pad["pos"].x) < 40.0 and pos.y > _pad["pos"].y - 100.0 and pos.y < _pad["pos"].y + 20.0)):
		# final descent onto the pad: slow, upright, centred
		var pp: Vector2 = _pad["pos"]
		var dx := pp.x - pos.x
		if absf(dx) < float(_pad["width"]) * 0.5 - 22.0 and pos.y > pp.y - 45.0:
			dx = -vel.x * 0.5          # over the deck already: just kill the drift and sit down upright
		v_des = Vector2(clampf(dx * 2.0, -35.0, 35.0), clampf((pp.y - 13.0 - pos.y) * 1.1, 14.0, 42.0))
		avoid = false
		tilt_max = 0.3
	elif _wp != Vector2.INF:
		v_des = _follow(pos, nav, cruise)
		if state == "crate" or state == "pod":
			v_des = v_des.limit_length(110.0)
	if _unstick_t > 0.0:
		_unstick_t -= delta
		v_des = up * 110.0 + up.orthogonal() * _rng.randf_range(-60, 60)

	if avoid:
		v_des = _avoid_walls(pos, vel, v_des, cruise)
		v_des = _avoid_things(me, pos, v_des, cruise)
		v_des = _govern(pos, vel, v_des, me)
		if _pod_on:
			v_des = _govern(game.modes.pod.position, vel, v_des, me)

	# steering acceleration -> thrust vector (the engine must also cancel gravity and drag)
	var acc := ((v_des - vel) * 2.4).limit_length(320.0)
	var thrust_vec := acc - _g + vel * _damp
	var want_h := thrust_vec.angle()
	want_h = up_h + clampf(angle_difference(up_h, want_h), -tilt_max, tilt_max)

	# combat: point the nose at the intercept (or a switch / turret) while it is safe to stop flying
	var aiming := false
	var aim_h := 0.0
	var aim_ship := false
	var safe := _safe_to_aim(pos, vel)
	if _fight and _target != null and is_instance_valid(_target) and _target.alive \
			and state in ["hunt", "crate", "patrol", "evade", "race", "pod", "escort"]:
		var tp: Vector2 = _snap_pos + _snap_vel * (_now - _snap_t)
		var d := pos.distance_to(tp)
		if d < p["engage"] and safe and state != "evade" and game.line_of_sight(pos, _target.position):
			aim_h = _lead(pos, vel, tp, _snap_vel, _snap_acc) + _aim_wobble
			aiming = true
			aim_ship = true
		if me.missiles > 0 and _missile_t <= _now and d < 1300.0 and d > 260.0 and game.line_of_sight(pos, _target.position) \
				and not _friend_near(me, _target.position, 170.0) \
				and not _friend_in_line(me, pos, _target.position):   # it would hit, or its blast catch, a team mate
			var nose_now: float = me.rotation - PI / 2.0
			if absf(angle_difference(nose_now, (_target.position - pos).angle())) < 0.55:
				bits |= 16
				_missile_t = _now + p["missile_cd"] * _rng.randf_range(0.8, 1.3)
	if not aiming and _static_aim != Vector2.INF and safe and me.ammo > 0 \
			and pos.distance_to(_static_aim) < 640.0 and _sees(pos, _static_aim, _static_body):
		aim_h = _lead(pos, vel, _static_aim, Vector2.ZERO, Vector2.ZERO) + _aim_wobble * 0.5
		aiming = true
	if aiming:
		want_h = aim_h
		precise = true

	# recovery: heading for rock (or lava) faster than we can brake from here -> nose up, full burn
	# (ray along the velocity, so slopes and walls count too; brake = thrust against the velocity)
	var spd := vel.length()
	var nose: Vector2 = Vector2.UP.rotated(me.rotation)
	var nose_h: float = nose.angle()
	var emergency := false
	if spd > 70.0:
		var u := vel / spd
		var brake_dir := -u * _thr - _g
		var t_turn := absf(angle_difference(nose_h, brake_dir.angle())) / _turn + 0.08
		var reach: float = _stop_dist(u, spd, t_turn) * p["care"] + 12.0
		var hit_d := _dist_dir(pos, u, reach, nav)
		if hit_d < reach:
			emergency = true
			aiming = false
			precise = false
			thrust_vec = brake_dir
			want_h = up_h + clampf(angle_difference(up_h, thrust_vec.angle()), -1.2, 1.2)
			# can't stop in time at all and holding a parachute: open it (no crash damage under it)
			if me.power == "parachute" and hit_d < _stop_dist(u, spd, 0.0) and spd > 120.0:
				bits |= _power_edge(true)
				return bits
	if game.level.hazards.in_zone("lava", pos):
		# in the lava (knocked in, or the path hugged it): nothing matters but getting out, straight up
		emergency = true
		aiming = false
		precise = false
		thrust_vec = Vector2.UP * _thr + Vector2(-vel.x * 0.5, 0.0)
		want_h = up_h + clampf(angle_difference(up_h, thrust_vec.angle()), -0.4, 0.4)

	bits |= _turn_bits(me, want_h + PI / 2.0, 0.035 if precise else 0.1)
	if _verbose:
		dbg = "wp=%s pi=%d/%d vdes=%s thr=%s aim=%s em=%s landed=%s" % [_wp.round(), _path_i, _path.size(), v_des.round(), thrust_vec.round(), aiming, emergency, me.landed]

	# thrust: pulse-width modulate the binary engine to the share of thrust we need along the nose
	var along := thrust_vec.dot(nose)
	var duty := clampf(along / _thr, 0.0, 1.0)
	if absf(angle_difference(nose_h, thrust_vec.angle())) > 1.2 and not aiming:
		duty = 0.0                          # pointing the wrong way: turn first
	if emergency and absf(angle_difference(nose_h, thrust_vec.angle())) < 1.0:
		duty = 1.0
	_duty_acc += duty
	if _duty_acc >= 1.0 and me.fuel > 0.0:
		_duty_acc -= 1.0
		bits |= 4
	_duty_acc = minf(_duty_acc, 1.5)

	if aiming and me.ammo > 0:
		var tgt: Vector2 = _target.position if aim_ship else _static_aim
		var d2 := pos.distance_to(tgt)
		var tol: float = (atan2(14.0 if aim_ship else 10.0, d2) + 0.02) * p["fire_tol"]
		var burst: Array = p["burst"]
		_burst_t = fmod(_burst_t + delta, burst[0] + burst[1])
		var muzzle := pos + nose * 18.0
		var clear: bool = game.line_of_sight(muzzle, tgt) if aim_ship else _sees(muzzle, tgt, _static_body)
		if absf(angle_difference(nose_h, aim_h)) < tol and (_burst_t < burst[0] or not aim_ship) \
				and clear and not _friend_in_line(me, muzzle, tgt) and not _friend_near(me, tgt, 50.0):
			bits |= 8
	if not _guns():
		return bits | _power_bits(me, vel, false)
	return bits | _power_bits(me, vel, aim_ship and aiming)


func _follow(pos: Vector2, nav: Nav, cruise: float) -> Vector2:
	## path following with a target speed per corner (racing line): brake for the bend at the
	## waypoint, carry speed through race rings, and slow down where the tunnel is narrow
	var to := _wp - pos
	var room := to.length()
	if room < 1.0:
		return Vector2.ZERO
	var final := _path_i >= _path.size() - 1
	var dec := maxf(_thr - _g.length(), 80.0) * 0.55   # comfortable braking, px/s^2
	var v_end := 0.0
	if final:
		v_end = 0.0 if _arrive else _end_speed
		room = maxf(room - (6.0 if _arrive else 0.0), 0.0)
	else:
		var nxt: Vector2 = _path[_path_i + 1]
		var bend := absf(angle_difference(to.angle(), (nxt - _wp).angle()))
		v_end = lerpf(cruise, 55.0, clampf(bend / 1.8, 0.0, 1.0))
	var cap := minf(cruise, sqrt(v_end * v_end + 2.0 * dec * room))
	if final and _arrive:
		# stopping: the nose has to swing round first (~0.35 s of coasting): v t + v^2 / 2a <= room
		var tt := 0.35
		cap = minf(cap, -dec * tt + sqrt(dec * dec * tt * tt + 2.0 * dec * room))
	cap = minf(cap, 70.0 + nav.clearance(pos) * 2.0)   # narrow tunnel: slow down
	return to / to.length() * cap


func _stop_dist(u: Vector2, spd: float, t_turn: float) -> float:
	## px needed to stop moving along u at spd: coast while the nose turns, then brake with the
	## engine against the velocity plus whatever gravity (and drag) adds along it
	var a := maxf(_thr - _g.dot(u) * 0.95 + _damp * spd * 0.5, 30.0)
	return spd * t_turn + spd * spd / (2.0 * a) + MARGIN


func _govern(pos: Vector2, vel: Vector2, v_des: Vector2, me: Node) -> Vector2:
	## braking-distance speed limit toward rock in 8 directions: never want to move toward a wall
	## faster than we could still stop before it (turn time counted)
	var nav: Nav = game.level.get_meta("bot_nav")
	var nose_h: float = me.rotation - PI / 2.0
	for i in 8:
		var u := Vector2.from_angle(TAU * i / 8.0)
		var comp := v_des.dot(u)
		if comp < 20.0:
			continue
		var d := _dist_dir(pos, u, LOOK, nav)
		if d >= LOOK:
			continue
		var a: float = maxf(_thr - _g.dot(u) * 0.95, 30.0) / p["care"]
		var t_r: float = absf(angle_difference(nose_h, (-u * _thr - _g).angle())) / _turn * 0.6 + 0.12
		var room := maxf(d - MARGIN - (8.0 if u.y > 0.3 else 0.0), 0.0)
		# largest v with v * t_r + v^2 / 2a <= room
		var vmax: float = a * (-t_r + sqrt(t_r * t_r + 2.0 * room / a))
		if comp > vmax:
			v_des -= u * (comp - vmax)
	return v_des


func _safe_to_aim(pos: Vector2, vel: Vector2) -> bool:
	## stop flying for a moment only if, after a full nose turn plus a think, we can still brake
	var nav: Nav = game.level.get_meta("bot_nav")
	var spd := vel.length()
	if spd > p["cruise"] * 1.35:
		return false
	var fall := maxf(vel.dot(_g.normalized()), 0.0) if _g.length() > 1.0 else 0.0
	if fall > 130.0:
		return false
	var t_aim: float = 0.45 + p["think"]
	var down := _g.normalized() if _g.length() > 1.0 else Vector2.DOWN
	var fall_after := fall + _g.length() * 0.3                 # we keep falling while aiming
	if _dist_dir(pos, down, 320.0, nav) < _stop_dist(down, fall_after, t_aim) * p["care"] + fall * 0.3:
		return false
	if spd > 20.0:
		var u := vel / spd
		if _dist_dir(pos, u, 320.0, nav) < _stop_dist(u, spd, t_aim) * p["care"]:
			return false
	return true


func _avoid_things(me: Node, pos: Vector2, v_des: Vector2, cruise: float) -> Vector2:
	## separation (Reynolds) from other ships, and a wide berth around mines and bouncing bombs
	var vel: Vector2 = _vel_of(me)[0]
	for o in game.all_ships():
		if o == me or not o.alive:
			continue
		# closest approach in the next ~0.8 s (predictive separation): steer apart before a bump
		var off: Vector2 = pos - o.position
		var rv: Vector2 = vel - _vel_of(o)[0]
		var t := clampf(-off.dot(rv) / maxf(rv.length_squared(), 1.0), 0.0, 0.8)
		var at: Vector2 = off + rv * t
		var d := at.length()
		if off.length() < 260.0 and d < 95.0:
			var away := at / d if d > 0.1 else off.normalized().orthogonal()
			v_des += away * cruise * 0.9 * (1.0 - d / 95.0)
	for m in game.arsenal.bodies(["mine", "bomb", "missile"]):
		if m.kind == "mine" and m.shooter_slot == me.slot and m.age < 2.5:
			continue                          # our own fresh mine can't hurt us yet
		if m.kind == "missile" and (m.shooter_slot == me.slot or not game.modes.same_team(m.shooter_slot, me.slot)):
			continue                          # enemy missiles are dodged by "evade"; a team mate's blasts us too
		var off: Vector2 = pos - m.position
		var d := off.length()
		var r := 170.0 if m.kind == "mine" else 230.0
		if d < r and d > 0.1:
			v_des += off / d * cruise * 1.2 * (1.0 - d / r)
	return v_des


func _friend_in_line(me: Node, from: Vector2, to: Vector2) -> bool:
	## teams: a team mate in the corridor a burst would fly through (past the target too, for misses),
	## now or where it drifts in the next ~0.8 s -> hold fire
	if _mode() != "teams" and not is_enemy.is_valid():
		return false
	var far := to + (to - from).normalized() * 250.0
	for o in game.all_ships():
		if o == me or not o.alive or _enemy(o):
			continue
		for t in [0.0, 0.4, 0.8]:
			var at: Vector2 = o.position + o.linear_velocity * t
			if at.distance_to(Geometry2D.get_closest_point_to_segment(at, from, far)) < 55.0:
				return true
	return false


func _friend_in_fan(me: Node, pos: Vector2, nose: Vector2, reach := 600.0) -> bool:
	## spread pellets fan out (and the nose keeps turning while a laser charges): no team mate
	## anywhere ahead inside the fan, plus a margin
	if _mode() != "teams" and not is_enemy.is_valid():
		return false
	for o in game.all_ships():
		if o != me and o.alive and not _enemy(o):
			var rel: Vector2 = o.position - pos
			if rel.length() < reach and absf(angle_difference(nose.angle(), rel.angle())) < ArsenalScript.SPREAD_FAN * 0.5 + 0.25:
				return true
	return false


func _friend_near(me: Node, at: Vector2, r: float) -> bool:
	## teams: a team mate within r px of a spot we'd shoot or blast (or of us, for mines)
	if _mode() != "teams" and not is_enemy.is_valid():
		return false
	for o in game.all_ships():
		if o != me and o.alive and not _enemy(o) and o.position.distance_to(at) < r:
			return true
	return false


func _power_edge(want: bool) -> int:
	## the power button acts on the press: release it between uses
	var b := want and not _pw_last
	_pw_last = b
	return ShipScript.BIT_POWER if b else 0


func _power_bits(me: Node, vel: Vector2, aim_ship: bool) -> int:
	return _power_edge(_want_power(me, vel, aim_ship))


func _want_power(me: Node, vel: Vector2, aim_ship: bool) -> bool:
	var pos: Vector2 = me.position
	var tgt_ok: bool = _target != null and is_instance_valid(_target) and _target.alive
	var d: float = _target.position.distance_to(pos) if tgt_ok else INF
	match me.power:
		"parachute":
			if (me.fuel < 2.0 and vel.y > 80.0) or (me.health < 25.0 and vel.y > 150.0):
				return true
		"shield":
			if _evade_from != null and is_instance_valid(_evade_from) and _evade_from.position.distance_to(pos) < 230.0:
				return true
			if p["smart_power"] and me.health < 30.0 and tgt_ok and d < 380.0:
				return true
			if not p["smart_power"] and me.health < 50.0:
				return true
			if _pod_on and tgt_ok and d < 300.0:
				return true                       # protect the delivery
		"laser", "spread", "bomb", "mines":
			if _special_t > _now:
				return false
			var go := _want_special(me, pos, vel, aim_ship, tgt_ok, d)
			# blasts and pellets don't care whose side you're on (friendly fire on)
			if go and me.power != "laser" and (_friend_near(me, _target.position if tgt_ok else pos, 190.0) \
					or (me.power == "mines" and _friend_near(me, pos, 360.0))):
				go = false
			if go:
				_special_t = _now + ShipScript.SPECIAL_CD + 0.25
			return go
	return false


func _want_special(me: Node, pos: Vector2, vel: Vector2, aim_ship: bool, tgt_ok: bool, d: float) -> bool:
	var nose: Vector2 = Vector2.UP.rotated(me.rotation)
	match me.power:
		"laser":
			# instant beam: fire when it would hit an enemy right now (the engine's own ray)
			if tgt_ok and d < ArsenalScript.LASER_RANGE * 0.8:
				var hit: Dictionary = game.arsenal.laser_ray(pos + nose * 14.0, nose, me)
				var c: Object = hit.get("collider")
				return c != null and c.has_method("damage") and c.get("slot") != null and _enemy(c) \
						and not _friend_in_fan(me, pos, nose, ArsenalScript.LASER_RANGE)
		"spread":
			if aim_ship and d < 300.0 and not _friend_in_fan(me, pos, nose):
				return absf(angle_difference(nose.angle(), (_target.position - pos).angle())) < 0.3
		"bomb":
			# lob it at someone below us (it bounces, so close enough is good enough)
			if tgt_ok and d > 150.0 and d < 480.0 and _target.position.y > pos.y + 40.0 \
					and game.line_of_sight(pos, _target.position):
				return absf(angle_difference(nose.angle(), (_target.position - pos).angle())) < 0.8
		"mines":
			# chased: an enemy close behind us, closing in (or racing on our tail)
			var spd := vel.length()
			if spd < 40.0:
				return false
			for o in game.all_ships():
				if o == me or not o.alive or not _enemy(o):
					continue
				var rel: Vector2 = o.position - pos
				var dist := rel.length()
				if dist < 340.0 and dist > 60.0 and rel.dot(vel / spd) < -0.5 * dist:
					var ov: Vector2 = _vel_of(o)[0]
					if (ov - vel).dot(-rel / dist) > 10.0:
						return true
	return false


func _turn_bits(me: Node, want_rot: float, tol: float) -> int:
	## Rotation is "set angular velocity while held, then damp". Predict where the nose stops:
	## released now it coasts ~w*COAST; holding a turn one more tick it ends one step + a full coast
	## further. Small corrections from rest overshoot, so wind the other way first, then flick back.
	var rot: float = me.rotation
	var w: float = me.angular_velocity if me.authority else 0.0
	var full := _turn / 60.0 + _turn * COAST
	var e_none := angle_difference(rot + w * COAST, want_rot)
	var bits := 0
	if absf(e_none) < tol:
		return 0
	# already swinging the right way and holding on would overshoot: let it coast, fix it after
	if e_none > 0.0 and w > 1.0 and angle_difference(rot + full, want_rot) < -tol:
		return 0
	if e_none < 0.0 and w < -1.0 and angle_difference(rot - full, want_rot) > tol:
		return 0
	if e_none > 0.0:
		bits = 2 if angle_difference(rot + full, want_rot) > -tol else 1
	else:
		bits = 1 if angle_difference(rot - full, want_rot) < tol else 2
	if me.curse == "reverse" and p["smart_power"]:
		bits = 3 - bits                     # backwards steering crate: clever robots just swap hands
	return bits


func _lead(pos: Vector2, vel: Vector2, tp: Vector2, tv: Vector2, ta: Vector2) -> float:
	## heading that makes a bullet (inherits our velocity, falls with gravity) meet the target
	var gv := _g
	var k: float = p["lead"]
	var rel := tp - pos
	var rv := (tv - vel) * k
	var ra := (ta * k - gv)               # target accel (often ~gravity) minus the bullet's gravity
	var t := rel.length() / bullet_speed
	var r := rel
	for i in 5:
		r = rel + rv * t + ra * (0.5 * t * t)
		t = r.length() / bullet_speed
	return r.angle()


func _avoid_walls(pos: Vector2, vel: Vector2, v_des: Vector2, cruise: float) -> Vector2:
	## Reynolds-style feelers along our motion: push away from rock we are about to meet,
	## harder the closer it is, and never keep heading into it
	var spd := vel.length()
	var dir := vel / spd if spd > 25.0 else (v_des.normalized() if v_des.length() > 1.0 else Vector2.DOWN)
	var look := 34.0 + spd * 0.45 + spd * spd / 500.0
	for a in [0.0, -0.6, 0.6]:
		var l: float = look * (1.0 if a == 0.0 else 0.65)
		var hit := _ray(pos, pos + dir.rotated(a) * l)
		if hit.is_empty():
			continue
		var n: Vector2 = hit["normal"]
		var f := 1.0 - pos.distance_to(hit["position"]) / l
		var into := v_des.dot(-n)
		if into > 0.0:
			v_des += n * into                 # strip the part that points into the wall
		v_des += n * cruise * f * 0.9
	return v_des


func _dist_dir(pos: Vector2, u: Vector2, l: float, nav: Nav) -> float:
	## px to rock (or a lava surface) along u, l if nothing
	var hit := _ray(pos, pos + u * l)
	var d := l if hit.is_empty() else pos.distance_to(hit["position"])
	if nav != null and nav.has_lava:
		d = minf(d, nav.lava_along(pos, u, d))
	return d


func _room(pos: Vector2, dir: Vector2) -> float:
	var hit := _ray(pos, pos + dir * 220.0)
	return 220.0 if hit.is_empty() else pos.distance_to(hit["position"])


func _ray(a: Vector2, b: Vector2) -> Dictionary:
	var q := PhysicsRayQueryParameters2D.create(a, b, 1)   # terrain only
	return game.world.get_world_2d().direct_space_state.intersect_ray(q)


# ------------------------------------------------------------------ velocity estimates

func _track_all() -> void:
	## clients see other ships kinematic (no linear_velocity): estimate from motion
	for s in game.all_ships():
		if s.authority:
			continue
		var e: Array = _vel.get(s.name, [s.position, Vector2.ZERO, Vector2.ZERO])
		var dt := 1.0 / 60.0
		var v: Vector2 = (s.position - e[0]) / dt
		if v.length() > 1500.0:
			v = e[1]                          # respawn teleport
		var nv: Vector2 = e[1].lerp(v, 0.2)
		var na: Vector2 = e[2].lerp((nv - e[1]) / dt, 0.1)
		_vel[s.name] = [s.position, nv, na]


func _vel_of(s: Node) -> Array:
	if s.authority:
		var gacc: Vector2 = Vector2.ZERO if s.landed else Vector2(0, game.gravity) * s.gravity_scale
		if s.thrusting:
			gacc += Vector2.UP.rotated(s.rotation) * s.thrust_acc
		return [s.linear_velocity, gacc]
	var e: Array = _vel.get(s.name, [s.position, Vector2.ZERO, Vector2.ZERO])
	return [e[1], e[2]]


# ------------------------------------------------------------------ navigation grid

func _nav() -> Nav:
	var lv: Node = game.level
	var changed: int = lv.get_meta("bot_nav_changed", -1)   # msec stamp of the last carve (game.gd)
	if lv.has_meta("bot_nav"):
		var old: Nav = lv.get_meta("bot_nav")
		# rebuild once the rock has settled for a second after a blast, not on every carve
		if changed <= old.built_at or Time.get_ticks_msec() - changed < 1000:
			return old
	var n := Nav.new()
	n.built_at = Time.get_ticks_msec()
	if not n.build(lv, game.world.get_world_2d().direct_space_state):
		return null                           # terrain not in the physics space yet: next tick
	lv.set_meta("bot_nav", n)                 # one grid per level, shared by every bot
	return n


class Nav:
	## AStarGrid2D over the map; a cell is open when its distance to rock (chamfer distance
	## transform of a point-query rock mask) leaves room for the ship. Built once per level.
	## Cost field on top (weight_scale): near rock, lava (and the air just above it), a turret's
	## field of fire, gate bars. Gates count as open air (they open), so paths can use them.
	const CELL := 16.0
	const CLEAR := 19.0        # px from cell centre to rock a ship needs
	const SOFT := 70.0         # px: closer than this to rock costs extra, paths stay mid-tunnel
	const EDGE := 36.0         # px: keep off the map border (flying off it kills)
	const LAVA_COST := 60.0    # weight inside lava
	const LAVA_NEAR := 4       # cells around lava that also cost (and the string puller avoids)
	const NEAR_COST := 10.0
	const TURRET_COST := 2.5   # in a live turret's sights
	const GATE_COST := 12.0    # through a gate bar (it may be shut when we get there)

	var astar := AStarGrid2D.new()
	var built_at := 0
	var w := 0
	var h := 0
	var dist := PackedFloat32Array()   # px to the nearest rock cell, per cell
	var hazard := PackedByteArray()    # 0 none, 1 near lava, 2 lava
	var has_lava := false
	var _probe := CircleShape2D.new()

	func build(lv: Node, space: PhysicsDirectSpaceState2D) -> bool:
		w = ceili(lv.size.x / CELL)
		h = ceili(lv.size.y / CELL)
		var rock := PackedByteArray()
		rock.resize(w * h)
		var hz: Node = lv.hazards
		var q := PhysicsPointQueryParameters2D.new()
		q.collision_mask = 1
		var skip: Array[RID] = []
		for g in hz.gates:                    # gate bars open and shut: not rock for planning
			skip.append(g["body"].get_rid())
		q.exclude = skip
		var n_rock := 0
		for y in h:
			for x in w:
				q.position = Vector2((x + 0.5) * CELL, (y + 0.5) * CELL)
				if not space.intersect_point(q, 1).is_empty():
					rock[y * w + x] = 1
					n_rock += 1
		if n_rock == 0 and not lv.solid_polys().is_empty():
			return false
		# two-pass chamfer distance transform (Borgefors 3-4 style, in cells)
		dist.resize(w * h)
		var big := 1e9
		for i in w * h:
			dist[i] = 0.0 if rock[i] else big
		var D := 1.4142
		for y in h:
			for x in w:
				var i := y * w + x
				var d := dist[i]
				if x > 0: d = minf(d, dist[i - 1] + 1.0)
				if y > 0:
					d = minf(d, dist[i - w] + 1.0)
					if x > 0: d = minf(d, dist[i - w - 1] + D)
					if x < w - 1: d = minf(d, dist[i - w + 1] + D)
				dist[i] = d
		for y in range(h - 1, -1, -1):
			for x in range(w - 1, -1, -1):
				var i := y * w + x
				var d := dist[i]
				if x < w - 1: d = minf(d, dist[i + 1] + 1.0)
				if y < h - 1:
					d = minf(d, dist[i + w] + 1.0)
					if x < w - 1: d = minf(d, dist[i + w + 1] + D)
					if x > 0: d = minf(d, dist[i + w - 1] + D)
				dist[i] = d
		_hazards(lv, hz, space)
		astar.region = Rect2i(0, 0, w, h)
		astar.cell_size = Vector2(CELL, CELL)
		astar.offset = Vector2(CELL, CELL) / 2.0
		astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
		astar.update()
		var extra := _extra_costs(hz, space)
		for y in h:
			for x in w:
				var i := y * w + x
				var c := Vector2i(x, y)
				var px := dist[i] * CELL - CELL * 0.5        # to the rock's surface, roughly
				dist[i] = px
				var cx := (x + 0.5) * CELL
				var cy := (y + 0.5) * CELL
				var edge := minf(minf(cx, lv.size.x - cx), minf(cy, lv.size.y - cy))
				if px < CLEAR or edge < EDGE:
					astar.set_point_solid(c, true)
					continue
				var wt := 1.0
				if px < SOFT:
					wt += 3.0 * (SOFT - px) / SOFT
				wt += extra[i]
				if hazard[i] == 2:
					wt += LAVA_COST
				elif hazard[i] == 1:
					wt += NEAR_COST
				if wt > 1.0:
					astar.set_point_weight_scale(c, wt)
		_probe.radius = 13.0
		return true

	func _hazards(lv: Node, hz: Node, _space: PhysicsDirectSpaceState2D) -> void:
		hazard.resize(w * h)
		hazard.fill(0)
		for z in hz.zones:
			if z["kind"] != "lava":
				continue
			has_lava = true
			var poly: PackedVector2Array = z["poly"]
			var r := Rect2(poly[0], Vector2.ZERO)
			for pt in poly:
				r = r.expand(pt)
			var x0 := clampi(int(r.position.x / CELL) - LAVA_NEAR, 0, w - 1)
			var x1 := clampi(int(r.end.x / CELL) + LAVA_NEAR, 0, w - 1)
			var y0 := clampi(int(r.position.y / CELL) - LAVA_NEAR, 0, h - 1)
			var y1 := clampi(int(r.end.y / CELL) + LAVA_NEAR, 0, h - 1)
			for y in range(y0, y1 + 1):
				for x in range(x0, x1 + 1):
					if Geometry2D.is_point_in_polygon(Vector2((x + 0.5) * CELL, (y + 0.5) * CELL), poly):
						hazard[y * w + x] = 2
			for y in range(y0, y1 + 1):          # the air around it (mostly above: what you fall into)
				for x in range(x0, x1 + 1):
					if hazard[y * w + x] != 2:
						continue
					for dy in range(-LAVA_NEAR, 2):
						for dx in range(-2, 3):
							var xx := x + dx
							var yy := y + dy
							if xx >= 0 and yy >= 0 and xx < w and yy < h and hazard[yy * w + xx] == 0:
								hazard[yy * w + xx] = 1

	func _extra_costs(hz: Node, space: PhysicsDirectSpaceState2D) -> PackedFloat32Array:
		var extra := PackedFloat32Array()
		extra.resize(w * h)
		extra.fill(0.0)
		for t in hz.turrets:                    # a turret's field of fire: ray per cell (once)
			var tp: Vector2 = t["pos"]
			var muzzle: Vector2 = tp + t["normal"] * 24.0
			var rr: float = t["range"]
			var n := ceili(rr / CELL)
			var c0 := cell_of(tp)
			for dy in range(-n, n + 1, 2):         # every other cell, then fill the 2x2 block
				for dx in range(-n, n + 1, 2):
					var c := c0 + Vector2i(dx, dy)
					if c.x < 0 or c.y < 0 or c.x >= w - 1 or c.y >= h - 1:
						continue
					var at := Vector2((c.x + 0.5) * CELL, (c.y + 0.5) * CELL)
					var to := at - tp
					if to.length() > rr or absf(angle_difference(t["normal"].angle(), to.angle())) > 1.4:
						continue
					var q := PhysicsRayQueryParameters2D.create(muzzle, at, 1, [t["body"].get_rid()])
					if space.intersect_ray(q).is_empty():
						for oy in 2:
							for ox in 2:
								extra[(c.y + oy) * w + c.x + ox] += TURRET_COST
		for g in hz.gates:
			var a: Vector2 = g["a"]
			var b: Vector2 = g["b"]
			var steps := ceili(a.distance_to(b) / (CELL * 0.5))
			for i in steps + 1:
				var c := cell_of(a.lerp(b, float(i) / steps))
				for oy in range(-1, 2):
					for ox in range(-1, 2):
						var cc := c + Vector2i(ox, oy)
						if cc.x >= 0 and cc.y >= 0 and cc.x < w and cc.y < h:
							extra[cc.y * w + cc.x] = maxf(extra[cc.y * w + cc.x], GATE_COST)
		return extra

	func cell_of(pos: Vector2) -> Vector2i:
		return Vector2i(clampi(int(pos.x / CELL), 0, w - 1), clampi(int(pos.y / CELL), 0, h - 1))

	func danger(pos: Vector2) -> int:
		var c := cell_of(pos)
		return hazard[c.y * w + c.x]

	func lava_along(pos: Vector2, u: Vector2, l: float) -> float:
		## px along u to the first lava cell (l if none)
		var s := 0.0
		while s < l:
			if danger(pos + u * s) == 2:
				return s
			s += CELL * 0.75
		return l

	func hazard_free(a: Vector2, b: Vector2) -> bool:
		## the straight line from a to b doesn't cross lava or the air just above it
		## (unless we're already there: then any way out will do)
		if not has_lava or danger(a) > 0:
			return true
		var n := ceili(a.distance_to(b) / (CELL * 0.75))
		for i in range(1, n + 1):
			if danger(a.lerp(b, float(i) / n)) > 0:
				return false
		return true

	func open_cell(pos: Vector2) -> Vector2i:
		## nearest open cell (spiral search), so starts on pads / goals inside rock still route
		var c := cell_of(pos)
		if not astar.is_point_solid(c):
			return c
		for r in range(1, 14):
			var best := Vector2i(-1, -1)
			var bd := INF
			for dy in range(-r, r + 1):
				for dx in range(-r, r + 1):
					if maxi(absi(dx), absi(dy)) != r:
						continue
					var cc := c + Vector2i(dx, dy)
					if astar.is_in_boundsv(cc) and not astar.is_point_solid(cc):
						var d := Vector2(dx, dy).length_squared()
						if d < bd:
							bd = d; best = cc
			if best.x >= 0:
				return best
		return c

	func open_near(pos: Vector2) -> Vector2:
		var c := open_cell(pos)
		if c == cell_of(pos):
			return pos
		return astar.get_point_position(c)

	func clearance(pos: Vector2) -> float:
		var c := cell_of(pos)
		return dist[c.y * w + c.x]

	func path(from: Vector2, to: Vector2) -> PackedVector2Array:
		var a := open_cell(from)
		var b := open_cell(to)
		var pts := astar.get_point_path(a, b, true)
		if pts.size() > 0 and b == cell_of(to):
			pts[pts.size() - 1] = to              # end exactly on the goal when it is open
		if pts.is_empty():
			pts.append(to)
		return pts

	func clear(game: Node, a: Vector2, b: Vector2, r: float) -> bool:
		## can a ship-sized circle slide from a to b without touching rock (engine shape cast)
		_probe.radius = r
		var q := PhysicsShapeQueryParameters2D.new()
		q.shape = _probe
		q.transform = Transform2D(0.0, a)
		q.motion = b - a
		q.collision_mask = 1
		var res: PackedFloat32Array = game.world.get_world_2d().direct_space_state.cast_motion(q)
		return res.size() > 0 and res[0] >= 1.0
