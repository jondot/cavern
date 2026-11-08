extends RigidBody2D
## Projectiles are real rigid bodies under map gravity that inherit the shooter's velocity.
##
## bullet  — light cannon round, flies ballistic, hurts what it touches.
## missile — a homing rocket. While its motor burns it steers with proportional navigation
##           (turn rate = gain x line-of-sight rate, the classic seeker law) plus fin drag
##           that bends its velocity toward the nose. Motor fuel drains, and turn authority
##           drops with it, so a late missile is sluggish: break hard, out-turn it, or put
##           rock between you and it (it needs line of sight) and it loses the lock. Once the
##           motor is spent it is a falling stick that still explodes on contact.
##
## mine    — special weapon (arsenal.gd): dropped from the tail, drifts to a stop and floats there
##           (or sticks to rock it touches), arms after MINE_ARM s, then blows up when a ship comes
##           within MINE_TRIGGER px. Its layer owner is safe for MINE_OWNER_SAFE s.
## bomb    — special weapon: a bouncy ball (PhysicsMaterial bounce, Worms-grenade style) on a fuse;
##           explodes when the fuse runs out or when it hits a ship. Biggest blast in the game.
##
## Authoritative copies (host / local) do damage. Client copies are cosmetic: bullets fly
## the same ballistic arc against terrain; missiles follow the host's ~20 Hz state stream.

const LAYER_PROJ := 3

const MOTOR_TIME := 3.6          # s of rocket fuel
const MISSILE_THRUST := 760.0    # px/s^2 while the motor burns
const MISSILE_DAMP := 1.4        # linear damp while burning: top speed ~ thrust / damp
const TURN_MAX := 3.0            # rad/s with a full motor ...
const TURN_MIN := 0.45           # ... down to this on the last drop of fuel
const NAV_GAIN := 3.5            # proportional-navigation constant
const PURSUIT := 1.2             # plus a little pure pursuit so a fresh lock swings onto the target
const SEEK_CONE := 1.1           # rad either side of the nose when (re)acquiring
const GIMBAL := 1.75             # rad: target further off the nose than this breaks the lock
const BLIND_TIME := 0.6          # s without line of sight before the lock is lost
const FUSE_RANGE := 24.0         # px proximity fuse
const NET_EVERY := 3             # physics frames between missile state packets
const MINE_ARM := 1.0            # s before a mine is live
const MINE_TRIGGER := 42.0       # px: a ship this close sets it off
const MINE_OWNER_SAFE := 3.0     # s the layer can't trip its own mine
const MINE_LIFE := 45.0
const BOMB_FUSE := 3.0
const FOLLOWS_HOST := ["missile", "mine", "bomb"]   # client copies track the host's state stream

var kind := "bullet"
var bid := 0
var shooter_slot := -1
var authority := true
var game: Node
var life := 2.6
var dmg := 9.0
var blast_radius := 95.0         # explosion size when this one goes off (Game._explode)
var blast_damage := 80.0
var age := 0.0
var _stuck := false

# missile state
var heading := 0.0               # nose direction, radians (Vector2.from_angle)
var motor := 0.0                 # seconds of fuel left
var target = null                # ship node (untyped: may be freed)
var target_name := ""            # replicated to clients for the HUD warning
var _los_prev := INF
var _blind := 0.0
var _seek_t := 0.0
var _net_pos := Vector2.ZERO
var _net_vel := Vector2.ZERO

var _vis: Node3D
var _light: OmniLight3D
var _trail: CPUParticles3D


