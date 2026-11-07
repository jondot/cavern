extends RigidBody2D
## Ballistic projectile: real rigid body under map gravity, inherits shooter velocity.
## Authoritative copies (host/local) do damage; client copies are cosmetic and
## only collide with terrain until the host tells them where they ended.

const LAYER_PROJ := 3

var kind := "bullet"
var bid := 0
var shooter_slot := -1
var authority := true
var game: Node
var life := 2.6
var dmg := 9.0
var _vis: MeshInstance3D
var _light: OmniLight3D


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

	var shape := CircleShape2D.new()
	if kind == "bomb":
		shape.radius = 5.0
		mass = 0.6
		life = 3.0
		physics_material_override.bounce = 0.45
		physics_material_override.friction = 0.8
	else:
		shape.radius = 2.0
		mass = 0.04
		life = 2.6
		physics_material_override.bounce = 0.0
	var cs := CollisionShape2D.new()
	cs.shape = shape
	add_child(cs)

	if authority:
		collision_layer = 1 << (LAYER_PROJ - 1)
		collision_mask = 1 | 2   # terrain + ships
	else:
		collision_layer = 0
		collision_mask = 1       # terrain only, cosmetic
	body_entered.connect(_on_body_entered)

	# 2.5D visual: shared mesh/material from Look, follows the 2D body
	_vis = MeshInstance3D.new()
	_vis.mesh = Look.mesh(kind)
	_vis.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_vis)
	var e := App.num("fx.%s_light" % kind, 0.0)
	if e > 0.0:
		_light = OmniLight3D.new()
		_light.light_color = App.col(kind, Color.WHITE)
		_light.light_energy = e
		_light.omni_range = 0.9 if kind == "bomb" else 0.5
		_vis.add_child(_light)


func _physics_process(delta: float) -> void:
	life -= delta
	if life <= 0.0:
		if authority:
			game.server_projectile_end(self, kind == "bomb")
		else:
			queue_free()


func _on_body_entered(body: Node) -> void:
	if authority:
		game.server_projectile_hit(self, body)
	elif kind == "bullet":
		queue_free()


func _process(_d: float) -> void:
	var v := linear_velocity
	var rot := v.angle() + PI / 2 if kind == "bullet" and v.length_squared() > 1.0 else 0.0
	_vis.transform = Look.xform(position, rot)
	if kind == "bomb":
		var hot := int(life * 6.0) % 2 == 0
		_vis.material_override = Look.material("bomb_hot") if hot else null
		if _light:
			_light.light_energy = App.num("fx.bomb_light", 0.0) * (1.6 if hot else 0.5)
