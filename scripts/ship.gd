extends RigidBody2D
## A player ship. Simulated by the physics engine on the authority (host / local),
## replicated to clients via MultiplayerSynchronizer and interpolated there.

const ROT_SPEED := 3.9          # rad/s, classic instant-response rotation
const THRUST := 440.0           # px/s^2 of thrust acceleration
const FUEL_BURN := 8.0          # per second of thrust
const FIRE_CD := 0.13
const MISSILE_CD := 0.7
const AMMO_MAX := 60            # cannon rounds; refilled only at ammo pads
const MISSILES_MAX := 3         # homing missiles; refilled at missile depots
const AMMO_RATE := 0.05         # s per round while landed on ammo
const MISSILE_RATE := 1.0       # s per missile while landed at a depot
const CRASH_THRESHOLD := 135.0  # px/s of velocity change before a bump hurts
const LAYER_SHIP := 2
const SHIELD_TIME := 5.0         # s of invulnerability per shield crate
const CHUTE_DAMP := 3.5          # linear damp under canopy: fall settles near gravity / damp px/s
const CHUTE_MAX := 14.0          # s before a canopy that never touched down is cut away
const CRATE_AMMO := 30           # rounds in an ammo crate
const BIT_POWER := 32            # input bit: use the held power-up

const ArsenalScript := preload("res://scripts/arsenal.gd")   # hulls, special weapons, mystery crates
const SPECIAL_CD := 0.35         # s between special-weapon shots

const HULL := [Vector2(0, -15), Vector2(11, 11), Vector2(4, 7), Vector2(-4, 7), Vector2(-11, 11)]

var game: Node
var authority := true
var slot := 0
var owner_peer := 1
var local_index := 0
var pilot := ""
var input_bits := 0
var input_seq := 0               # netplay: which input input_bits is (the client tick that read it)
var predicted := false           # netplay: a client's own ship, simulated here ahead of the host

# replicated state
var net_pos := Vector2.ZERO
var net_rot := 0.0
var net_vel := Vector2.ZERO      # netplay: velocity, host tick and last applied input with net_pos
var net_tick := 0
var net_seq := 0
var health := 100.0
var fuel := 100.0
var ammo := AMMO_MAX
var missiles := MISSILES_MAX
var alive := true
var kills := 0
var deaths := 0
var thrusting := false
var landed := false
var power := ""                  # held power-up ("parachute" | "shield" | ""), one at a time
var shield_t := 0.0              # seconds of shield left
var chute := false               # parachute open
# hull + specials + mystery (arsenal.gd)
var hull := "classic"            # from the spawn data, so it is the same on every peer
var hull_scale := 1.0
var thrust_acc := THRUST
var turn_speed := ROT_SPEED
var fuel_burn := FUEL_BURN
var ammo_max := AMMO_MAX
var missiles_max := MISSILES_MAX
var armour := 1.0                # damage is divided by this
var power_uses := 0              # shots left of a special weapon held in `power`
var curse := ""                  # silly mystery effect running ("reverse" | "heavy" | "floaty" | "sputter")
var curse_t := 0.0               # seconds of it left
var _cd_special := 0.0
var _rng := RandomNumberGenerator.new()
var _curse_vis: Node3D

var _cd_fire := 0.0
var _cd_missile := 0.0
var _prev_vel := Vector2.ZERO
var _teleport := Vector2.INF
var _respawn_t := 0.0
var _last_hitter := -1
var _last_hit_t := 0.0
var _ammo_acc := 0.0
var _missile_acc := 0.0
var _vis: Node3D          # 2.5D visual root, follows the 2D body
var _bank: Node3D         # rolls around the nose axis when turning
var _glow: OmniLight3D
var _head: SpotLight3D
var _flame: CPUParticles3D
var _flame_light: OmniLight3D
var _roll := 0.0
var _prev_rot := 0.0
var _engine: AudioStreamPlayer3D
var _snd_prev := {}       # last seen replicated values; sounds fire on their changes, on every peer
var _reload_acc := 0
var _chute_t := 0.0
var _power_was := false
var _shield_vis: MeshInstance3D
var _prev_seq := 0               # netplay: the input the last physics step ran with
var _hist := Netplay.History.new()   # predicted: our states by input, reconciled to the host's
var _interp := Netplay.Interp.new()  # remote: snapshot buffer, drawn a little in the past
var _snap := false
var _chute_vis: Node3D
# helpers (access.gd): from the spawn data, so every peer agrees; empty online
var assist := {}                 # {"level", "soft", "fuel"} -> true
var seen_vel := Vector2.ZERO     # velocity as seen on this peer (clients: from net_pos), for the aim line
var _seen_prev := Vector2.INF
var _num: Label3D                # the pilot's number, floating by the ship (colour is never the only cue)


