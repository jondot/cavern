extends RigidBody2D
## A player ship. Simulated by the physics engine on the authority (host / local),
## replicated to clients via MultiplayerSynchronizer and interpolated there.

const ROT_SPEED := 3.9          # rad/s, classic instant-response rotation
const THRUST := 440.0           # px/s^2 of thrust acceleration
const FUEL_BURN := 8.0          # per second of thrust
const FIRE_CD := 0.13
const BOMB_CD := 0.8
const CRASH_THRESHOLD := 135.0  # px/s of velocity change before a bump hurts
const LAYER_SHIP := 2

const HULL := [Vector2(0, -15), Vector2(11, 11), Vector2(4, 7), Vector2(-4, 7), Vector2(-11, 11)]

var game: Node
var authority := true
var slot := 0
var owner_peer := 1
var local_index := 0
var pilot := ""
var input_bits := 0

# replicated state
var net_pos := Vector2.ZERO
var net_rot := 0.0
var health := 100.0
var fuel := 100.0
var ammo := 40
var bombs := 3
var alive := true
var kills := 0
var deaths := 0
var thrusting := false
var landed := false

var _cd_fire := 0.0
var _cd_bomb := 0.0
var _prev_vel := Vector2.ZERO
var _teleport := Vector2.INF
var _respawn_t := 0.0
var _last_hitter := -1
var _last_hit_t := 0.0
var _rearm_acc := 0.0
var _gfx: Node2D


