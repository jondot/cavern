extends RefCounted
## A computer pilot ("bot"). Each physics tick it reads the world and returns the same six
## input bits a human sends (1 left, 2 right, 4 thrust, 8 fire, 16 missile, 32 power), so a bot
## ship is an ordinary ship: netplay, scoring, HUD and minimap need nothing special.
## game.gd owns one brain per bot ship (and per --demo ship) and calls `tick()`.
##
## Prior art this is built from:
##  - Steering behaviours (seek / arrive / wall avoidance by short feeler rays), C. Reynolds,
##    "Steering Behaviors For Autonomous Characters" (red3d.com/cwr/steer/): the bot always
##    works out a *desired velocity*; steering = desired - current.
##  - Lunar-lander / thrust autopilots (e.g. hackaday.com/2024/08/16/lunar-lander-game-asks-you-
##    to-write-a-simple-autopilot, phaser.io/packs/thrust-craft.md): with one nose-mounted
##    engine you turn the steering acceleration (minus gravity) into "which way to point" and
##    "how hard to push"; binary thrust is pulse-width modulated (sigma-delta) to get partial thrust.
##    Rotation here is set-velocity-then-damped, so the turn controller predicts where the nose
##    will coast to and "winds away" for small corrections (see _turn_bits).
##  - Phaser's cave-flyer pack notes ray-only steering bounces around tight caves, so paths come
##    from a grid planner: Godot's AStarGrid2D over cells whose clearance (a chamfer distance
##    transform of the rock) is wider than the ship, with weights that keep paths mid-tunnel,
##    plus line-of-sight string pulling (shape casts) to cut corners (Red Blob Games' A* pages).
##  - Lead aiming: the standard intercept quadratic (gamedev.net "Shooting At Stuff", Unreal wiki
##    "Projectile Aiming") solved by fixed-point iteration so gravity on bullet and target and
##    the shooter's inherited velocity are included: R(t) = r + (vT - vS) t + (aT - g) t^2 / 2,
##    |R(t)| = v_bullet t.
##  - Missile evasion: our missiles use proportional navigation with a gimbal limit and need
##    line of sight; the classic counter is to fly across the line of sight (beam / break turn),
##    which maximises the LOS rate the seeker has to follow (fighter-evasion literature, e.g.
##    web.itu.edu.tr/altilar/papers/SCSC2009.pdf), and to pop the shield when it gets close.
##
## API for game modes (all optional):
##   brain.set_goal(pos) / brain.clear_goal()   fly to a point and hover there
##   brain.goal_override = func(brain) -> Vector2   called every think; Vector2.INF = no override
##   brain.is_enemy = func(ship) -> bool          who to shoot (teams); default: every other ship
##   brain.state                                    what it is doing (read-only, for HUD / tests)

const ShipScript := preload("res://scripts/ship.gd")

const NAMES := ["Robo Rex", "Beep Bop", "Zippy", "Captain Bolt", "Sparky", "Dot Drone",
	"Whirly", "Gizmo", "Turbo Tess", "Pip", "Boing", "Nova"]
const LEVEL_IDS := ["easy", "normal", "hard"]

## think = reaction time (s) between decisions / target snapshots; aim_err = rad of aim wobble;
## lead = how much of the intercept it works out; burst = [s firing, s pausing]; engage = px it
## starts shooting from; evade = chance to dodge a missile; cruise = px/s it likes to fly
const LEVELS := {
	"easy":   {"think": 0.5, "aim_err": 0.22, "lead": 0.35, "fire_tol": 2.5, "burst": [0.45, 1.6],
		"missile_cd": 14.0, "cruise": 120.0, "engage": 420.0, "evade": 0.0, "standoff": 330.0, "smart_power": false},
	"normal": {"think": 0.22, "aim_err": 0.07, "lead": 0.85, "fire_tol": 1.4, "burst": [0.8, 0.6],
		"missile_cd": 6.0, "cruise": 170.0, "engage": 600.0, "evade": 0.6, "standoff": 280.0, "smart_power": true},
	"hard":   {"think": 0.1, "aim_err": 0.02, "lead": 1.0, "fire_tol": 1.0, "burst": [2.0, 0.15],
		"missile_cd": 2.5, "cruise": 220.0, "engage": 760.0, "evade": 1.0, "standoff": 240.0, "smart_power": true},
}

