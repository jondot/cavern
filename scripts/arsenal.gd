extends Node
## Special weapons, mystery crates and ship hulls. Lives at Game/Arsenal on every peer (its RPCs
## need the same path everywhere); the static tables are read by ship.gd, hud.gd and the menu.
##
## Prior art (what we took):
##  - Turboraketti / V-Wing / Luola: one *special* weapon next to the cannon, a few uses each, on a
##    second button; Turboraketti's ship setup trades mass against fuel/ammo -> our 3 hulls
##    (Dart / Classic / Tank) with mass, thrust, turn, tank, magazine and armour.
##    https://sources.debian.org/src/luola/1.3.2-15/README (one special per pilot)
##  - Wings (Finnish cave flyer): several ships "with varying flight and combat characteristics"
##    and a wide arsenal of devices (mines, bouncers) — https://homeoftheunderdogs.net/game.php?id=3511
##  - Super Grav: power-up pods that can also be *negative* (reverse steering, changed gravity) ->
##    the mystery "?" crate: https://www.mobygames.com/game/super-grav
##  - Worms grenade: a timed fuse that only goes off when the fuse runs out, bounce set by a
##    restitution factor -> bouncy bomb = RigidBody2D with PhysicsMaterial bounce (0.75 with the rock) and a 3 s fuse
##    (https://worms2d.info/Nade). No hand-rolled bounce maths: the physics engine does it.
##  - Hitscan in Godot: PhysicsDirectSpaceState2D.intersect_ray with PhysicsRayQueryParameters2D
##    (mask terrain|ships, exclude = shooter RID) — docs.godotengine.org class_physicsrayqueryparameters2d
##  - Proximity mines (Descent / Red Eclipse style): arm delay, trigger radius, owner grace period.
##
## Everything is decided on the host. Mines, spread bullets and bombs are projectile.gd bodies spawned
## with the existing _net_projectile / _net_projectile_end events (clients run cosmetic copies; mines
## and bombs follow the host's state stream like missiles). The laser is instant: the host casts the
## ray and RPCs the beam so every peer draws it.

const ProjectileScript := preload("res://scripts/projectile.gd")

## special weapon -> uses per crate
const SPECIALS := {"mines": 3, "spread": 3, "laser": 2, "bomb": 2}
const SPECIAL_NAMES := {"mines": "MINES", "spread": "SPREAD SHOT", "laser": "LASER", "bomb": "BOUNCY BOMB",
	"parachute": "PARACHUTE", "shield": "SHIELD"}  # i18n
const GOOD_POWERS := ["parachute", "shield", "mines", "spread", "laser", "bomb"]

## mystery crate: silly-bad effects, seconds each
const CURSES := ["reverse", "heavy", "floaty", "sputter"]
const CURSE_TIME := 8.0
const CURSE_NAMES := {"reverse": "BACKWARDS STEERING", "heavy": "HEAVY SHIP", "floaty": "FLOATY", "sputter": "HICCUP ENGINE"}  # i18n
const CURSE_GRAVITY := {"heavy": 2.0, "floaty": -0.3}     # gravity_scale while the effect lasts

const SPREAD_N := 5
const SPREAD_FAN := 0.55          # rad, whole fan
const LASER_CHARGE := 0.35        # s of glow before the beam
const LASER_RANGE := 1400.0       # px
const LASER_DAMAGE := 45.0
const LASER_KICK := 70.0          # px/s of recoil
const BOMB_SPEED := 230.0         # px/s lob, on top of the ship's own velocity
const MINE_DROP := 70.0           # px/s backwards out of the tail

