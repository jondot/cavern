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
	queue_redraw()


func _draw() -> void:
	if kind == "bomb":
		var c := App.col("bomb")
		draw_circle(Vector2.ZERO, 5.0, c)
		if int(life * 6.0) % 2 == 0:
			draw_circle(Vector2.ZERO, 2.0, App.col("bullet"))
	else:
		var tail := -linear_velocity.normalized() * 6.0
		draw_line(tail, Vector2.ZERO, App.col("bullet"), 2.5)