const TURN_STEP := ShipScript.ROT_SPEED / 60.0   # rad the nose moves per tick while a turn is held
const COAST := 0.16                               # s: released at full rate, the nose coasts ~0.62 rad
const PROBE := 13.0                               # px radius of the shape cast used for "can I fly there"

var game: Node
var bullet_speed := 640.0         # game.gd sets its BULLET_SPEED
var ship_name := ""
var level_id := "normal"
var p: Dictionary
var state := "idle"
var goal_override: Callable
var is_enemy: Callable

var _goal_fixed := Vector2.INF
var _think_t := 0.0
var _path := PackedVector2Array()
var _path_i := 0
var _path_goal := Vector2.INF
var _path_t := 0.0
var _wp := Vector2.INF
var _dest := Vector2.INF          # where this think wants to end up
var _arrive := true
var _pad: Dictionary = {}         # pad we are going to land on
var _crate := -1
var _target = null                # ship we hunt (untyped: may be freed)
var _snap_pos := Vector2.ZERO
var _snap_vel := Vector2.ZERO
var _snap_acc := Vector2.ZERO
var _snap_t := 0.0
var _aim_wobble := 0.0
var _burst_t := 0.0
var _missile_t := 0.0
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
	if me == null or not me.alive or game.level == null:
		_path = PackedVector2Array()
		_target = null
		_pad = {}
		state = "dead"
		return 0
	_now += delta
	_track_all()
	var nav := _nav()
	if nav == null:
		return 0
	_think_t -= delta
	if _think_t <= 0.0:
		_think_t = p["think"] * _rng.randf_range(0.8, 1.2)
		_think(me, nav)
	return _act(me, nav, delta)


func _think(me: Node, nav: Nav) -> void:
	var pos: Vector2 = me.position
	_aim_wobble = _rng.randfn(0.0, p["aim_err"])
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
	if want != Vector2.INF:
		state = "goal"
		_pad = {}
		_crate = -1
		_set_dest(want, true)
	elif _will_evade and td < 600.0:
		state = "evade"
	elif _keep_docked(me):
		state = "docked"
	elif _want_supply(me, nav):
		state = "supply"
	elif _want_crate(me):
		state = "crate"
	elif _target != null:
		state = "hunt"
		_pad = {}
		var tp: Vector2 = _target.position
		if pos.distance_to(tp) < p["engage"] * 1.3 and game.line_of_sight(pos, tp):
			# hang back above-ish of the target: bullets drop, and height is safety
			var off: Vector2 = ((pos - tp).normalized() + Vector2(0, -0.9)).normalized() * p["standoff"]
			_set_dest(nav.open_near(tp + off), true)
		else:
			_set_dest(tp, false)
	else:
		state = "patrol"
		if _dest == Vector2.INF or pos.distance_to(_dest) < 80.0:
			var pads: Array = game.level.pads
			var pd: Dictionary = pads[_rng.randi() % pads.size()]
			_set_dest(nav.open_near(pd["pos"] + Vector2(0, -120)), true)

	# stuck (wedged on rock, or hovering against a wall): replan and pop upward for a moment
	if pos.distance_to(_stuck_pos) > 40.0 or me.landed:
		_stuck_pos = pos
		_stuck_t = 0.0
	else:
		_stuck_t += p["think"]
		if _stuck_t > 3.0 and state not in ["docked", "goal"]:
			_stuck_t = 0.0
			_unstick_t = 0.8
			_path_goal = Vector2.INF

	_replan(pos, nav)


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
		if nav.clear(game, pos, _path[j], PROBE):
			best = j
	_path_i = best
	_wp = _path[_path_i] if _path_i < _path.size() else _dest


# ------------------------------------------------------------------ decisions

func _enemy(s: Node) -> bool:
	if is_enemy.is_valid():
		return is_enemy.call(s)
	return true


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
		if sc < best_s:
			best_s = sc; best = s
	if best != _target:
		_burst_t = 0.0
	_target = best
	if _target != null:
		var tv: Array = _vel_of(_target)
		_snap_pos = _target.position
		_snap_vel = tv[0]
		_snap_acc = tv[1]
		_snap_t = _now