func setup(d: Dictionary, g: Node, is_authority: bool) -> void:
	name = d["name"]
	slot = d["slot"]
	owner_peer = d["peer"]
	local_index = d["li"]
	pilot = d.get("pilot", "P%d" % (slot + 1))
	game = g
	authority = is_authority

	mass = 1.0
	can_sleep = false
	continuous_cd = RigidBody2D.CCD_MODE_CAST_SHAPE
	contact_monitor = true
	max_contacts_reported = 4
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.bounce = 0.3
	physics_material_override.friction = 0.5
	angular_damp = 4.0

	var cp := CollisionPolygon2D.new()
	cp.polygon = PackedVector2Array([Vector2(0, -15), Vector2(11, 11), Vector2(-11, 11)])
	add_child(cp)

	if authority:
		collision_layer = 1 << (LAYER_SHIP - 1)
		collision_mask = 1 | (1 << (LAYER_SHIP - 1))
		body_entered.connect(_on_body_entered)
	else:
		freeze = true
		freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		collision_layer = 0
		collision_mask = 0

	_gfx = Node2D.new()
	_gfx.z_index = 5
	_gfx.draw.connect(_draw_ship)
	add_child(_gfx)

	var sync := MultiplayerSynchronizer.new()
	sync.name = "Sync"
	var cfg := SceneReplicationConfig.new()
	for p in ["net_pos", "net_rot", "thrusting"]:
		var np := NodePath(".:" + p)
		cfg.add_property(np)
		cfg.property_set_replication_mode(np, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	for p in ["health", "fuel", "ammo", "bombs", "alive", "kills", "deaths", "landed"]:
		var np := NodePath(".:" + p)
		cfg.add_property(np)
		cfg.property_set_replication_mode(np, SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
	sync.replication_config = cfg
	add_child(sync)


func place(p: Vector2) -> void:
	position = p
	net_pos = p
	_teleport = p


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if not authority:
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
	if turn != 0.0:
		state.angular_velocity = turn * ROT_SPEED
	thrusting = (input_bits & 4) != 0 and fuel > 0.0
	if thrusting:
		state.apply_central_force(Vector2.UP.rotated(state.transform.get_rotation()) * THRUST * mass)


func _physics_process(delta: float) -> void:
	if not authority:
		return
	if not alive:
		_respawn_t -= delta
		if _respawn_t <= 0.0:
			respawn()
		return

	_cd_fire -= delta
	_cd_bomb -= delta
	if thrusting:
		fuel = maxf(0.0, fuel - FUEL_BURN * delta)
	if input_bits & 8 and _cd_fire <= 0.0 and ammo > 0:
		_cd_fire = FIRE_CD
		ammo -= 1
		game.server_fire(self, "bullet")
	if input_bits & 16 and _cd_bomb <= 0.0 and bombs > 0:
		_cd_bomb = BOMB_CD
		bombs -= 1
		game.server_fire(self, "bomb")

	# landing pads: refuel, rearm, repair
	var pad: Dictionary = game.level.pad_under(position, 11.0) if game.level else {}
	landed = not pad.is_empty() and absf(wrapf(rotation, -PI, PI)) < 0.35 and linear_velocity.length() < 70.0
	if landed:
		fuel = minf(100.0, fuel + 28.0 * delta)
		health = minf(100.0, health + 12.0 * delta)
		_rearm_acc += delta
		if _rearm_acc > 0.08 and ammo < 40:
			ammo += 1; _rearm_acc = 0.0
		if _rearm_acc > 1.2 and bombs < 3:
			bombs += 1; _rearm_acc = 0.0

	if Time.get_ticks_msec() / 1000.0 - _last_hit_t > 6.0:
		_last_hitter = -1
	var sz: Vector2 = game.level.size if game.level else Vector2(1e6, 1e6)
	if position.x < -50 or position.y < -50 or position.x > sz.x + 50 or position.y > sz.y + 50:
		damage(999.0, -1)

	net_pos = position
	net_rot = rotation
	_prev_vel = linear_velocity


func _process(delta: float) -> void:
	if not authority:
		if position.distance_to(net_pos) > 250.0:
			position = net_pos
		else:
			position = position.lerp(net_pos, 1.0 - exp(-22.0 * delta))
		rotation = lerp_angle(rotation, net_rot, 1.0 - exp(-22.0 * delta))
	_gfx.queue_redraw()


func _on_body_entered(body: Node) -> void:
	if not alive:
		return
	var impact: float
	var from := -1
	if body.has_method("damage") and body.get("_prev_vel") != null:
		impact = (_prev_vel - body._prev_vel).length() * 0.7
		from = body.slot
	else:
		impact = (_prev_vel - linear_velocity).length()
	if impact > CRASH_THRESHOLD:
		damage((impact - CRASH_THRESHOLD) * 0.32, from)


func damage(amount: float, from_slot: int) -> void:
	if not alive or not authority:
		return
	if from_slot >= 0 and from_slot != slot:
		_last_hitter = from_slot
		_last_hit_t = Time.get_ticks_msec() / 1000.0
	health -= amount
	if health <= 0.0:
		_die()


func _die() -> void:
	alive = false
	thrusting = false
	health = 0.0
	deaths += 1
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
	ammo = 40
	bombs = 3
	_last_hitter = -1
	_prev_vel = Vector2.ZERO
	alive = true


func _draw_ship() -> void:
	if not alive:
		return
	var c := App.ship_color(slot)
	var pts := PackedVector2Array(HULL)
	if thrusting:
		var f := 10.0 + randf() * 9.0
		var flame := PackedVector2Array([Vector2(-4, 8), Vector2(0, 8 + f), Vector2(4, 8)])
		_gfx.draw_colored_polygon(flame, App.col("flame"))
	var line_w := App.num("ship_line", 0.0)
	if App.style().get("ship_fill", true):
		_gfx.draw_colored_polygon(pts, c)
		if line_w > 0.0:
			var closed := pts.duplicate(); closed.append(pts[0])
			_gfx.draw_polyline(closed, App.col("edge.color").darkened(0.2) if App.style()["id"] != "synthwave" else Color.WHITE, line_w)
	else:
		var closed := pts.duplicate(); closed.append(pts[0])
		_gfx.draw_polyline(closed, c, maxf(line_w, 1.5), true)
	# cockpit
	_gfx.draw_circle(Vector2(0, -3), 2.5, App.col("bg.top") if App.style().get("ship_fill", true) else c)