func setup(d: Dictionary, g: Node, is_authority: bool) -> void:
	name = d["name"]
	slot = d["slot"]
	owner_peer = d["peer"]
	local_index = d["li"]
	pilot = d.get("pilot", "P%d" % (slot + 1))
	game = g
	authority = is_authority
	hull = ArsenalScript.hull_id(d.get("hull", "classic"))
	var hd := ArsenalScript.hull(hull)
	hull_scale = hd["scale"]
	thrust_acc = hd["thrust"]
	turn_speed = hd["turn"]
	fuel_burn = FUEL_BURN * 100.0 / float(hd["tank"])
	ammo_max = hd["ammo"]
	missiles_max = hd["missiles"]
	armour = hd["armour"]
	ammo = ammo_max
	missiles = missiles_max
	var ad: Variant = d.get("assist", {})
	if ad is Dictionary:
		for k in ["level", "soft", "fuel"]:
			if ad.get(k, false) == true:
				assist[k] = true

	mass = hd["mass"]
	can_sleep = false
	continuous_cd = RigidBody2D.CCD_MODE_CAST_SHAPE
	contact_monitor = true
	max_contacts_reported = 4
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.bounce = 0.3
	physics_material_override.friction = 0.5
	angular_damp = 4.0

	var cp := CollisionPolygon2D.new()
	cp.polygon = PackedVector2Array(hd["collide"].map(func(v): return v * hull_scale))
	add_child(cp)

	if authority:
		collision_layer = 1 << (LAYER_SHIP - 1)
		collision_mask = 1 | (1 << (LAYER_SHIP - 1))
		body_entered.connect(_on_body_entered)
	else:
		predicted = g.multiplayer.get_unique_id() == owner_peer   # netplay: our own ship flies here at once
		freeze = not predicted
		freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		collision_layer = (1 << (LAYER_SHIP - 1)) if predicted else 0   # predicted: water / wind zones act on it
		collision_mask = 1 if predicted else 0                          # rock only; the host decides bumps

	_build_visual()

	var sync := MultiplayerSynchronizer.new()
	sync.name = "Sync"
	var cfg := SceneReplicationConfig.new()
	for p in ["net_pos", "net_rot", "net_vel", "net_tick", "net_seq", "thrusting", "shield_t", "curse_t"]:
		var np := NodePath(".:" + p)
		cfg.add_property(np)
		cfg.property_set_replication_mode(np, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	for p in ["health", "fuel", "ammo", "missiles", "alive", "kills", "deaths", "landed", "power", "chute", "power_uses", "curse"]:
		var np := NodePath(".:" + p)
		cfg.add_property(np)
		cfg.property_set_replication_mode(np, SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
	sync.replication_config = cfg
	add_child(sync)
	if not authority:
		sync.synchronized.connect(_on_net_state)   # netplay: every host snapshot


func place(p: Vector2) -> void:
	position = p
	net_pos = p
	_teleport = p


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if predicted:
		_hist.step(state, _snap)   # netplay: work off the error against the host
		_snap = false
	elif not authority:
		return
	if _teleport != Vector2.INF:
		state.transform = Transform2D(0.0, _teleport)
		state.linear_velocity = Vector2.ZERO
		state.angular_velocity = 0.0
		_teleport = Vector2.INF
		return
	if not alive:
		return
	var turn := float(input_bits >> 1 & 1) - float(input_bits & 1)
	if curse == "reverse":
		turn = -turn                 # mystery crate: left is right
	if turn != 0.0:
		state.angular_velocity = turn * turn_speed
	thrusting = (input_bits & 4) != 0 and fuel > 0.0
	if thrusting and curse == "sputter":
		thrusting = sin(curse_t * 19.0) + sin(curse_t * 31.0) > -0.2   # the engine hiccups on and off
	if thrusting:
		state.apply_central_force(Vector2.UP.rotated(state.transform.get_rotation()) * thrust_acc * mass)
	if chute and turn == 0.0:
		# hanging under the canopy rights the ship, so it touches down feet first
		state.angular_velocity = -wrapf(state.transform.get_rotation(), -PI, PI) * 3.0
	elif assist.has("level") and turn == 0.0:   # helper "stay level": gently back to upright
		var tilt := wrapf(state.transform.get_rotation(), -PI, PI)
		state.angular_velocity = clampf(-tilt * Access.LEVEL_RATE, -Access.LEVEL_MAX, Access.LEVEL_MAX)


func _physics_process(delta: float) -> void:
	if predicted:
		_predict_tick()
	if not authority:
		return
	net_seq = _prev_seq              # netplay: the state below is what input _prev_seq produced
	_prev_seq = input_seq
	net_tick = Engine.get_physics_frames()
	if not alive:
		_respawn_t -= delta
		if _respawn_t <= 0.0 and game.match_state != "over":
			respawn()
		return

	_cd_fire -= delta
	_cd_missile -= delta
	_cd_special -= delta
	if curse != "":
		curse_t = maxf(0.0, curse_t - delta)
		if curse_t <= 0.0:
			_set_curse("")
	var pw := (input_bits & BIT_POWER) != 0
	if pw and not _power_was:
		use_power()
	_power_was = pw
	shield_t = maxf(0.0, shield_t - delta)
	if chute:
		_chute_t += delta
		var resting := get_contact_count() > 0 and linear_velocity.length() < 30.0
		if (_chute_t > 0.5 and (landed or resting)) or _chute_t > CHUTE_MAX:
			_set_chute(false)
	if thrusting and not assist.has("fuel"):   # helper "endless fuel"
		fuel = maxf(0.0, fuel - fuel_burn * delta)
	if input_bits & 8 and _cd_fire <= 0.0 and ammo > 0:
		_cd_fire = FIRE_CD
		ammo -= 1
		game.server_fire(self, "bullet")
	if input_bits & 16 and _cd_missile <= 0.0 and missiles > 0:
		_cd_missile = MISSILE_CD
		missiles -= 1
		game.server_fire(self, "missile")

	# landing pads: each kind supplies something different (see Level.PAD_SERVICES)
	var pad: Dictionary = game.level.pad_under(position, 11.0) if game.level else {}
	var soft := 1.6 if assist.has("soft") else 1.0   # helper "soft landings": wider landing window
	landed = not pad.is_empty() and absf(wrapf(rotation, -PI, PI)) < 0.35 * soft and linear_velocity.length() < 70.0 * soft
	if landed:
		var svc: Array = pad["services"]
		if "fuel" in svc:
			fuel = minf(100.0, fuel + 28.0 * delta)
		if "repair" in svc:
			health = minf(100.0, health + 12.0 * delta)
		if "ammo" in svc and ammo < ammo_max:
			_ammo_acc += delta
			while _ammo_acc >= AMMO_RATE and ammo < ammo_max:
				ammo += 1; _ammo_acc -= AMMO_RATE
		if "missiles" in svc and missiles < missiles_max:
			_missile_acc += delta
			if _missile_acc >= MISSILE_RATE:
				_missile_acc = 0.0
				if game.server_take_missile(pad):
					missiles += 1
	else:
		_ammo_acc = 0.0
		_missile_acc = 0.0

	if Time.get_ticks_msec() / 1000.0 - _last_hit_t > 6.0:
		_last_hitter = -1
	var sz: Vector2 = game.level.size if game.level else Vector2(1e6, 1e6)
	if position.x < -50 or position.y < -50 or position.x > sz.x + 50 or position.y > sz.y + 50:
		damage(999.0, -1)

	net_pos = position
	net_rot = rotation
	net_vel = linear_velocity
	_prev_vel = linear_velocity


func _process(delta: float) -> void:
	if not authority and not predicted:
		var at := _interp.sample(delta)   # netplay: remote ships are drawn ~100 ms in the past, smoothly
		if not at.is_empty():
			position = at[0]
			rotation = at[1]
	if _seen_prev != Vector2.INF and delta > 0.0:   # aim line: velocity as this peer sees it
		seen_vel = linear_velocity if authority or predicted else seen_vel.lerp((position - _seen_prev) / delta, 1.0 - exp(-10.0 * delta))
	_seen_prev = position
	_update_visual(delta)
	_update_sound(delta)


func _update_sound(delta: float) -> void:
	# engine hum fades in/out with the flame; the rest are edges of replicated state, so clients
	# hear the same pad and hit sounds the host decides on without extra RPCs
	var want := Sound.event_db("thrust") if thrusting and alive else -60.0
	_engine.volume_db = move_toward(_engine.volume_db, want, delta * (240.0 if want > _engine.volume_db else 120.0))
	if _engine.volume_db > -59.0 and not _engine.playing:
		_engine.play()
	elif _engine.volume_db <= -59.0 and _engine.playing:
		_engine.stop()
	if _snd_prev.is_empty():
		_snd_prev = {"health": health, "alive": alive, "landed": landed, "ammo": ammo, "missiles": missiles, "shield": shield_t > 0.0, "chute": chute, "curse": curse}
		return
	if alive and shield_t > 0.0 and not _snd_prev["shield"]:
		Sound.play("shield_on", position, self)
	elif alive and shield_t <= 0.0 and _snd_prev["shield"]:
		Sound.play("shield_off", position, self)
	if alive and chute and not _snd_prev["chute"]:
		Sound.play("chute_open", position, self)
	if alive and curse != "" and _snd_prev.get("curse", "") == "":
		Sound.play("mystery_bad", position, self)
	if alive and not _snd_prev["alive"]:
		Sound.play("respawn", position, self)
	elif alive and health < _snd_prev["health"] - 4.0:
		Sound.play("hull_hit", position, self, clampf((_snd_prev["health"] - health) / 4.0, 0.0, 6.0) - 3.0)
	if alive and landed and not _snd_prev["landed"]:
		Sound.play("dock", position, self)
	if alive and _snd_prev["alive"] and landed:
		if ammo > _snd_prev["ammo"]:
			_reload_acc += ammo - _snd_prev["ammo"]
			if _reload_acc >= 10 or ammo >= ammo_max:
				_reload_acc = 0
				Sound.play("reload", position, self)
		if missiles > _snd_prev["missiles"]:
			Sound.play("missile_load", position, self)
	_snd_prev = {"health": health, "alive": alive, "landed": landed, "ammo": ammo, "missiles": missiles, "shield": shield_t > 0.0, "chute": chute, "curse": curse}


# ------------------------------------------------------------------ netplay (client side, see netplay.gd)

func _on_net_state() -> void:
	## a host snapshot arrived (MultiplayerSynchronizer.synchronized)
	if not predicted:
		_interp.push(net_tick, net_pos, net_vel, net_rot)
	elif alive and not freeze and _hist.reconcile(net_seq, net_pos, net_vel, net_rot, _prev_seq):
		_snap = true


func _predict_tick() -> void:
	## our own ship on a client: same physics as the host, its own replicated rules applied here
	var hold: bool = not alive or game.match_state == "over"   # the host froze it: follow its word
	if hold != freeze:
		freeze = hold
		_hist.clear()
		if not hold:                 # respawned / rematch: start again from the host's state
			place(net_pos)
			rotation = net_rot
	if hold:
		position = net_pos
		rotation = net_rot
		return
	gravity_scale = ArsenalScript.CURSE_GRAVITY.get(curse, 1.0)
	linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE if chute else RigidBody2D.DAMP_MODE_COMBINE
	linear_damp = CHUTE_DAMP if chute else 0.0
	_hist.record(_prev_seq, position, linear_velocity, rotation)
	_prev_seq = input_seq


func use_power() -> void:
	## spend the held power-up (host)
	match power:
		"shield":
			shield_t = SHIELD_TIME
		"parachute":
			_set_chute(true)
		"mines", "spread", "laser", "bomb":
			if _cd_special > 0.0 or not game.arsenal.fire(self, power):
				return
			_cd_special = SPECIAL_CD
			power_uses -= 1
			if power_uses > 0:
				return               # keep the weapon until its last shot
		_:
			return
	power = ""
	power_uses = 0


func apply_mystery(result: String) -> void:
	## host: what a "?" crate turned out to be (ArsenalScript.roll_mystery)
	if result.begins_with("curse:"):
		_set_curse(result.trim_prefix("curse:"))
	elif power == "":
		power = result
		power_uses = ArsenalScript.SPECIALS.get(result, 1)
	else:
		ammo = ammo_max              # already holding something: a full reload instead
		missiles = missiles_max


func _set_curse(kind: String) -> void:
	curse = kind
	curse_t = ArsenalScript.CURSE_TIME if kind != "" else 0.0
	gravity_scale = ArsenalScript.CURSE_GRAVITY.get(kind, 1.0)


func _set_chute(on: bool) -> void:
	chute = on
	_chute_t = 0.0
	linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE if on else RigidBody2D.DAMP_MODE_COMBINE
	linear_damp = CHUTE_DAMP if on else 0.0


func take_crate(kind: String) -> bool:
	## host: a crate touched us; true if we could use it (else it stays for someone else)
	match kind:
		"ammo":
			if ammo >= ammo_max: return false
			ammo = mini(ammo_max, ammo + CRATE_AMMO)
		"missiles":
			if missiles >= missiles_max: return false
			missiles += 1
		"parachute", "shield", "mines", "spread", "laser", "bomb":
			if power != "": return false
			power = kind
			power_uses = ArsenalScript.SPECIALS.get(kind, 1)
		"mystery":
			apply_mystery(ArsenalScript.roll_mystery(_rng))
		_:
			return false
	return true


func _on_body_entered(body: Node) -> void:
	if not alive:
		return
	if chute:
		return   # canopy open: every touch-down is a gentle one
	var impact: float
	var from := -1
	if body.has_method("damage") and body.get("_prev_vel") != null:
		impact = (_prev_vel - body._prev_vel).length() * 0.7
		from = body.slot
	else:
		impact = (_prev_vel - linear_velocity).length()
	var limit := CRASH_THRESHOLD * (Access.SOFT_CRASH if assist.has("soft") else 1.0)   # helper "soft landings"
	if impact > limit:
		damage((impact - limit) * 0.32 * (Access.SOFT_DAMAGE if assist.has("soft") else 1.0), from)


func damage(amount: float, from_slot: int) -> void:
	if not alive or not authority:
		return
	if not game.modes.allow_damage(self, amount, from_slot):   # modes: friendly fire off; a hit knocks the pod loose
		return
	if shield_t > 0.0 and amount < 999.0:
		return   # the bubble takes it (flying off the map still counts)
	if from_slot >= 0 and from_slot != slot:
		_last_hitter = from_slot
		_last_hit_t = Time.get_ticks_msec() / 1000.0
	health -= amount if amount >= 999.0 else amount / armour
	if health <= 0.0:
		_die()


func _die() -> void:
	alive = false
	thrusting = false
	health = 0.0
	deaths += 1
	power = ""
	power_uses = 0
	shield_t = 0.0
	_set_curse.call_deferred("")
	_set_chute.call_deferred(false)
	_respawn_t = 2.5
	set_deferred("collision_layer", 0)
	set_deferred("freeze", true)
	game.on_ship_died(self, _last_hitter)


func respawn() -> void:
	var pad: Dictionary = game.level.home_pad(slot)
	freeze = false
	collision_layer = 1 << (LAYER_SHIP - 1)
	place(pad["pos"] + Vector2(0, -12))
	rotation = 0.0
	net_rot = 0.0
	health = 100.0
	fuel = 100.0
	ammo = ammo_max
	missiles = missiles_max
	power = ""
	power_uses = 0
	shield_t = 0.0
	_set_curse("")
	_set_chute(false)
	_last_hitter = -1
	_prev_vel = Vector2.ZERO
	alive = true


# ------------------------------------------------------------------ 2.5D visual

func _build_visual() -> void:
	_vis = Node3D.new()
	_vis.name = "Visual"
	add_child(_vis)
	_engine = Sound.make_loop("thrust")
	_engine.volume_db = -60.0
	_vis.add_child(_engine)
	_bank = Node3D.new()
	_vis.add_child(_bank)

	var hd := ArsenalScript.hull(hull)
	_bank.scale = Vector3.ONE * hull_scale
	var body := CSGPolygon3D.new()   # the hull's outline (arsenal.gd HULLS), extruded
	var pts := PackedVector2Array()
	for v in hd["outline"]:
		pts.append(Look.plane(v))
	body.polygon = pts
	body.depth = 0.08 if hull != "tank" else 0.11
	body.position.z = body.depth / 2.0
	body.material = Look.material("ship%d" % (slot % 4))
	_bank.add_child(body)
	_hull_extras()

	var ridge := MeshInstance3D.new()   # dorsal spine facing the camera
	var pm := PrismMesh.new()
	pm.size = Vector3(0.09, 0.07, 0.2)
	ridge.mesh = pm
	ridge.rotation.x = PI / 2
	ridge.position = Vector3(0, 0.0, 0.06)
	ridge.material_override = Look.material("ship%d" % (slot % 4))
	_bank.add_child(ridge)

	var canopy := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.03; sm.height = 0.06; sm.radial_segments = 12; sm.rings = 6
	canopy.mesh = sm
	canopy.scale = Vector3(0.9, 1.6, 0.9)
	canopy.position = Vector3(0, 0.03, 0.085)
	canopy.material_override = Look.material("canopy")
	_bank.add_child(canopy)

	for sx in [-1.0, 1.0]:
		var eng := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.022; cm.bottom_radius = 0.028; cm.height = 0.07; cm.radial_segments = 10; cm.rings = 1
		eng.mesh = cm
		eng.position = Vector3(sx * 0.055, -0.075, 0.0)
		eng.material_override = Look.material("trim_dark")
		_bank.add_child(eng)

	_glow = OmniLight3D.new()
	_glow.position = Vector3(0, 0, 0.35)
	_glow.shadow_enabled = false
	_vis.add_child(_glow)

	_head = SpotLight3D.new()
	_head.position = Vector3(0, 0.12, 0.05)
	_head.rotation.x = deg_to_rad(80.0)   # -Z (spot axis) -> along the nose, angled into the rock
	_vis.add_child(_head)

	_build_curse_visual()

	_flame = CPUParticles3D.new()
	_flame.position = Vector3(0, -0.11, 0)
	_flame.local_coords = false
	_flame.emitting = false
	_flame.amount = 48
	_flame.lifetime = 0.35
	_flame.direction = Vector3.DOWN
	_flame.spread = 12.0
	_flame.initial_velocity_min = 1.2
	_flame.initial_velocity_max = 2.2
	_flame.gravity = Vector3.ZERO
	_flame.damping_min = 2.0
	_flame.damping_max = 4.0
	_flame.scale_amount_min = 0.6
	_flame.scale_amount_max = 1.0
	var sc := Curve.new()
	sc.add_point(Vector2(0, 1)); sc.add_point(Vector2(1, 0.15))
	_flame.scale_amount_curve = sc
	_flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_vis.add_child(_flame)

	_flame_light = OmniLight3D.new()
	_flame_light.position = Vector3(0, -0.2, 0.15)
	_flame_light.omni_range = 1.2
	_vis.add_child(_flame_light)

	_shield_vis = MeshInstance3D.new()   # a bubble around the ship while the shield is up
	var bub := SphereMesh.new()
	bub.radius = 0.27; bub.height = 0.54; bub.radial_segments = 24; bub.rings = 12
	_shield_vis.mesh = bub
	_shield_vis.material_override = Look.material("shield%d" % (slot % 4))
	_shield_vis.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_shield_vis.visible = false
	_vis.add_child(_shield_vis)

	_chute_vis = Node3D.new()            # canopy + lines; hangs straight up whatever the ship does
	_chute_vis.visible = false
	add_child(_chute_vis)
	var canopy3 := MeshInstance3D.new()
	var hm := SphereMesh.new()
	hm.radius = 0.32; hm.height = 0.2; hm.is_hemisphere = true; hm.radial_segments = 16; hm.rings = 6
	canopy3.mesh = hm
	canopy3.position.y = 0.42
	canopy3.material_override = Look.material("chute")
	_chute_vis.add_child(canopy3)
	for sx in [-1.0, 1.0]:
		var line := MeshInstance3D.new()
		var lm := BoxMesh.new()
		lm.size = Vector3(0.008, 0.46, 0.008)
		line.mesh = lm
		line.material_override = Look.material("trim_dark")
		line.position = Vector3(sx * 0.15, 0.21, 0)
		line.rotation.z = sx * 0.62
		_chute_vis.add_child(line)

	_num = Label3D.new()             # pilot number (access.gd: never colour alone)
	_num.text = str(slot + 1)
	_num.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_num.no_depth_test = true
	_num.font = Ui.font(700)
	_num.font_size = 64
	_num.outline_size = 18
	_num.pixel_size = 0.0028
	_num.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_num)

	App.style_changed.connect(_style_visual)
	_style_visual()


func _hull_extras() -> void:
	## what makes each hull read at a glance: the Dart's swept canards, the Tank's armour pods
	match hull:
		"dart":
			for sx in [-1.0, 1.0]:
				var fin := MeshInstance3D.new()
				var pm := PrismMesh.new()
				pm.size = Vector3(0.07, 0.1, 0.012)
				fin.mesh = pm
				fin.position = Vector3(sx * 0.06, 0.02, 0.0)
				fin.rotation.z = -sx * 0.9
				fin.material_override = Look.material("trim_dark")
				_bank.add_child(fin)
		"tank":
			for sx in [-1.0, 1.0]:
				var pod := MeshInstance3D.new()
				var bm := BoxMesh.new()
				bm.size = Vector3(0.05, 0.16, 0.07)
				pod.mesh = bm
				pod.position = Vector3(sx * 0.115, -0.04, 0.05)
				pod.material_override = Look.material("trim_dark")
				_bank.add_child(pod)
			var plate := MeshInstance3D.new()
			var cm := CylinderMesh.new()
			cm.top_radius = 0.05; cm.bottom_radius = 0.06; cm.height = 0.03; cm.radial_segments = 6; cm.rings = 1
			plate.mesh = cm
			plate.rotation.x = PI / 2
			plate.position = Vector3(0, -0.01, 0.12)
			plate.material_override = Look.material("ship%d" % (slot % 4))
			_bank.add_child(plate)


func _build_curse_visual() -> void:
	## a mystery-crate effect shows on the ship: its icon bobbing above it and a fizz of coloured sparkles
	_curse_vis = Node3D.new()
	_curse_vis.visible = false
	add_child(_curse_vis)
	var fizz := CPUParticles3D.new()
	fizz.name = "Fizz"
	fizz.amount = 24
	fizz.lifetime = 0.8
	fizz.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	fizz.emission_sphere_radius = 0.18
	fizz.direction = Vector3.UP
	fizz.spread = 60.0
	fizz.initial_velocity_min = 0.1
	fizz.initial_velocity_max = 0.35
	fizz.gravity = Vector3.ZERO
	fizz.scale_amount_min = 0.5
	fizz.scale_amount_max = 1.0
	fizz.mesh = Look.particle_mesh("spark", 0.05)
	fizz.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_curse_vis.add_child(fizz)
	var ic := Look.icon_sprite("mystery", 0.2, true)
	ic.name = "Icon"
	ic.position.y = 0.36
	_curse_vis.add_child(ic)


func _update_curse_visual() -> void:
	_curse_vis.visible = alive and curse != ""
	if not _curse_vis.visible:
		_curse_vis.set_meta("kind", "")
		return
	_curse_vis.position = Look.to3(position)
	var ic: Sprite3D = _curse_vis.get_node("Icon")
	ic.position.y = 0.36 + sin(Time.get_ticks_msec() / 200.0) * 0.03
	if _curse_vis.get_meta("kind", "") != curse:
		_curse_vis.set_meta("kind", curse)
		var c := Look.kind_color(curse)
		ic.texture = Look.icon(curse)
		ic.modulate = c
		(_curse_vis.get_node("Fizz") as CPUParticles3D).color = c


func _style_visual() -> void:
	var c := App.ship_color(slot)
	_num.modulate = c
	_num.outline_modulate = Color(0, 0, 0, 0.85)
	_num.pixel_size = 0.0028 * Access.text_scale()
	_glow.light_color = c
	_glow.light_energy = App.num("ship.light", 0.6)
	_glow.omni_range = App.num("ship.light_range", 1.2)
	_glow.visible = _glow.light_energy > 0.0
	_head.light_color = App.col("ship.headlight_color", Color(1, 0.95, 0.85))
	_head.light_energy = App.num("ship.headlight", 0.0)
	_head.spot_range = App.num("ship.headlight_range", 5.0)
	_head.spot_angle = App.num("ship.headlight_angle", 24.0)
	_head.light_volumetric_fog_energy = App.num("ship.headlight_fog", 1.0)
	_head.shadow_enabled = Look.high_quality() and App.style().get("ship", {}).get("headlight_shadow", false)
	_head.visible = _head.light_energy > 0.0
	_flame_light.light_color = App.col("flame", Color.ORANGE)
	_flame.mesh = Look.particle_mesh("flame", 0.07)
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), App.col("flame", Color.ORANGE), Color(App.col("flame", Color.ORANGE), 0.0)])
	_flame.color_ramp = g