func _supply_pads(svc: String) -> Array:
	return game.level.pads.filter(func(pd): return svc in pd["services"] and (svc != "missiles" or pd["stock"] != 0))


func _nearest(pads: Array, pos: Vector2) -> Dictionary:
	var best: Dictionary = {}
	var bd := INF
	for pd in pads:
		var d: float = pos.distance_to(pd["pos"])
		for o in game.all_ships():           # someone parked there: only as a last resort
			if o.name != ship_name and o.alive and o.position.distance_to(pd["pos"]) < 70.0:
				d += 100000.0
		if d < bd:
			bd = d; best = pd
	return best


func _want_supply(me: Node, nav: Nav) -> bool:
	var pos: Vector2 = me.position
	var pd: Dictionary = {}
	var fuel_pad := _nearest(_supply_pads("fuel"), pos)
	if not fuel_pad.is_empty():
		var far: float = pos.distance_to(fuel_pad["pos"])
		if me.fuel < 22.0 + far / 45.0 or me.health < 40.0:
			pd = fuel_pad
	if pd.is_empty() and me.ammo < 8:
		pd = _nearest(_supply_pads("ammo"), pos)
	if pd.is_empty() and me.missiles == 0 and (_target == null or _target.position.distance_to(pos) > 700.0):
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
	if "ammo" in svc and me.ammo < ShipScript.AMMO_MAX: busy = true
	if "missiles" in svc and me.missiles < ShipScript.MISSILES_MAX and _pad["stock"] != 0: busy = true
	if not busy:
		_pad = {}
	return busy


func _want_crate(me: Node) -> bool:
	var pos: Vector2 = me.position
	var best := -1
	var bd := 900.0
	for c in game.level.crates:
		if not c["present"] or not _useful(me, c["kind"]):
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
		"ammo": return me.ammo < ShipScript.AMMO_MAX - 10
		"missiles": return me.missiles < ShipScript.MISSILES_MAX
		"parachute", "shield": return me.power == ""
	return false


# ------------------------------------------------------------------ acting every tick