## Hulls (Turboraketti-style trade-off). thrust is acceleration in px/s^2 (force = thrust * mass), so
## every hull must beat 1.5x the heaviest map gravity (250 -> 375) to hover; tank = fuel tank size
## (100 = classic; the gauge still reads 0..100 %, a bigger tank just burns slower).
const HULLS := {  # i18n: name, hint
	"dart": {"name": "Dart", "hint": "fast & light", "mass": 0.7, "thrust": 520.0, "turn": 4.6, "tank": 70.0,
		"ammo": 40, "missiles": 2, "armour": 0.8, "scale": 0.9,
		"outline": [Vector2(0, -19), Vector2(5, -4), Vector2(9, 12), Vector2(3, 8), Vector2(-3, 8), Vector2(-9, 12), Vector2(-5, -4)],
		"collide": [Vector2(0, -19), Vector2(9, 12), Vector2(-9, 12)]},
	"classic": {"name": "Classic", "hint": "a bit of everything", "mass": 1.0, "thrust": 440.0, "turn": 3.9, "tank": 100.0,
		"ammo": 60, "missiles": 3, "armour": 1.0, "scale": 1.0,
		"outline": [Vector2(0, -15), Vector2(11, 11), Vector2(4, 7), Vector2(-4, 7), Vector2(-11, 11)],
		"collide": [Vector2(0, -15), Vector2(11, 11), Vector2(-11, 11)]},
	"tank": {"name": "Tank", "hint": "tough & slow", "mass": 1.6, "thrust": 400.0, "turn": 3.0, "tank": 130.0,
		"ammo": 90, "missiles": 4, "armour": 1.5, "scale": 1.1,
		"outline": [Vector2(0, -14), Vector2(8, -8), Vector2(14, 4), Vector2(14, 12), Vector2(5, 9), Vector2(-5, 9), Vector2(-14, 12), Vector2(-14, 4), Vector2(-8, -8)],
		"collide": [Vector2(0, -14), Vector2(14, 4), Vector2(14, 12), Vector2(-14, 12), Vector2(-14, 4)]},
}
const HULL_IDS := ["dart", "classic", "tank"]

var game: Node
var _charging := []               # host: [ship, seconds left]


static func hull(id: String) -> Dictionary:
	return HULLS.get(id, HULLS["classic"])


static func hull_id(id: Variant) -> String:
	## untrusted input (settings, peers) -> a known hull id
	return str(id) if str(id) in HULL_IDS else "classic"


static func roll_mystery(rng: RandomNumberGenerator) -> String:
	## half the time a random power-up, half the time something silly ("curse:<kind>")
	if rng.randf() < 0.5:
		return GOOD_POWERS[rng.randi_range(0, GOOD_POWERS.size() - 1)]
	return "curse:" + CURSES[rng.randi_range(0, CURSES.size() - 1)]


# ------------------------------------------------------------------ host: firing

func fire(ship: RigidBody2D, kind: String) -> bool:
	## spend one use of a special weapon; false if it can't fire right now
	var dir := Vector2.UP.rotated(ship.rotation)
	match kind:
		"spread":
			for i in SPREAD_N:
				var a := (float(i) / (SPREAD_N - 1) - 0.5) * SPREAD_FAN
				launch(ship, "bullet", dir.rotated(a), game.BULLET_SPEED * 0.9, 17.0)
		"mines":
			launch(ship, "mine", -dir, MINE_DROP, 16.0 * ship.hull_scale)
		"bomb":
			launch(ship, "bomb", dir, BOMB_SPEED, 20.0 * ship.hull_scale)
		"laser":
			for c in _charging:
				if c[0] == ship:
					return false
			_charging.append([ship, LASER_CHARGE])
			_net_charge.rpc(str(ship.name))
			_charge_fx(ship)
		_:
			return false
	return true


func launch(ship: RigidBody2D, kind: String, dir: Vector2, speed: float, offset: float) -> RigidBody2D:
	## like Game.server_fire: inherits the ship's velocity, recoils the ship, tells the clients
	var pos: Vector2 = ship.position + dir * offset
	var vel: Vector2 = ship.linear_velocity + dir * speed
	var bid: int = game._next_bid
	game._next_bid += 1
	var p: RigidBody2D = game._spawn_projectile(bid, kind, pos, vel, ship.slot, true)
	p.add_collision_exception_with(ship)
	ship.apply_central_impulse(-dir * speed * p.mass)
	game._net_projectile.rpc(bid, kind, pos, vel, ship.slot, "")
	return p


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server():
		return
	for c in _charging.duplicate():
		c[1] -= delta
		if c[1] <= 0.0:
			_charging.erase(c)
			if is_instance_valid(c[0]) and c[0].alive:
				_fire_laser(c[0])