func setup(k: String, id: int, pos: Vector2, vel: Vector2, slot: int, is_auth: bool, g: Node) -> void:
	kind = k
	bid = id
	shooter_slot = slot
	authority = is_auth
	game = g
	name = "P%d" % id
	position = pos
	linear_velocity = vel
	lock_rotation = true
	can_sleep = false
	contact_monitor = true
	max_contacts_reported = 2
	continuous_cd = RigidBody2D.CCD_MODE_CAST_RAY
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.bounce = 0.0

	var shape := CircleShape2D.new()
	if kind == "missile":
		shape.radius = 4.0
		mass = 0.3
		life = MOTOR_TIME + 2.4
		motor = MOTOR_TIME
		heading = vel.angle()
		_net_pos = pos
		_net_vel = vel
		linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
		linear_damp = MISSILE_DAMP
	elif kind == "mine":
		shape.radius = 5.0
		mass = 0.2
		life = MINE_LIFE
		blast_radius = 75.0
		blast_damage = 65.0
		gravity_scale = 0.3              # sinks a little while it slows down, then floats
		linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
		linear_damp = 2.5
		physics_material_override.friction = 1.0
	elif kind == "bomb":
		shape.radius = 6.0
		mass = 0.25
		life = BOMB_FUSE
		blast_radius = 150.0
		blast_damage = 100.0
		physics_material_override.bounce = 0.5    # + rock 0.25 (Godot adds them) = 0.75 restitution
		physics_material_override.friction = 0.3
		continuous_cd = RigidBody2D.CCD_MODE_DISABLED   # CCD's clamp to the contact ate the bounce; it's slow anyway
	else:
		shape.radius = 2.0
		mass = 0.04
		life = 2.6
	_net_pos = pos
	_net_vel = vel
	var cs := CollisionShape2D.new()
	cs.shape = shape
	add_child(cs)

	if authority:
		collision_layer = 1 << (LAYER_PROJ - 1)
		collision_mask = 1 if kind == "mine" else 1 | 2   # terrain + ships (mines go off by proximity)
	elif kind in FOLLOWS_HOST:
		life += 2.0              # the host's end event removes it
		freeze = true            # follows the host's stream instead of simulating
		freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		collision_layer = 0
		collision_mask = 0
	else:
		collision_layer = 16     # nothing collides with it; water/wind areas (hazards.gd) still bend it
		collision_mask = 1       # terrain only, cosmetic
	body_entered.connect(_on_body_entered)
	_build_visual()


func lock(t: Node) -> void:
	target = t
	target_name = str(t.name) if t else ""
	_los_prev = INF
	_blind = 0.0


# ------------------------------------------------------------------ simulation

func _physics_process(delta: float) -> void:
	life -= delta
	age += delta
	if kind == "missile":
		motor = maxf(0.0, motor - delta)
		if authority:
			_guide(delta)
	if not authority and kind in FOLLOWS_HOST:
		# cosmetic copy: dead-reckon with the last velocity and ease onto the host's position
		_net_pos += _net_vel * delta
		position = position.lerp(_net_pos, 0.25) + _net_vel * delta * 0.75
	elif authority and kind in ["mine", "bomb"]:
		if _special_tick():
			return
	if life <= 0.0:
		if authority:
			game.server_projectile_end(self, kind == "missile" or kind == "bomb")
		else:
			queue_free()


func _guide(delta: float) -> void:
	var frac := motor / MOTOR_TIME
	if target != null and (not is_instance_valid(target) or not target.alive):
		lock(null)
	if target != null:
		var los: float = (target.position - position).angle()
		if absf(angle_difference(heading, los)) > GIMBAL:
			lock(null)                               # out-turned: the seeker can't see that far off-axis
		elif not game.line_of_sight(position, target.position):
			_blind += delta
			if _blind > BLIND_TIME:
				lock(null)                           # lost behind rock
		else:
			_blind = 0.0
	if target == null and motor > 0.0:
		_seek_t -= delta
		if _seek_t <= 0.0:
			_seek_t = 0.25
			var t: Node = game.missile_seek(position, heading, SEEK_CONE, shooter_slot)
			if t:
				lock(t)

	if motor > 0.0:
		var turn := 0.0
		if target != null:
			var los: float = (target.position - position).angle()
			var los_rate := 0.0 if _los_prev == INF else angle_difference(_los_prev, los) / delta
			_los_prev = los
			turn = NAV_GAIN * los_rate + PURSUIT * angle_difference(heading, los)
			if position.distance_to(target.position) < FUSE_RANGE:
				game.server_projectile_end(self, true)
				return
		var max_turn := lerpf(TURN_MIN, TURN_MAX, frac * frac)   # authority fades fast as fuel runs out
		heading += clampf(turn, -max_turn, max_turn) * delta
		var dir := Vector2.from_angle(heading)
		apply_central_force(dir * MISSILE_THRUST * mass)
		# fins: kill sideways slip so the velocity follows the nose; weaker as it slows down
		var v := linear_velocity
		var slip := v - dir * v.dot(dir)
		apply_central_force(-slip * lerpf(0.8, 5.0, frac) * mass)
	else:
		linear_damp = 0.15
		if linear_velocity.length_squared() > 100.0:
			heading = lerp_angle(heading, linear_velocity.angle(), 0.08)   # spent: noses into its fall

	if Engine.get_physics_frames() % NET_EVERY == bid % NET_EVERY:
		game.send_missile_state(self)