func _act(me: Node, nav: Nav, delta: float) -> int:
	var pos: Vector2 = me.position
	var vel: Vector2 = _vel_of(me)[0]
	var g: float = game.gravity
	var bits := 0
	var cruise: float = p["cruise"]
	if state == "docked":
		return _power_bits(me, vel)
	if state == "dead":
		return 0

	# where to go this tick
	var v_des := Vector2.ZERO
	var avoid := true
	var tilt_max := 1.25 if g >= 90.0 else 1.9
	var precise := false
	if state == "evade" and _evade_from != null and is_instance_valid(_evade_from):
		var rel: Vector2 = pos - _evade_from.position
		var side := rel.orthogonal().normalized()
		if Engine.get_physics_frames() % 20 == 0:
			_evade_side = 1.0 if _room(pos, side) >= _room(pos, -side) else -1.0
		v_des = side * _evade_side * cruise * 1.4 + rel.normalized() * 40.0
	elif not _pad.is_empty() and state == "supply" and pos.distance_to(_pad["pos"] + Vector2(0, -60)) < 45.0:
		# final descent onto the pad: slow, upright, centred
		var pp: Vector2 = _pad["pos"]
		v_des = Vector2(clampf((pp.x - pos.x) * 2.0, -35.0, 35.0), clampf((pp.y - 13.0 - pos.y) * 1.1, 14.0, 42.0))
		avoid = false
		tilt_max = 0.3
	elif _wp != Vector2.INF:
		var to := _wp - pos
		var final := _path_i >= _path.size() - 1
		var room := to.length()
		var cap := cruise
		if final and _arrive:
			cap = minf(cruise, sqrt(2.0 * 120.0 * maxf(room - 6.0, 0.0)))
		else:
			cap = minf(cruise, maxf(60.0, sqrt(2.0 * 160.0 * room)))
		v_des = to.normalized() * cap if room > 1.0 else Vector2.ZERO
		if state == "crate":
			v_des = v_des.limit_length(110.0)
	if _unstick_t > 0.0:
		_unstick_t -= delta
		v_des = Vector2(_rng.randf_range(-60, 60), -110.0)

	if avoid:
		v_des = _avoid_walls(pos, vel, v_des, cruise)

	# steering acceleration -> thrust vector (gravity is what the engine must also cancel)
	var acc := ((v_des - vel) * 2.4).limit_length(320.0)
	var thrust_vec := acc - Vector2(0, g)
	var want_h := thrust_vec.angle()
	want_h = -PI / 2.0 + clampf(angle_difference(-PI / 2.0, want_h), -tilt_max, tilt_max)

	# combat: point the nose at the intercept while it is safe to stop flying for a moment
	var aiming := false
	var aim_h := 0.0
	if _target != null and is_instance_valid(_target) and _target.alive and state in ["hunt", "crate", "patrol", "evade"]:
		var tp: Vector2 = _snap_pos + _snap_vel * (_now - _snap_t)
		var d := pos.distance_to(tp)
		# safe to stop flying = we can still brake before the rock under / ahead of us
		var fall := maxf(vel.y, 0.0)
		var safe := vel.length() < cruise * 1.35 and fall < 130.0 \
			and _ground(pos) > 45.0 + fall * 0.55 + fall * fall / 400.0 and _ahead_clear(pos, vel)
		if d < p["engage"] and safe and state != "evade" and game.line_of_sight(pos, _target.position):
			aim_h = _lead(pos, vel, tp, _snap_vel, _snap_acc, g) + _aim_wobble
			aiming = true
			want_h = aim_h
			precise = true
		if me.missiles > 0 and _missile_t <= _now and d < 1300.0 and d > 260.0 and game.line_of_sight(pos, _target.position):
			var nose_now: float = me.rotation - PI / 2.0
			if absf(angle_difference(nose_now, (_target.position - pos).angle())) < 0.55:
				bits |= 16
				_missile_t = _now + p["missile_cd"] * _rng.randf_range(0.8, 1.3)

	# recovery: falling at rock faster than we can brake from here -> nose up, full burn
	# (ray along the velocity, so slopes and walls count too; brake = thrust against the velocity)
	var spd := vel.length()
	if spd > 85.0 and vel.y > -20.0:
		var reach := 40.0 + spd * spd / (2.0 * maxf(ShipScript.THRUST - g, 60.0)) * 1.6
		var hit := _ray(pos, pos + vel / spd * reach)
		if not hit.is_empty():
			aiming = false
			precise = false
			thrust_vec = -vel / spd * ShipScript.THRUST + Vector2(0, -g)
			want_h = -PI / 2.0 + clampf(angle_difference(-PI / 2.0, thrust_vec.angle()), -1.0, 1.0)

	var nose: Vector2 = Vector2.UP.rotated(me.rotation)
	var nose_h: float = nose.angle()
	bits |= _turn_bits(me, want_h + PI / 2.0, 0.035 if precise else 0.1)

	# thrust: pulse-width modulate the binary engine to the share of thrust we need along the nose
	var along := thrust_vec.dot(nose)
	var duty := clampf(along / ShipScript.THRUST, 0.0, 1.0)
	if absf(angle_difference(nose_h, thrust_vec.angle())) > 1.2 and not aiming:
		duty = 0.0                          # pointing the wrong way: turn first
	_duty_acc += duty
	if _duty_acc >= 1.0 and me.fuel > 0.0:
		_duty_acc -= 1.0
		bits |= 4
	_duty_acc = minf(_duty_acc, 1.5)

	if aiming and me.ammo > 0:
		var d2 := pos.distance_to(_target.position)
		var tol: float = (atan2(14.0, d2) + 0.02) * p["fire_tol"]
		var burst: Array = p["burst"]
		_burst_t = fmod(_burst_t + delta, burst[0] + burst[1])
		if absf(angle_difference(nose_h, aim_h)) < tol and _burst_t < burst[0] \
				and game.line_of_sight(pos + nose * 18.0, _target.position):
			bits |= 8
	return bits | _power_bits(me, vel)


