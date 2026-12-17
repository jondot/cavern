extends RigidBody2D
## One cosmetic debris chunk: a real rigid body that collides with terrain only,
## drawn as a tumbling 3D mesh (shape/colour from the style). Frees itself.

var _vis: MeshInstance3D
var _spin_axis := Vector3.ONE
var _spin := 0.0
var _life := 2.6
var _size := 1.0


func _ready() -> void:
	collision_layer = 0
	collision_mask = 1          # terrain only; never touches ships or the blast query
	mass = 0.05
	can_sleep = true
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.bounce = 0.45
	physics_material_override.friction = 0.7
	var cs := CollisionShape2D.new()
	var c := CircleShape2D.new()
	c.radius = App.num("fx.debris_size", 6.0) * 0.4
	cs.shape = c
	add_child(cs)
	_vis = MeshInstance3D.new()
	_vis.mesh = Look.debris_mesh()
	_size = randf_range(0.5, 1.3)
	add_child(_vis)
	_spin_axis = Vector3(randf_range(-1, 1), randf_range(-1, 1), randf_range(-1, 1)).normalized()
	_life = randf_range(1.8, 3.2)


func _process(delta: float) -> void:
	_life -= delta
	if _life <= 0.0:
		queue_free()
		return
	_spin += delta * (6.0 + linear_velocity.length() * 0.03)
	var s := minf(1.0, _life * 2.0)
	_vis.transform = Transform3D(Basis(_spin_axis, _spin).scaled(Vector3.ONE * _size * s), Look.to3(position, 0.0))