func _special_tick() -> bool:
	## host: mines arm and trip, bombs stream their bounces; true if it just went off
	if kind == "mine" and age > MINE_ARM:
		if gravity_scale != 0.0:
			gravity_scale = 0.0              # armed: hangs where it is
		for s in game.all_ships():
			if s.alive and s.position.distance_to(position) < MINE_TRIGGER and (s.slot != shooter_slot or age > MINE_OWNER_SAFE):
				game.server_projectile_end(self, true)
				return true
	var every := NET_EVERY if kind == "bomb" else 15
	if not _stuck and Engine.get_physics_frames() % every == bid % every:
		game.send_missile_state(self)
	return false


func armed() -> bool:
	return kind == "mine" and age > MINE_ARM


func net_state(pos: Vector2, vel: Vector2, h: float, tname: String) -> void:
	if kind == "bomb" and (vel - _net_vel).length() > 120.0:
		Sound.play("bomb_bounce", pos, game.fx_root)   # clients hear the bounces the host saw
	_net_pos = pos
	_net_vel = vel
	heading = h
	target_name = tname
	if position.distance_to(pos) > 120.0:
		position = pos


func _on_body_entered(body: Node) -> void:
	if authority and kind == "mine":
		if not body.has_method("damage") and not _stuck:
			_stuck = true                    # glued to the rock
			linear_velocity = Vector2.ZERO
			set_deferred("freeze", true)
			game.send_missile_state(self)
		return
	if authority and kind == "bomb":
		if body.has_method("damage"):
			game.server_projectile_end(self, true)
		else:
			Sound.play("bomb_bounce", position, game.fx_root)
		return
	if authority:
		game.server_projectile_hit(self, body)
	elif kind == "bullet":
		queue_free()


# ------------------------------------------------------------------ 2.5D visual

var _motor_snd: AudioStreamPlayer3D