func _power_bits(me: Node, vel: Vector2) -> int:
	match me.power:
		"parachute":
			if (me.fuel < 2.0 and vel.y > 80.0) or (me.health < 25.0 and vel.y > 150.0):
				return ShipScript.BIT_POWER
		"shield":
			if _evade_from != null and is_instance_valid(_evade_from) and _evade_from.position.distance_to(me.position) < 230.0:
				return ShipScript.BIT_POWER
			if p["smart_power"] and me.health < 30.0 and _target != null and is_instance_valid(_target) \
					and _target.position.distance_to(me.position) < 380.0:
				return ShipScript.BIT_POWER
			if not p["smart_power"] and me.health < 50.0:
				return ShipScript.BIT_POWER
	return 0


func _turn_bits(me: Node, want_rot: float, tol: float) -> int:
	## Rotation is "set angular velocity while held, then damp". Predict where the nose stops:
	## released now it coasts ~w*COAST; holding a turn one more tick it ends one step + a full coast
	## further. Small corrections from rest overshoot, so wind the other way first, then flick back.
	var rot: float = me.rotation
	var w: float = me.angular_velocity if me.authority else 0.0
	var full := TURN_STEP + ShipScript.ROT_SPEED * COAST
	var e_none := angle_difference(rot + w * COAST, want_rot)
	if absf(e_none) < tol:
		return 0
	# already swinging the right way and holding on would overshoot: let it coast, fix it after
	if e_none > 0.0 and w > 1.0 and angle_difference(rot + full, want_rot) < -tol:
		return 0
	if e_none < 0.0 and w < -1.0 and angle_difference(rot - full, want_rot) > tol:
		return 0
	if e_none > 0.0:
		return 2 if angle_difference(rot + full, want_rot) > -tol else 1
	return 1 if angle_difference(rot - full, want_rot) < tol else 2


func _lead(pos: Vector2, vel: Vector2, tp: Vector2, tv: Vector2, ta: Vector2, g: float) -> float:
	## heading that makes a bullet (inherits our velocity, falls with gravity) meet the target
	var gv := Vector2(0, g)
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


func _ground(pos: Vector2) -> float:
	var hit := _ray(pos, pos + Vector2(0, 260))
	return 260.0 if hit.is_empty() else pos.distance_to(hit["position"])


func _ahead_clear(pos: Vector2, vel: Vector2) -> bool:
	var spd := vel.length()
	if spd < 20.0:
		return true
	return _ray(pos, pos + vel / spd * (30.0 + spd * 0.6 + spd * spd / 500.0)).is_empty()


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
		var gacc := Vector2.ZERO if s.landed else Vector2(0, game.gravity)
		if s.thrusting:
			gacc += Vector2.UP.rotated(s.rotation) * ShipScript.THRUST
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
	const CELL := 16.0
	const CLEAR := 19.0        # px from cell centre to rock a ship needs
	const SOFT := 70.0         # px: closer than this to rock costs extra, paths stay mid-tunnel
	const EDGE := 36.0         # px: keep off the map border (flying off it kills)

	var astar := AStarGrid2D.new()
	var built_at := 0
	var w := 0
	var h := 0
	var dist := PackedFloat32Array()   # px to the nearest rock cell, per cell
	var _probe := CircleShape2D.new()

	func build(lv: Node, space: PhysicsDirectSpaceState2D) -> bool:
		w = ceili(lv.size.x / CELL)
		h = ceili(lv.size.y / CELL)
		var rock := PackedByteArray()
		rock.resize(w * h)
		var q := PhysicsPointQueryParameters2D.new()
		q.collision_mask = 1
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
		astar.region = Rect2i(0, 0, w, h)
		astar.cell_size = Vector2(CELL, CELL)
		astar.offset = Vector2(CELL, CELL) / 2.0
		astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
		astar.update()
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
				elif px < SOFT:
					astar.set_point_weight_scale(c, 1.0 + 3.0 * (SOFT - px) / SOFT)
		_probe.radius = 13.0
		return true

	func cell_of(pos: Vector2) -> Vector2i:
		return Vector2i(clampi(int(pos.x / CELL), 0, w - 1), clampi(int(pos.y / CELL), 0, h - 1))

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