func _update_visual(delta: float) -> void:
	_vis.visible = alive
	_chute_vis.visible = alive and chute
	if _chute_vis.visible:
		_chute_vis.transform = Transform3D(Basis.IDENTITY.scaled(_chute_vis.scale.lerp(Vector3.ONE, 1.0 - exp(-10.0 * delta))), Look.to3(position))
	else:
		_chute_vis.scale = Vector3.ONE * 0.2
	# the bubble flickers in its last second so you know it's about to go
	_shield_vis.visible = alive and shield_t > 0.0 and (shield_t > 1.2 or Access.calm() or int(shield_t * 10.0) % 2 == 0)
	_update_curse_visual()
	_num.visible = alive
	_num.position = Look.to3(position + Vector2(24.0, -26.0) * hull_scale, 0.15)
	if not alive:
		_flame.emitting = false
		return
	# bank into turns: the ship rolls around its nose axis, which is what sells the 3D
	var rate := angle_difference(_prev_rot, rotation) / maxf(delta, 1e-4)
	_prev_rot = rotation
	_roll = lerpf(_roll, clampf(-rate * 0.22, -0.95, 0.95), 1.0 - exp(-8.0 * delta))
	_vis.transform = Transform3D(Basis(Vector3.BACK, -rotation), Look.to3(position))
	_bank.rotation.y = _roll
	_flame.emitting = thrusting
	_flame_light.visible = thrusting and App.num("fx.flame_light", 0.0) > 0.0
	if _flame_light.visible:
		_flame_light.light_energy = App.num("fx.flame_light", 0.0) * randf_range(0.7, 1.2)