func _build_visual() -> void:
	_vis = Node3D.new()
	add_child(_vis)
	if kind == "missile":
		_motor_snd = Sound.make_loop("missile_motor")
		_vis.add_child(_motor_snd)
		_motor_snd.play.call_deferred()
	var body := MeshInstance3D.new()
	body.mesh = Look.mesh(kind)
	body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_vis.add_child(body)
	if kind == "mine" or kind == "bomb":
		var tip := MeshInstance3D.new()      # the blinking arm / fuse light
		var tm := SphereMesh.new()
		tm.radius = 0.016; tm.height = 0.032; tm.radial_segments = 8; tm.rings = 4
		tip.mesh = tm
		tip.name = "Tip"
		tip.position = Vector3(0, 0.0, 0.06) if kind == "mine" else Vector3(0, 0.075, 0)
		tip.material_override = Look.material("missile_hot")
		_vis.add_child(tip)
		if kind == "mine":
			for i in 6:                       # spikes
				var sp := MeshInstance3D.new()
				sp.mesh = Look.mesh("mine_spike")
				sp.rotation.z = i * TAU / 6.0
				sp.position = Vector3(0, 0.055, 0).rotated(Vector3.BACK, i * TAU / 6.0)
				_vis.add_child(sp)
	if kind == "missile":
		var fin := MeshInstance3D.new()
		fin.mesh = Look.mesh("missile_fin")
		fin.position.y = -0.085
		fin.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_vis.add_child(fin)
		var tip := MeshInstance3D.new()      # seeker head blinks while it holds a lock
		var sm := SphereMesh.new()
		sm.radius = 0.02; sm.height = 0.04; sm.radial_segments = 8; sm.rings = 4
		tip.mesh = sm
		tip.name = "Tip"
		tip.position.y = 0.1
		tip.material_override = Look.material("missile_hot")
		_vis.add_child(tip)
		_trail = CPUParticles3D.new()
		_trail.local_coords = false
		_trail.amount = 70
		_trail.lifetime = 0.9
		_trail.direction = Vector3.DOWN
		_trail.spread = 8.0
		_trail.initial_velocity_min = 0.1
		_trail.initial_velocity_max = 0.3
		_trail.gravity = Vector3(0, 0.15, 0)
		_trail.scale_amount_min = 0.8
		_trail.scale_amount_max = 1.3
		var grow := Curve.new()
		grow.add_point(Vector2(0, 0.4)); grow.add_point(Vector2(1, 1.6))
		_trail.scale_amount_curve = grow
		var c := App.col("fx.trail", Color(0.8, 0.8, 0.8, 0.6))
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.12, 1.0])
		g.colors = PackedColorArray([App.col("flame", Color.ORANGE) * Color(1, 1, 1, 1), c, Color(c, 0.0)])
		_trail.color_ramp = g
		_trail.mesh = Look.particle_mesh("trail", 0.07)
		_trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_trail)
	var e := App.num("fx.%s_light" % kind, 0.0)
	if e > 0.0:
		_light = OmniLight3D.new()
		_light.light_color = App.col(kind, Color.WHITE)
		_light.light_energy = e
		_light.omni_range = 0.9 if kind == "missile" else 0.5
		_vis.add_child(_light)


var _spin := 0.0
var _arm_heard := false

func _process(_d: float) -> void:
	if kind == "mine" or kind == "bomb":
		var v := linear_velocity if authority else _net_vel
		_spin += (1.5 if kind == "mine" else v.x / 6.0) * _d      # a bomb rolls with its speed
		_vis.transform = Look.xform(position, _spin)
		var blink: bool
		if kind == "mine":   # slow blink while arming, fast red blink once live
			blink = int(age * (2.0 if age < MINE_ARM else 6.0)) % 2 == 0
			if age >= MINE_ARM and not _arm_heard:
				_arm_heard = true
				Sound.play("mine_arm", position, game.fx_root)
		else:                # the fuse light blinks faster and faster
			blink = int(pow(age, 1.8) * 4.0) % 2 == 0
		_vis.get_node("Tip").visible = blink
		return
	if kind == "bullet":
		var v := linear_velocity
		_vis.transform = Look.xform(position, v.angle() + PI / 2 if v.length_squared() > 1.0 else 0.0)
		return
	var dir := Vector2.from_angle(heading)
	_vis.transform = Look.xform(position, heading + PI / 2)
	_trail.position = Look.to3(position - dir * 11.0)
	_trail.emitting = motor > 0.0
	if _motor_snd and _motor_snd.playing and motor <= 0.0:
		_motor_snd.stop()          # burnt out: a silent falling stick
	var blink := target_name != "" and int(Time.get_ticks_msec() / 90) % 2 == 0
	_vis.get_node("Tip").visible = blink or target_name == ""
	if _light:
		_light.light_energy = App.num("fx.missile_light", 0.0) * (1.4 if motor > 0.0 else 0.4)


func detach_trail(parent: Node) -> void:
	## let the smoke linger after the missile is gone
	if _trail == null:
		return
	_trail.emitting = false
	_trail.reparent(parent)
	_trail.get_tree().create_timer(_trail.lifetime + 0.1).timeout.connect(_trail.queue_free)
