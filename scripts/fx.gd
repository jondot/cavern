class_name Fx
## Explosions in 2.5D: CPUParticles3D sparks + smoke, a flash light, and debris chunks that
## are real RigidBody2D bodies in the simulation world (they bounce off the rock through the
## physics engine) wearing a 3D mesh. Purely cosmetic and local to each peer.

const DebrisScript := preload("res://scripts/debris.gd")


static func burst(parent: Node2D, pos: Vector2, big: bool, gravity: float) -> void:
	var fx: Dictionary = App.style().get("fx", {})
	var root := Node3D.new()
	root.position = Look.to3(pos, 0.05)
	parent.add_child(root)
	var life := 1.4 if big else 0.5

	var sparks := CPUParticles3D.new()
	sparks.one_shot = true
	sparks.explosiveness = 1.0
	sparks.amount = int(fx.get("sparks", 70)) if big else 14
	sparks.lifetime = 1.0 if big else 0.35
	sparks.direction = Vector3.UP
	sparks.spread = 180.0
	sparks.flatness = 0.55
	sparks.initial_velocity_min = 0.4 if big else 0.3
	sparks.initial_velocity_max = 3.4 if big else 1.4
	sparks.gravity = Vector3(0, -gravity * Look.K * 0.6, 0)
	sparks.damping_min = 0.2
	sparks.damping_max = 0.8
	sparks.scale_amount_min = 0.5
	sparks.scale_amount_max = 1.3 if big else 0.8
	sparks.mesh = Look.particle_mesh("spark", 0.06)
	sparks.color_ramp = _ramp(App.style().get("explosion", ["#ffffff", "#ff8000"]))
	sparks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(sparks)
	sparks.emitting = true

	if big and fx.has("smoke"):
		var smoke := CPUParticles3D.new()
		smoke.one_shot = true
		smoke.explosiveness = 0.8
		smoke.amount = 18
		smoke.lifetime = 2.2
		smoke.direction = Vector3.UP
		smoke.spread = 180.0
		smoke.flatness = 0.4
		smoke.initial_velocity_min = 0.1
		smoke.initial_velocity_max = 0.6
		smoke.gravity = Vector3(0, 0.25, 0)
		smoke.damping_min = 0.3
		smoke.damping_max = 0.6
		smoke.scale_amount_min = 2.5
		smoke.scale_amount_max = 5.0
		var grow := Curve.new()
		grow.add_point(Vector2(0, 0.3)); grow.add_point(Vector2(1, 1.0))
		smoke.scale_amount_curve = grow
		var c := App.col("fx.smoke", Color(0.1, 0.1, 0.1, 0.5))
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.15, 1.0])
		g.colors = PackedColorArray([Color(c, 0.0), c, Color(c, 0.0)])
		smoke.color_ramp = g
		smoke.mesh = Look.particle_mesh("smoke", 0.12)
		smoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(smoke)
		smoke.emitting = true
		life = 2.4

	var fe := float(fx.get("flash", 4.0)) * (1.0 if big else 0.3) * Access.flash_mult()   # gentle flashing (access.gd)
	if fe > 0.0:
		var flash := OmniLight3D.new()
		flash.light_color = App.col("fx.flash_color", App.col("explosion.1", Color.ORANGE))
		flash.light_energy = fe
		flash.omni_range = 2.8 if big else 1.0
		flash.position = Vector3(0, 0, 0.3)
		root.add_child(flash)
		var tw := flash.create_tween()
		tw.tween_property(flash, "light_energy", 0.0, 0.45 if big else 0.15).set_ease(Tween.EASE_OUT)

	var n := int(fx.get("debris", 0)) if big else int(fx.get("debris_small", 0))
	for i in n:
		var d: RigidBody2D = DebrisScript.new()
		d.position = pos + Vector2(randf_range(-8, 8), randf_range(-8, 8))
		d.linear_velocity = Vector2.from_angle(randf() * TAU) * randf_range(60, 330 if big else 160)
		parent.add_child.call_deferred(d)   # may be called from a physics callback

	parent.get_tree().create_timer(life + 0.2).timeout.connect(root.queue_free)


static func _ramp(cols: Array) -> Gradient:
	var g := Gradient.new()
	var offs := PackedFloat32Array()
	var cs := PackedColorArray()
	for i in cols.size():
		offs.append(float(i) / max(1, cols.size() - 1))
		var c := Color.from_string(str(cols[i]), Color.WHITE)
		if i == cols.size() - 1:
			c.a = 0.0
		cs.append(c)
	g.offsets = offs
	g.colors = cs
	return g