func _fire_laser(ship: RigidBody2D) -> void:
	var dir := Vector2.UP.rotated(ship.rotation)
	var from: Vector2 = ship.position + dir * 14.0 * ship.hull_scale
	var hit := laser_ray(from, dir, ship)
	var to: Vector2 = hit.get("position", from + dir * LASER_RANGE)
	var body: Object = hit.get("collider")
	if body and body.has_method("damage"):
		body.damage(LASER_DAMAGE, ship.slot)
		body.apply_central_impulse(dir * 90.0 * body.mass)
	ship.apply_central_impulse(-dir * LASER_KICK * ship.mass)
	_beam(from, to, ship.slot, body != null)
	_net_beam.rpc(from, to, ship.slot, body != null)


func laser_ray(from: Vector2, dir: Vector2, shooter: CollisionObject2D) -> Dictionary:
	## the physics engine's ray cast: first rock or ship along the beam (empty = open air all the way)
	var q := PhysicsRayQueryParameters2D.create(from, from + dir * LASER_RANGE, 1 | 2,
		[shooter.get_rid()] if shooter else [])
	return game.world.get_world_2d().direct_space_state.intersect_ray(q)


func bodies(kinds: Array) -> Array:
	## live projectiles of these kinds (host: real, client: cosmetic copies) — minimap, tests
	var out := []
	for p in game._projectiles.values():
		if is_instance_valid(p) and p.kind in kinds:
			out.append(p)
	return out


# ------------------------------------------------------------------ net + visuals (every peer)

@rpc("authority", "call_remote", "reliable")
func _net_charge(ship_name: String) -> void:
	var s: Node = game.get_ship(ship_name)
	if s:
		_charge_fx(s)


@rpc("authority", "call_remote", "reliable")
func _net_beam(from: Vector2, to: Vector2, slot: int, hit: bool) -> void:
	_beam(from, to, slot, hit)


func _charge_fx(ship: Node) -> void:
	## a glow ball growing on the nose while the laser charges
	Sound.play("laser_charge", ship.position, ship)
	var ball := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.05; sm.height = 0.1; sm.radial_segments = 12; sm.rings = 6
	ball.mesh = sm
	ball.material_override = Look.material("laser%d" % (ship.slot % 4))
	ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ball.position = Vector3(0, 0.17 * ship.hull_scale, 0.05)
	ball.scale = Vector3.ONE * 0.2
	ship.get_node("Visual").add_child(ball)
	var tw := ball.create_tween()
	tw.tween_property(ball, "scale", Vector3.ONE * 1.3, LASER_CHARGE)
	tw.tween_callback(ball.queue_free)


func _beam(from: Vector2, to: Vector2, slot: int, hit: bool) -> void:
	## the beam: a stretched glowing box between the two points, fading out; sparks where it stops
	var root: Node2D = game.fx_root
	Sound.play("laser_fire", from, root)
	var len := from.distance_to(to)
	var mid := (from + to) / 2.0
	var beam := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.035, len * Look.K, 0.035)
	beam.mesh = bm
	beam.material_override = Look.material("laser%d" % (slot % 4))
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	beam.transform = Look.xform(mid, (to - from).angle() + PI / 2)
	root.add_child(beam)
	var light := OmniLight3D.new()
	light.light_color = App.ship_color(slot)
	light.light_energy = 2.0
	light.omni_range = 1.4
	light.position = Look.to3(to, 0.2)
	root.add_child(light)
	var tw := beam.create_tween()
	tw.tween_property(beam, "scale", Vector3(0.1, 1, 0.1), 0.3).set_ease(Tween.EASE_IN)
	tw.parallel().tween_property(light, "light_energy", 0.0, 0.3)
	tw.tween_callback(beam.queue_free)
	tw.tween_callback(light.queue_free)
	Fx.burst(root, to, false, game.gravity)
	if hit:
		Sound.play("hull_hit", to, root)
