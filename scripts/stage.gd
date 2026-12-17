extends Node3D
## The 3D "set" around a level: WorldEnvironment (tonemap, glow, fog, volumetric fog,
## SSAO, DOF), the key light, the far backdrop and floating ambient particles.
## Used by the match and by the menu's live preview. All parameters come from the style.

var size := Vector2(2000, 1500)   # map size in px
var env := Environment.new()
var attrs := CameraAttributesPractical.new()
var key: DirectionalLight3D
var backdrop: MeshInstance3D
var dust: CPUParticles3D


func build(map_size: Vector2) -> void:
	size = map_size
	if key:   # already built (e.g. a client receiving a new map): just refit
		apply_style()
		return
	var we := WorldEnvironment.new()
	we.environment = env
	we.camera_attributes = attrs
	add_child(we)

	key = DirectionalLight3D.new()
	add_child(key)

	backdrop = MeshInstance3D.new()
	backdrop.mesh = QuadMesh.new()
	backdrop.material_override = Look.material("backdrop")
	backdrop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(backdrop)

	dust = CPUParticles3D.new()
	dust.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	dust.direction = Vector3.UP
	dust.spread = 180.0
	dust.gravity = Vector3.ZERO
	dust.lifetime = 14.0
	dust.preprocess = 14.0
	dust.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var fade := Gradient.new()
	fade.offsets = PackedFloat32Array([0.0, 0.2, 0.8, 1.0])
	fade.colors = PackedColorArray([Color(1, 1, 1, 0), Color(1, 1, 1, 1), Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	dust.color_ramp = fade
	add_child(dust)

	App.style_changed.connect(apply_style)
	apply_style()


func apply_style() -> void:
	if not is_inside_tree():   # an old match being swapped out (next mission) while the new map restyles
		return
	Look.configure_environment(env, attrs)
	Look.configure_key_light(key)

	var b: Dictionary = App.style().get("backdrop", {})
	var z := float(b.get("z", -6.0))
	var margin := 30.0
	var w := size.x * Look.K + margin * 2.0
	var h := size.y * Look.K + margin * 2.0
	(backdrop.mesh as QuadMesh).size = Vector2(w, h)
	backdrop.position = Look.to3(size / 2.0, z)
	var m: ShaderMaterial = Look.material("backdrop")
	m.set_shader_parameter("span", Vector2(-size.y * Look.K, 0.0))

	var d: Dictionary = App.style().get("dust", {})
	var area := size.x * size.y * Look.K * Look.K
	var amount := int(area * float(d.get("density", 0.0)))
	dust.visible = amount > 0
	if amount > 0:
		dust.amount = clampi(amount, 1, 4000)
		var depth: Array = d.get("z", [-1.5, 1.5])
		var z0 := float(depth[0])
		var z1 := float(depth[1])
		dust.position = Look.to3(size / 2.0, (z0 + z1) / 2.0)
		dust.emission_box_extents = Vector3(size.x * Look.K / 2.0, size.y * Look.K / 2.0, (z1 - z0) / 2.0)
		dust.mesh = Look.particle_mesh("dust", float(d.get("size", 0.04)))
		var sp := float(d.get("speed", 0.08))
		dust.initial_velocity_min = sp * 0.3
		dust.initial_velocity_max = sp
		dust.gravity = Vector3(0, float(d.get("rise", 0.0)), 0)
		dust.scale_amount_min = 0.4
		dust.scale_amount_max = 1.4
		dust.restart()
